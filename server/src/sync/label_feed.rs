//! Label changes Gmail reports in the history feed.
//!
//! An archive, a star or a read mark comes back from Gmail as a change of
//! labels on each message of the thread. The change itself says what is
//! needed, so the thread is not read again for it: that cost 120 units of
//! the 6,000 an account has in a minute, once for every message, and a
//! handful of archives spent the lot.

use std::collections::HashSet;

use anyhow::{Result, anyhow};
use reqwest::StatusCode;
use serde_json::Value;
use uuid::Uuid;

use super::SyncService;
use super::pace::{Patience, waiting_out_quota};
use crate::gmail::label_ids;
use crate::services::Account;

/// Which way a reported change went.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(super) enum LabelChange {
    Added,
    Removed,
}

/// The threads whose labels have been read again from Gmail while one run
/// of the feed is taken in: once is enough for each.
#[derive(Debug, Default)]
pub(super) struct ReadAgain(HashSet<String>);

const UNREAD: &str = "UNREAD";

impl SyncService {
    /// Takes in one `labelsAdded` or `labelsRemoved` entry. The thread it
    /// touched is returned, when the cache has it.
    ///
    /// A label added to a message is a label of its thread. Unread is kept
    /// by message. Any other label taken off one message may still be on
    /// another, so the thread's labels are then read again, cheaply.
    pub(super) async fn take_in_label_change(
        &self,
        account: &Account,
        token: &str,
        entry: &Value,
        change: LabelChange,
        read_again: &mut ReadAgain,
    ) -> Result<Option<Uuid>> {
        let (Some(message), Some(provider_thread)) = (
            entry.pointer("/message/id").and_then(Value::as_str),
            entry.pointer("/message/threadId").and_then(Value::as_str),
        ) else {
            return Ok(None);
        };
        let store = &self.backend.store;
        let Some(thread) = store
            .thread_uuid_by_provider(account.id, provider_thread)
            .await?
        else {
            // Mail the cache never held. Brought into a list by a label, it
            // is listed by its headers; losing one changes nothing here.
            if change == LabelChange::Removed {
                return Ok(None);
            }
            let cached = self
                .cache_message_outline(account, token, message, Patience::GMAIL)
                .await?;
            return Ok(cached.map(|cached| cached.thread_id));
        };

        let changed = label_ids(entry);
        if changed.iter().any(|label| label == UNREAD) {
            store
                .set_message_unread(account.id, message, change == LabelChange::Added)
                .await?;
        }
        let others: Vec<String> = changed
            .into_iter()
            .filter(|label| label != UNREAD)
            .collect();
        if !others.is_empty() {
            match change {
                LabelChange::Added => store.change_thread_labels(thread, &others, &[]).await?,
                LabelChange::Removed => {
                    if read_again.0.insert(provider_thread.to_string()) {
                        self.read_thread_labels_again(account, token, provider_thread, thread)
                            .await?;
                    }
                }
            }
        }
        store.recompute_thread(thread).await?;
        Ok(Some(thread))
    }

    /// Asks Gmail which labels each message of a thread has, without the
    /// messages themselves, and makes the thread's labels their union.
    async fn read_thread_labels_again(
        &self,
        account: &Account,
        token: &str,
        provider_thread: &str,
        thread: Uuid,
    ) -> Result<()> {
        let gmail = self.backend.gmail()?;
        let store = &self.backend.store;
        let answer = waiting_out_quota(Patience::GMAIL, || {
            gmail.thread_get(token, provider_thread, "minimal")
        })
        .await;
        let value = match answer {
            Ok(value) => value,
            Err(error) if error.status == Some(StatusCode::NOT_FOUND) => {
                store
                    .soft_delete_thread(account.id, provider_thread)
                    .await?;
                return Ok(());
            }
            Err(error) => return Err(anyhow!(error)),
        };
        let mut labels: HashSet<String> = HashSet::new();
        for message in value
            .get("messages")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let of_message = label_ids(message);
            // A draft among them is not mail, and its labels are not the
            // thread's.
            if of_message.iter().any(|label| label == "DRAFT") {
                continue;
            }
            if let Some(id) = message.get("id").and_then(Value::as_str) {
                let unread = of_message.iter().any(|label| label == UNREAD);
                store.set_message_unread(account.id, id, unread).await?;
            }
            labels.extend(of_message);
        }
        let labels: Vec<String> = labels.into_iter().collect();
        store.set_thread_labels(thread, &labels).await
    }
}

#[cfg(test)]
mod tests;
