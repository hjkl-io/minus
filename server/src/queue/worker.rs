//! The worker that sends what is due on the outbound queue.

use std::sync::Arc;
use std::time::Duration;

use anyhow::{Result, anyhow};
use chrono::Utc;

use crate::backend::Backend;
use crate::gmail::{
    GmailError, MixedMessage, OutgoingMessage, build_raw_message, queue_message_id,
};
use crate::graphql::types::OutboundQueueState;
use crate::provider::DispatchError;
use crate::services::{Account, AttachmentRefusal, QueueRecord, backoff_for_attempt};
use crate::sync::SyncService;
use tokio::time;
use tokio::time::MissedTickBehavior;

use super::{LEASE_SECONDS, MAX_ATTEMPTS, UPLOAD_KEEP_HOURS, publish};

pub(super) const CLAIM_BATCH: i64 = 10;

pub(super) const UPLOAD_SWEEP_SECONDS: u64 = 15 * 60;

pub struct QueueWorker {
    pub(super) backend: Arc<Backend>,
    pub(super) worker_id: String,
}

impl QueueWorker {
    pub fn new(backend: Arc<Backend>, worker_id: impl Into<String>) -> Self {
        Self {
            backend,
            worker_id: worker_id.into(),
        }
    }

    pub async fn run(self) {
        let sweep = self.backend.store.sweep_expired_leases().await;
        match sweep {
            Ok(count) if count > 0 => {
                tracing::warn!(count, "re-armed expired outbound queue leases at startup")
            }
            Ok(_) => {}
            Err(error) => tracing::error!(%error, "startup queue lease sweep failed"),
        }

        let mut ticker = time::interval(Duration::from_secs(1));
        ticker.set_missed_tick_behavior(MissedTickBehavior::Skip);
        // The first tick is at once, so a restart begins with a sweep.
        let mut uploads = time::interval(Duration::from_secs(UPLOAD_SWEEP_SECONDS));
        uploads.set_missed_tick_behavior(MissedTickBehavior::Skip);
        loop {
            tokio::select! {
                _ = ticker.tick() => {}
                _ = self.backend.queue_notify.notified() => {}
                _ = uploads.tick() => self.sweep_uploads().await,
            }
            if let Err(error) = self.process_batch().await {
                tracing::error!(%error, "outbound queue sweep failed");
            }
        }
    }

    pub async fn run_once(&self) -> Result<()> {
        self.process_batch().await
    }

    /// Deletes uploaded files that no message claimed in time.
    pub async fn sweep_uploads(&self) {
        let keep = chrono::Duration::hours(UPLOAD_KEEP_HOURS);
        match self.backend.store.sweep_unclaimed_uploads(keep).await {
            Ok(0) => {}
            Ok(count) => tracing::info!(count, "deleted uploads no message claimed"),
            Err(error) => tracing::error!(%error, "upload sweep failed"),
        }
    }

    async fn process_batch(&self) -> Result<()> {
        let rows = self
            .backend
            .store
            .claim_due(&self.worker_id, LEASE_SECONDS, CLAIM_BATCH)
            .await?;
        for record in rows {
            if let Err(error) = self.dispatch(record).await {
                tracing::error!(%error, "outbound dispatch failed unexpectedly");
            }
        }
        Ok(())
    }

    #[expect(
        clippy::too_many_lines,
        reason = "longer than the limit when the limit arrived; to be split"
    )]
    async fn dispatch(&self, record: QueueRecord) -> Result<()> {
        let state = record.state.as_str();
        if state == "held" || state == "scheduled" {
            let from = if state == "held" {
                OutboundQueueState::Held
            } else {
                OutboundQueueState::Scheduled
            };
            let Some(row) = self
                .backend
                .store
                .transition(
                    record.account_id,
                    record.id,
                    &[from],
                    OutboundQueueState::Queued,
                    "scheduler",
                    Some("dispatch deadline reached"),
                    None,
                )
                .await?
            else {
                return Ok(());
            };
            publish(&self.backend, &row, Some(from));
        }

        let account = self
            .backend
            .store
            .account_by_id(record.account_id)
            .await?
            .ok_or_else(|| anyhow!("queue row references a missing account"))?;
        let Some((text, html)) = self.backend.store.queue_body(&record, &account).await? else {
            self.fail(record, 0, "queued message has no stored body")
                .await?;
            return Ok(());
        };

        let provider = self.backend.provider()?.clone();
        let access_token = match provider.access_token(&self.backend.store, &account).await {
            Ok(token) => token,
            Err(error) if error.permanent => {
                let attempts = record.attempts;
                self.fail(record, attempts, &error.message).await?;
                return Ok(());
            }
            Err(error) => {
                let attempt_no = self
                    .backend
                    .store
                    .record_attempt(&record, &format!("{}:{}", record.id, record.attempts + 1))
                    .await?;
                self.backend
                    .store
                    .finish_attempt(&record, attempt_no, "failed", None, Some(&error.message))
                    .await?;
                if attempt_no >= MAX_ATTEMPTS {
                    self.fail(record, attempt_no, &error.message).await?;
                } else {
                    self.retry(record, attempt_no, &error.message).await?;
                }
                return Ok(());
            }
        };
        let message_id = queue_message_id(record.id);

        // A previous attempt may have reached Gmail before its response was
        // lost. The stable Message-ID (matched directly or via the preserved
        // X-Minus-Message-ID stamp header) makes that detectable before a
        // resend.
        if record.attempts > 0 {
            match provider.find_sent(&access_token, &message_id).await {
                Ok(Some(provider_id)) => {
                    self.mark_sent(record, &provider_id).await?;
                    return Ok(());
                }
                Ok(None) => {}
                Err(error) if error.retryable => {
                    let attempts = record.attempts;
                    self.retry(record, attempts, &error.message).await?;
                    return Ok(());
                }
                Err(error) => {
                    let attempts = record.attempts;
                    self.fail(record, attempts, &error.message).await?;
                    return Ok(());
                }
            }
        }

        let attempt_no = self
            .backend
            .store
            .record_attempt(&record, &format!("{}:{}", record.id, record.attempts + 1))
            .await?;

        // An answer, or a forward, is kept with what it follows: Gmail is
        // told the thread, and the headers name that message as mail
        // programs expect. When the message cannot be read any more the
        // send still goes out, on its own.
        let answered = match record.in_reply_to_message_id {
            Some(id) => self.backend.store.provider_message_id(id).await?,
            None => None,
        };
        let target = match answered.as_deref() {
            Some(id) => provider
                .reply_target(&access_token, id)
                .await
                .ok()
                .flatten(),
            None => None,
        };
        let thread_id = target.as_ref().and_then(|target| target.thread_id.clone());
        let references = target.as_ref().and_then(|target| target.references.clone());
        let in_reply_to = target.and_then(|target| target.message_id).or(answered);
        let outgoing = OutgoingMessage {
            from: record.from_address.clone(),
            to: record.to_addresses.clone(),
            cc: record.cc_addresses.clone(),
            bcc: record.bcc_addresses.clone(),
            subject: record.subject.clone(),
            text,
            html,
            rfc822_message_id: message_id,
            in_reply_to,
            references,
            date: Utc::now(),
        };
        let has_attachments =
            !record.attachment_upload_ids.is_empty() || !record.forward_attachment_ids.is_empty();
        let sent = if has_attachments {
            match self
                .message_with_attachments(&record, &account, &outgoing)
                .await
            {
                Ok(mime) => {
                    provider
                        .send_mime_in(&access_token, mime, thread_id.as_deref())
                        .await
                }
                Err(error) => Err(error),
            }
        } else {
            let raw = build_raw_message(&outgoing);
            provider
                .send_raw_in(&access_token, &raw, thread_id.as_deref())
                .await
        };

        match sent {
            Ok(provider_id) => {
                let provider_id = if provider_id.is_empty() {
                    record.id.to_string()
                } else {
                    provider_id
                };
                self.backend
                    .store
                    .finish_attempt(&record, attempt_no, "sent", Some(&provider_id), None)
                    .await?;
                self.mark_sent(record, &provider_id).await?;
            }
            Err(error) => {
                self.backend
                    .store
                    .finish_attempt(&record, attempt_no, "failed", None, Some(&error.message))
                    .await?;
                if error.permanent || attempt_no >= MAX_ATTEMPTS {
                    self.fail(record, attempt_no, &error.message).await?;
                } else {
                    self.retry(record, attempt_no, &error.message).await?;
                }
            }
        }
        Ok(())
    }

    /// The whole message for a row that carries attachments: forwarded
    /// ones read from Gmail again, then uploads decrypted from the table,
    /// each added and let go before the next is read.
    ///
    /// A file that is gone fails the send for good; a store or provider
    /// that could not be reached is tried again.
    async fn message_with_attachments(
        &self,
        record: &QueueRecord,
        account: &Account,
        outgoing: &OutgoingMessage,
    ) -> Result<Vec<u8>, DispatchError> {
        let mut message = MixedMessage::new(outgoing);
        if !record.forward_attachment_ids.is_empty() {
            let sync = SyncService::new(self.backend.clone());
            for id in &record.forward_attachment_ids {
                match sync.attachment(record.account_id, *id).await {
                    Ok(Some(file)) => {
                        message.attach(&file.filename, &file.content_type, &file.bytes)
                    }
                    Ok(None) => {
                        return Err(DispatchError::permanent(
                            AttachmentRefusal::ForwardMissing.to_string(),
                        ));
                    }
                    Err(error) => return Err(forward_error(error)),
                }
            }
        }
        for id in &record.attachment_upload_ids {
            match self
                .backend
                .store
                .upload_content(account, record.id, *id)
                .await
            {
                Ok(Some(file)) => message.attach(&file.filename, &file.content_type, &file.bytes),
                Ok(None) => {
                    return Err(DispatchError::permanent(
                        AttachmentRefusal::UploadMissing.to_string(),
                    ));
                }
                Err(error) => return Err(DispatchError::retryable(error.to_string())),
            }
        }
        Ok(message.finish())
    }

    async fn mark_sent(&self, record: QueueRecord, provider_id: &str) -> Result<()> {
        let Some(row) = self
            .backend
            .store
            .mark_sent(
                record.account_id,
                record.id,
                provider_id,
                Some(&record.idempotency_key),
            )
            .await?
        else {
            return Ok(());
        };
        publish(&self.backend, &row, Some(OutboundQueueState::Queued));

        // The reply belongs in its thread now, not at the next inbox change.
        if self.backend.gmail.is_some() {
            if let Err(error) = SyncService::new(self.backend.clone())
                .cache_sent_message(record.account_id, provider_id)
                .await
            {
                tracing::warn!(queue_id = %record.id, %error, "message sent but not cached");
            }
        }

        if record.send_and_archive {
            if let Ok(provider) = self.backend.provider() {
                if let Ok(Some(account)) = self.backend.store.account_by_id(record.account_id).await
                {
                    if let Ok(token) = provider.access_token(&self.backend.store, &account).await {
                        if let Err(error) = provider.archive(&token, provider_id).await {
                            tracing::warn!(
                                queue_id = %record.id,
                                %error,
                                "message sent but archive failed"
                            );
                        }
                    }
                }
            }
        }
        Ok(())
    }

    async fn retry(&self, record: QueueRecord, attempts: i32, error: &str) -> Result<()> {
        let next = Utc::now() + backoff_for_attempt(attempts);
        tracing::warn!(
            queue_id = %record.id,
            attempts,
            retry_at = %next,
            %error,
            "outbound dispatch failed; scheduling retry"
        );
        self.backend
            .store
            .mark_retry(record.account_id, record.id, attempts, error, next)
            .await?;
        Ok(())
    }

    async fn fail(&self, record: QueueRecord, attempts: i32, error: &str) -> Result<()> {
        tracing::error!(
            queue_id = %record.id,
            attempts,
            %error,
            "outbound dispatch exhausted; needs attention"
        );
        if let Some(row) = self
            .backend
            .store
            .mark_failed(
                record.account_id,
                record.id,
                attempts,
                error,
                Some(&record.idempotency_key),
            )
            .await?
        {
            publish(&self.backend, &row, Some(OutboundQueueState::Queued));
        }
        Ok(())
    }
}

/// Why a forwarded attachment could not be read. Gmail's own answer
/// decides whether to try again, and a message that is gone is said in
/// words for the person sending. The store is tried again. Anything else
/// means the attachment is not there to be had.
pub(super) fn forward_error(error: anyhow::Error) -> DispatchError {
    if let Some(gmail) = error.downcast_ref::<GmailError>() {
        if gmail.status == Some(reqwest::StatusCode::NOT_FOUND) {
            return DispatchError::permanent(AttachmentRefusal::ForwardMissing.to_string());
        }
        return DispatchError::from(gmail.clone());
    }
    if error.downcast_ref::<sqlx::Error>().is_some() {
        return DispatchError::retryable(error.to_string());
    }
    DispatchError::permanent(error.to_string())
}
