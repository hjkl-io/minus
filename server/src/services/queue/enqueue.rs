//! Putting a message on the outbound queue, with its attachments.

use std::collections::HashSet;

use anyhow::{Result, anyhow};
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{OutboundQueueRow, OutboundQueueState};

use super::super::Store;
use super::super::queue::dispatch::insert_audit;
use super::super::queue::read::{QueueText, state_str};
use super::super::sealing::sealed;

/// The most one file may hold, and the most all the attachments of one
/// message may hold together. Gmail takes a message of 25 MB at most,
/// measured after base64 has made every three bytes four.
pub const MAX_ATTACHMENT_BYTES: usize = 18_000_000;

/// Why a message's attachments were refused. The person sending reads
/// these words in the app, at the send or on the failed message.
#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum AttachmentRefusal {
    #[error("An attached file is no longer available. Remove it and attach it again.")]
    UploadMissing,
    #[error("An attached file is already part of another message. Attach it again.")]
    UploadInUse,
    #[error(
        "An attachment of the original message is no longer available. Remove it and try again."
    )]
    ForwardMissing,
    #[error("The attachments are larger than 18 MB in total. Remove some and try again.")]
    TooLarge,
}

#[derive(Debug, Clone)]
pub struct NewQueueRow {
    pub account_id: Uuid,
    /// A full `From` header value, or `None` for the account's default.
    pub from: Option<String>,
    pub state: OutboundQueueState,
    pub idempotency_key: String,
    pub client_idempotency_key: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    pub body_json: Option<Vec<u8>>,
    pub in_reply_to_message_id: Option<Uuid>,
    pub send_and_archive: bool,
    pub scheduled_at: Option<DateTime<Utc>>,
    pub hold_until: Option<DateTime<Utc>>,
    pub retract_until: Option<DateTime<Utc>>,
    pub next_attempt_at: DateTime<Utc>,
    /// Uploaded files to send with the message, by upload id.
    pub attachment_upload_ids: Vec<Uuid>,
    /// Attachments of received messages to send again, by attachment id.
    pub forward_attachment_ids: Vec<Uuid>,
}

/// The ids in the order given, each of them once.
pub(in crate::services) fn distinct(ids: &[Uuid]) -> Vec<Uuid> {
    let mut seen = HashSet::new();
    ids.iter().copied().filter(|id| seen.insert(*id)).collect()
}

/// Refuses attachments a message may not carry. The upload rows stay
/// locked until the message is stored, so two messages cannot both claim
/// one file; they are locked in one order, so two sends cannot wait on
/// each other.
pub(in crate::services) async fn check_attachments(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    account_id: Uuid,
    upload_ids: &[Uuid],
    forward_ids: &[Uuid],
) -> Result<()> {
    let uploads = sqlx::query(
        r#"
        SELECT queue_id, size_bytes FROM outbound_attachment_uploads
        WHERE account_id = $1 AND id = ANY($2)
        ORDER BY id
        FOR UPDATE
        "#,
    )
    .bind(account_id)
    .bind(upload_ids)
    .fetch_all(&mut **tx)
    .await?;
    if uploads.len() != upload_ids.len() {
        return Err(AttachmentRefusal::UploadMissing.into());
    }
    if uploads
        .iter()
        .any(|row| row.get::<Option<Uuid>, _>("queue_id").is_some())
    {
        return Err(AttachmentRefusal::UploadInUse.into());
    }

    let forwards = sqlx::query(
        r#"
        SELECT a.size_bytes
        FROM attachments a
        JOIN messages m ON m.id = a.message_id
        WHERE m.account_id = $1 AND a.id = ANY($2)
        "#,
    )
    .bind(account_id)
    .bind(forward_ids)
    .fetch_all(&mut **tx)
    .await?;
    if forwards.len() != forward_ids.len() {
        return Err(AttachmentRefusal::ForwardMissing.into());
    }

    let total: i64 = uploads
        .iter()
        .chain(&forwards)
        .map(|row| row.get::<i64, _>("size_bytes").max(0))
        .sum();
    if total > MAX_ATTACHMENT_BYTES as i64 {
        return Err(AttachmentRefusal::TooLarge.into());
    }
    Ok(())
}

impl Store {
    #[expect(
        clippy::too_many_lines,
        reason = "longer than the limit when the limit arrived; to be split"
    )]
    pub async fn enqueue(&self, new: NewQueueRow) -> Result<(OutboundQueueRow, bool)> {
        let vault = self.vault(new.account_id).await?;
        let (body_sha256, body_ciphertext) = match new.body_json.as_deref() {
            Some(plaintext) => (
                Some(vault.hash(plaintext)),
                Some(vault.seal_body(plaintext)?),
            ),
            None => (None, None),
        };
        let text = vault.seal(
            sealed::QUEUE,
            &QueueText {
                from: new.from.clone(),
                to: new.to.clone(),
                cc: new.cc.clone(),
                bcc: new.bcc.clone(),
                subject: new.subject.clone(),
            },
        )?;

        let upload_ids = distinct(&new.attachment_upload_ids);
        let forward_ids = distinct(&new.forward_attachment_ids);
        let has_attachments = !upload_ids.is_empty() || !forward_ids.is_empty();

        let mut tx = self.pool.begin().await?;
        if has_attachments {
            if let Err(refusal) =
                check_attachments(&mut tx, new.account_id, &upload_ids, &forward_ids).await
            {
                tx.rollback().await?;
                // A send that is repeated already has its row and its files
                // with it: claimed by that row, or gone since it was sent.
                // It is the same send, not one to refuse.
                let existing = sqlx::query(
                    "SELECT id FROM outbound_queue WHERE account_id = $1 AND idempotency_key = $2",
                )
                .bind(new.account_id)
                .bind(&new.idempotency_key)
                .fetch_optional(&self.pool)
                .await?;
                let Some(existing) = existing else {
                    return Err(refusal);
                };
                let record = self
                    .queue_record(new.account_id, existing.get("id"))
                    .await?
                    .ok_or_else(|| anyhow!("deduplicated queue row missing"))?;
                return Ok((record, true));
            }
        }
        let inserted = sqlx::query(
            r#"
            INSERT INTO outbound_queue (
                account_id, state, idempotency_key, client_idempotency_key,
                sealed, body_ciphertext, body_sha256,
                in_reply_to_message_id, send_and_archive,
                scheduled_at, hold_until, retract_until, next_attempt_at,
                attachment_upload_ids, forward_attachment_ids
            )
            VALUES ($1, $2::outbound_queue_state, $3, $4, $5,
                    $6, $7, $8, $9, $10, $11, $12, $13, $14, $15)
            ON CONFLICT (account_id, idempotency_key) DO NOTHING
            RETURNING id
            "#,
        )
        .bind(new.account_id)
        .bind(state_str(new.state))
        .bind(&new.idempotency_key)
        .bind(&new.client_idempotency_key)
        .bind(&text)
        .bind(&body_ciphertext)
        .bind(&body_sha256)
        .bind(new.in_reply_to_message_id)
        .bind(new.send_and_archive)
        .bind(new.scheduled_at)
        .bind(new.hold_until)
        .bind(new.retract_until)
        .bind(new.next_attempt_at)
        .bind(&upload_ids)
        .bind(&forward_ids)
        .fetch_optional(&mut *tx)
        .await?;

        if let Some(row) = inserted {
            let id: Uuid = row.get("id");
            if !upload_ids.is_empty() {
                sqlx::query(
                    "UPDATE outbound_attachment_uploads SET queue_id = $1 WHERE id = ANY($2)",
                )
                .bind(id)
                .bind(&upload_ids)
                .execute(&mut *tx)
                .await?;
            }
            insert_audit(
                &mut tx,
                id,
                None,
                new.state,
                "client",
                Some("queued by send mutation"),
                Some(&new.idempotency_key),
            )
            .await?;
            tx.commit().await?;
            let record = self
                .queue_record(new.account_id, id)
                .await?
                .ok_or_else(|| anyhow!("queue row missing after insert"))?;
            return Ok((record, false));
        }

        tx.rollback().await?;
        let existing = sqlx::query(
            r#"
            SELECT id FROM outbound_queue
            WHERE account_id = $1 AND idempotency_key = $2
            "#,
        )
        .bind(new.account_id)
        .bind(&new.idempotency_key)
        .fetch_one(&self.pool)
        .await?;
        let id: Uuid = existing.get("id");
        let record = self
            .queue_record(new.account_id, id)
            .await?
            .ok_or_else(|| anyhow!("deduplicated queue row missing"))?;
        Ok((record, true))
    }
}
