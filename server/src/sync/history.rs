//! Following Gmail's history: caching the messages and threads it names.

use std::collections::HashSet;

use anyhow::{Result, anyhow};
use chrono::{DateTime, Utc};
use serde_json::Value;
use uuid::Uuid;

use crate::gmail::{
    attachments, extract_bodies, has_attachments, label_ids, message_id, parse_gmail_date,
    parse_headers, snippet, thread_id,
};
use crate::push::NewMailNotice;
use crate::services::ParticipantData;
use crate::services::{Account, NewAttachment, NewMessage};
use async_graphql::ID;

use super::SyncService;
use super::label_feed::{LabelChange, ReadAgain};
use super::outline::looks_to_carry_files;
use super::pace::{Patience, waiting_out_quota};

pub(super) fn participant_display(participant: &ParticipantData) -> String {
    match participant
        .name
        .as_deref()
        .map(str::trim)
        .filter(|name| !name.is_empty())
    {
        Some(name) => name.to_string(),
        None => participant.email.clone(),
    }
}

/// Whether a newly arrived message is announced on the phone: unread mail
/// from someone else that Gmail put in the inbox. Spam, trash and mail a
/// filter sent past the inbox arrive quietly.
pub(super) fn deserves_notice(labels: &[String], from_self: bool) -> bool {
    let has = |name: &str| labels.iter().any(|label| label == name);
    !from_self && has("UNREAD") && has("INBOX") && !has("SPAM") && !has("TRASH")
}

/// Result of caching one provider message. `notice` is present only for a new
/// unread message from another sender, which is what a visible alert shows.
pub(super) struct CachedMessage {
    pub(super) thread_id: Uuid,
    pub(super) labels: Vec<String>,
    pub(super) notice: Option<NewMailNotice>,
}

/// How much of a message Gmail was asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum Fetched {
    Whole,
    /// The headers alone; see `outline`.
    Outline,
}

pub(super) struct DeltaOutcome {
    pub(super) cursor: String,
    pub(super) new_mail: Vec<NewMailNotice>,
}

impl SyncService {
    /// Handle a Pub/Sub push notification. Idempotent: redelivery of an older
    /// history id is a no-op.
    pub async fn handle_push(&self, email: &str, history_id: &str) -> Result<()> {
        self.handle_push_at(email, history_id, Utc::now()).await
    }

    /// `received_at` is when this server received the Gmail webhook. It is the
    /// start of the notification-delivery budget and travels in the push
    /// payload as `eventAt`.
    pub async fn handle_push_at(
        &self,
        email: &str,
        history_id: &str,
        received_at: DateTime<Utc>,
    ) -> Result<()> {
        let Some(account) = self.backend.store.account_by_email(email).await? else {
            tracing::warn!("pubsub notification for an unknown account");
            return Ok(());
        };
        if let Some(cursor) = self.backend.store.sync_cursor(account.id).await? {
            if let (Some(last), Ok(incoming)) =
                (cursor.last_history_id.as_deref(), history_id.parse::<u64>())
            {
                if last.parse::<u64>().is_ok_and(|last| last >= incoming) {
                    tracing::debug!(account_id = %account.id, %history_id, "history already processed");
                    return Ok(());
                }
            }
        }
        let outcome = self.process_history(&account, history_id).await?;
        if let Some(notifications) = self.backend.notifications() {
            if let Err(error) = notifications
                .deliver(&account, &outcome.cursor, received_at, &outcome.new_mail)
                .await
            {
                tracing::error!(account_id = %account.id, %error, "new-mail push fan-out failed");
            }
        }
        Ok(())
    }

    #[expect(
        clippy::too_many_lines,
        reason = "longer than the limit when the limit arrived; to be split"
    )]
    pub(super) async fn process_history(
        &self,
        account: &Account,
        history_id: &str,
    ) -> Result<DeltaOutcome> {
        let gmail = self.backend.gmail()?;
        let token = gmail.access_token(&self.backend.store, account).await?;
        let cursor = self.backend.store.sync_cursor(account.id).await?;
        let Some(start) = cursor
            .as_ref()
            .and_then(|cursor| cursor.last_history_id.clone().or(cursor.history_id.clone()))
        else {
            tracing::warn!(account_id = %account.id, "no history cursor; running bounded resync");
            self.initial_index(account).await?;
            return Ok(DeltaOutcome {
                cursor: history_id.to_string(),
                new_mail: Vec::new(),
            });
        };

        let mut page_token: Option<String> = None;
        let mut affected_threads = HashSet::new();
        let mut deleted_threads = HashSet::new();
        let mut new_mail = Vec::new();
        let mut latest_history = history_id.to_string();
        let mut read_again = ReadAgain::default();
        loop {
            let page = match gmail
                .history_list(&token, &start, page_token.as_deref())
                .await
            {
                Ok(page) => page,
                Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => {
                    tracing::warn!(
                        account_id = %account.id,
                        "history cursor is too old; running bounded resync"
                    );
                    self.initial_index(account).await?;
                    return Ok(DeltaOutcome {
                        cursor: history_id.to_string(),
                        new_mail: Vec::new(),
                    });
                }
                Err(error) => return Err(anyhow!(error)),
            };

            if let Some(id) = page.get("historyId").and_then(Value::as_str) {
                if id.parse::<u64>().unwrap_or(0) >= latest_history.parse::<u64>().unwrap_or(0) {
                    latest_history = id.to_string();
                }
            }

            let records = page
                .get("history")
                .and_then(Value::as_array)
                .cloned()
                .unwrap_or_default();
            for record in records {
                for added in record
                    .get("messagesAdded")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default()
                {
                    let Some(id) = added.pointer("/message/id").and_then(Value::as_str) else {
                        continue;
                    };
                    if let Ok(Some(cached)) = self.cache_message(account, &token, id).await {
                        affected_threads.insert(cached.thread_id);
                        if let Some(notice) = cached.notice {
                            new_mail.push(notice);
                        }
                    }
                }
                for deleted in record
                    .get("messagesDeleted")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default()
                {
                    let Some(id) = deleted.pointer("/message/id").and_then(Value::as_str) else {
                        continue;
                    };
                    if let Some(thread_uuid) = self
                        .backend
                        .store
                        .delete_message_by_provider_id(account.id, id)
                        .await?
                    {
                        if self.backend.store.thread_message_count(thread_uuid).await? == 0 {
                            deleted_threads.insert(thread_uuid);
                        } else {
                            self.backend.store.recompute_thread(thread_uuid).await?;
                            affected_threads.insert(thread_uuid);
                        }
                    }
                }
                for (key, change) in [
                    ("labelsAdded", LabelChange::Added),
                    ("labelsRemoved", LabelChange::Removed),
                ] {
                    for entry in record
                        .get(key)
                        .and_then(Value::as_array)
                        .into_iter()
                        .flatten()
                    {
                        if let Some(thread_uuid) = self
                            .take_in_label_change(account, &token, entry, change, &mut read_again)
                            .await?
                        {
                            affected_threads.insert(thread_uuid);
                        }
                    }
                }
            }

            page_token = page
                .get("nextPageToken")
                .and_then(Value::as_str)
                .map(str::to_string);
            if page_token.is_none() {
                break;
            }
        }

        self.backend
            .store
            .set_history_cursor(account.id, &latest_history)
            .await?;

        let upserts = self
            .summaries_for_threads(account.id, &affected_threads)
            .await?;
        let deleted: Vec<ID> = deleted_threads
            .iter()
            .map(|id| ID::from(id.to_string()))
            .collect();
        self.publish_patch(account.id, upserts, deleted, false);
        Ok(DeltaOutcome {
            cursor: latest_history,
            new_mail,
        })
    }

    /// Fetch one message and write the encrypted body + metadata to the cache.
    pub(super) async fn cache_message(
        &self,
        account: &Account,
        token: &str,
        provider_message_id: &str,
    ) -> Result<Option<CachedMessage>> {
        let gmail = self.backend.gmail()?;
        let value = waiting_out_quota(Patience::GMAIL, || {
            gmail.message_get(token, provider_message_id, "full", None)
        })
        .await
        .map_err(|error| anyhow!(error))?;
        self.cache_message_value(account, &value).await
    }

    pub(super) async fn cache_message_value(
        &self,
        account: &Account,
        value: &Value,
    ) -> Result<Option<CachedMessage>> {
        self.cache_fetched(account, value, Fetched::Whole).await
    }

    pub(super) async fn cache_fetched(
        &self,
        account: &Account,
        value: &Value,
        fetched: Fetched,
    ) -> Result<Option<CachedMessage>> {
        let Some(provider_message_id) = message_id(value) else {
            return Ok(None);
        };
        // A draft is a message being written, not mail: it is kept in Gmail
        // and shown among the drafts, never in its thread.
        if label_ids(value).iter().any(|label| label == "DRAFT") {
            return Ok(None);
        }
        let provider_thread_id = thread_id(value).unwrap_or_else(|| provider_message_id.clone());
        let headers = parse_headers(value);
        let (text, html) = extract_bodies(value);
        let body_json = if text.is_some() || html.is_some() {
            Some(serde_json::to_vec(&serde_json::json!({
                "text": text.unwrap_or_default(),
                "html": html,
            }))?)
        } else {
            None
        };
        let received_at = parse_gmail_date(value)
            .or(headers.date)
            .unwrap_or_else(Utc::now);
        let labels = label_ids(value);
        let attachments = attachments(value)
            .into_iter()
            .map(|(id, filename, content_type, size)| NewAttachment {
                provider_attachment_id: if id.is_empty() {
                    Uuid::new_v4().to_string()
                } else {
                    id
                },
                filename,
                content_type,
                size_bytes: size,
                sha256: None,
            })
            .collect();
        let from = headers.from.clone().unwrap_or_default();

        let message = NewMessage {
            account_id: account.id,
            provider_message_id: provider_message_id.clone(),
            provider_thread_id: provider_thread_id.clone(),
            from: from.clone(),
            to: headers.to,
            cc: headers.cc,
            subject: headers.subject.clone(),
            snippet: snippet(value),
            body_json,
            received_at,
            unread: labels.iter().any(|label| label == "UNREAD"),
            has_attachments: match fetched {
                Fetched::Whole => has_attachments(value),
                Fetched::Outline => looks_to_carry_files(value),
            },
            attachments,
            provider_label_ids: labels.clone(),
        };
        let store = &self.backend.store;
        match fetched {
            Fetched::Whole => store.upsert_message(message).await?,
            Fetched::Outline => store.upsert_message_outline(message).await?,
        };

        let thread_id = self
            .backend
            .store
            .thread_uuid_by_provider(account.id, &provider_thread_id)
            .await?;
        let from_self =
            !account.email.is_empty() && from.email.eq_ignore_ascii_case(&account.email);
        let notice = match (thread_id, deserves_notice(&labels, from_self)) {
            (Some(thread_id), true) => Some(NewMailNotice {
                message_id: provider_message_id,
                thread_id: thread_id.to_string(),
                subject: headers.subject.clone(),
                from: participant_display(&from),
                from_email: from.email.clone(),
                snippet: snippet(value),
            }),
            _ => None,
        };
        Ok(thread_id.map(|thread_id| CachedMessage {
            thread_id,
            labels,
            notice,
        }))
    }

    pub(super) async fn cache_thread(
        &self,
        account: &Account,
        token: &str,
        provider_thread_id: &str,
    ) -> Result<Option<Uuid>> {
        let gmail = self.backend.gmail()?;
        let value = match gmail.thread_get(token, provider_thread_id, "full").await {
            Ok(value) => value,
            Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => {
                if let Some(thread_uuid) = self
                    .backend
                    .store
                    .soft_delete_thread(account.id, provider_thread_id)
                    .await?
                {
                    return Ok(Some(thread_uuid));
                }
                return Ok(None);
            }
            Err(error) => return Err(anyhow!(error)),
        };

        let mut thread_uuid = None;
        let mut labels: HashSet<String> = HashSet::new();
        for message in value
            .get("messages")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default()
        {
            let cached = self.cache_message_value(account, &message).await?;
            // A draft among them is not cached, and its labels are not the
            // thread's.
            let Some(cached) = cached else {
                continue;
            };
            if thread_uuid.is_none() {
                thread_uuid = Some(cached.thread_id);
            }
            labels.extend(label_ids(&message));
        }
        if let Some(thread_uuid) = thread_uuid {
            // Replace, even with nothing: an archived thread may have no labels.
            let labels: Vec<String> = labels.into_iter().collect();
            self.backend
                .store
                .set_thread_labels(thread_uuid, &labels)
                .await?;
            self.backend.store.recompute_thread(thread_uuid).await?;
            self.backend.store.mark_thread_complete(thread_uuid).await?;
        }
        Ok(thread_uuid)
    }

    /// Makes sure the cache holds the whole conversation before it is read.
    ///
    /// The index and the history feed cache single messages, inbox first, so
    /// a thread can be missing its other half: with a large inbox, every
    /// reply the account sent. The first time a thread is opened Gmail is
    /// asked for all of it; after that new messages arrive on their own.
    pub async fn complete_thread(&self, account_id: Uuid, thread_id: Uuid) -> Result<()> {
        let store = &self.backend.store;
        let Some(provider_thread_id) = store
            .thread_awaiting_completion(account_id, thread_id)
            .await?
        else {
            return Ok(());
        };
        let account = store
            .account_by_id(account_id)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, &account)
            .await
            .map_err(|error| anyhow!(error))?;
        if let Some(thread_uuid) = self
            .cache_thread(&account, &token, &provider_thread_id)
            .await?
        {
            // The list row may have changed too: more messages, other people.
            let upserts = self
                .summaries_for_threads(account_id, &HashSet::from([thread_uuid]))
                .await?;
            self.publish_patch(account_id, upserts, Vec::new(), false);
        }
        Ok(())
    }

    /// Caches a message this server has just sent, so its thread shows the
    /// reply straight away. Gmail's history would deliver it too, but only
    /// with the next change to the inbox, which is all the watch reports.
    pub async fn cache_sent_message(
        &self,
        account_id: Uuid,
        provider_message_id: &str,
    ) -> Result<()> {
        let store = &self.backend.store;
        let account = store
            .account_by_id(account_id)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, &account)
            .await
            .map_err(|error| anyhow!(error))?;
        let Some(cached) = self
            .cache_message(&account, &token, provider_message_id)
            .await?
        else {
            return Ok(());
        };
        let upserts = self
            .summaries_for_threads(account_id, &HashSet::from([cached.thread_id]))
            .await?;
        self.publish_patch(account_id, upserts, Vec::new(), false);
        Ok(())
    }
}
