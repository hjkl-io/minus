//! Mailbox cache pipeline: `users.watch` → Pub/Sub → `history.list` deltas →
//! Postgres cache → GraphQL subscription patches.
//!
//! The cache is best-effort derived state. The provider is authoritative; a
//! missed history window triggers a bounded resync rather than a silent gap.

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use anyhow::{Result, anyhow};
use chrono::Utc;
use serde_json::Value;
use tokio::time;
use uuid::Uuid;

use crate::backend::Backend;
use crate::events::Event;
use crate::gmail::GmailError;
use crate::graphql::types::{ListPatch, ThreadSummary};
use crate::services::Account;
use async_graphql::ID;

mod files;
mod history;
mod label_feed;
mod leaving;
mod outline;
mod pace;
mod search;
mod settings;
mod triage;
mod turn;
mod watch;

pub use files::AttachmentFile;
use pace::{Patience, Spread, waiting_out_quota};
use turn::IndexTurn;
pub use watch::{SyncWorker, decode_pubsub_push};

pub struct SyncService {
    backend: Arc<Backend>,
}

impl SyncService {
    pub fn new(backend: Arc<Backend>) -> Self {
        Self { backend }
    }

    /// Whether Google has stopped accepting the account's sign-in. A token
    /// is asked for first, so an expired sign-in is noticed when the app
    /// opens, not at the next send.
    pub async fn needs_reconnect(&self, account_id: Uuid) -> bool {
        let store = &self.backend.store;
        if let (Ok(gmail), Ok(Some(account))) =
            (self.backend.gmail(), store.account_by_id(account_id).await)
        {
            let _ = gmail.access_token(store, &account).await;
        }
        store.needs_reconnect(account_id).await.unwrap_or(false)
    }

    /// Indexes an account that has just signed in, unless it is indexed
    /// already: signing in on a second device is not a reason to read the
    /// mailbox again.
    pub async fn index_at_sign_in(&self, account: &Account) -> Result<()> {
        let cursor = self.backend.store.sync_cursor(account.id).await?;
        let indexed = cursor
            .is_some_and(|cursor| cursor.last_history_id.is_some() || cursor.history_id.is_some());
        if indexed {
            return Ok(());
        }
        self.initial_index(account).await
    }

    /// Bounded initial index, of headers: a body is read when its
    /// conversation is first opened. Labels are refreshed first so
    /// thread-label joins resolve during message upserts.
    pub async fn initial_index(&self, account: &Account) -> Result<()> {
        let Some(_turn) = IndexTurn::take(account.id) else {
            tracing::info!(account_id = %account.id, "an index of the account is already running");
            return Ok(());
        };
        let gmail = self.backend.gmail()?;
        let mut token = gmail.access_token(&self.backend.store, account).await?;
        let profile = gmail
            .profile(&token)
            .await
            .map_err(|error| anyhow!(error))?;

        self.refresh_labels(account, &token).await?;
        // Sending still works from the default address without this.
        if let Err(error) = self.refresh_send_as(account, &token).await {
            tracing::warn!(account = %account.id, %error, "could not read send-as addresses");
        }

        let limit = self.backend.config.sync_initial_message_limit;
        let mut seen = 0u32;
        let mut affected_threads = HashSet::new();
        let mut thread_labels: HashMap<Uuid, HashSet<String>> = HashMap::new();
        let mut indexed: HashSet<String> = HashSet::new();
        // The inbox first, so what the user looks at is complete before the
        // budget runs out; then the rest of the mailbox, newest first.
        'passes: for label in [Some("INBOX"), None] {
            let mut page_token: Option<String> = None;
            loop {
                let page = waiting_out_quota(Patience::GMAIL, || {
                    gmail.messages_find(&token, 100, page_token.as_deref(), label, None)
                })
                .await
                .map_err(|error| anyhow!(error))?;
                let messages = page
                    .get("messages")
                    .and_then(Value::as_array)
                    .cloned()
                    .unwrap_or_default();
                for message in messages {
                    if seen >= limit {
                        break 'passes;
                    }
                    let Some(id) = message.get("id").and_then(Value::as_str) else {
                        continue;
                    };
                    if !indexed.insert(id.to_string()) {
                        continue;
                    }
                    time::sleep(Spread::FIRST_INDEX.pause_before(seen)).await;
                    // The index can outlast the token it began with.
                    token = gmail.access_token(&self.backend.store, account).await?;
                    match self
                        .cache_message_outline(account, &token, id, Patience::GMAIL)
                        .await
                    {
                        Ok(Some(cached)) => {
                            affected_threads.insert(cached.thread_id);
                            thread_labels
                                .entry(cached.thread_id)
                                .or_default()
                                .extend(cached.labels);
                        }
                        Ok(None) => {}
                        // Past the waiting, the rest would be refused too:
                        // the index stops and is run again, not left with
                        // holes nobody knows of.
                        Err(error) if over_quota(&error) => return Err(error),
                        Err(_) => {}
                    }
                    seen += 1;
                }
                page_token = page
                    .get("nextPageToken")
                    .and_then(Value::as_str)
                    .map(str::to_string);
                if page_token.is_none() {
                    break;
                }
            }
        }

        // A thread's labels are the union over its indexed messages, replacing
        // whatever an earlier index left behind.
        for (thread_id, labels) in &thread_labels {
            let labels: Vec<String> = labels.iter().cloned().collect();
            self.backend
                .store
                .set_thread_labels(*thread_id, &labels)
                .await?;
        }

        if let Some(history_id) = profile.history_id.as_deref() {
            self.backend
                .store
                .set_history_cursor(account.id, history_id)
                .await?;
        }
        self.watch_account(account).await?;

        let upserts = self
            .summaries_for_threads(account.id, &affected_threads)
            .await?;
        self.publish_patch(account.id, upserts, Vec::new(), false);
        tracing::info!(
            account_id = %account.id,
            indexed = seen,
            "initial mailbox index complete"
        );
        Ok(())
    }

    async fn summaries_for_threads(
        &self,
        account_id: Uuid,
        threads: &HashSet<Uuid>,
    ) -> Result<Vec<ThreadSummary>> {
        let mut output = Vec::new();
        for thread_id in threads {
            if let Some(summary) = self
                .backend
                .store
                .thread_summary(account_id, *thread_id)
                .await?
            {
                output.push(summary);
            }
        }
        Ok(output)
    }

    fn publish_patch(
        &self,
        account_id: Uuid,
        upserts: Vec<ThreadSummary>,
        deleted_thread_ids: Vec<ID>,
        reset_required: bool,
    ) {
        self.backend.bus.publish(Event::ListPatch(ListPatch {
            account_id: ID::from(account_id.to_string()),
            cursor: Utc::now().timestamp_micros().to_string(),
            reset_required,
            upserts,
            deleted_thread_ids,
        }));
    }
}

/// Whether a failed read was Google refusing the account for being over its
/// allowance.
fn over_quota(error: &anyhow::Error) -> bool {
    error
        .downcast_ref::<GmailError>()
        .is_some_and(GmailError::rate_limited)
}

#[cfg(test)]
mod tests;
