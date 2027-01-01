//! Archive, trash, labels, read marks and snoozes, done in Gmail and in the cache.

use std::collections::HashSet;

use anyhow::{Result, anyhow};
use chrono::{DateTime, Utc};
use uuid::Uuid;

use crate::graphql::types::TriageAction;
use crate::push::NewMailNotice;
use crate::services::Account;

use super::SyncService;
use super::pace::{Patience, waiting_out_quota};

impl SyncService {
    /// Apply one triage action to a thread in Gmail, then to the cache, and
    /// publish the changed summary. Gmail is changed first so a failure
    /// leaves the cache telling the truth.
    pub async fn triage_thread(
        &self,
        account: &Account,
        thread_id: Uuid,
        action: TriageAction,
        label_ids: &[Uuid],
        snooze_until: Option<DateTime<Utc>>,
    ) -> Result<()> {
        let store = &self.backend.store;
        let Some(provider_thread_id) = store.thread_provider_id(account.id, thread_id).await?
        else {
            return Err(anyhow!("thread not found"));
        };
        let own = |ids: &[&str]| -> Vec<String> { ids.iter().map(|id| id.to_string()).collect() };
        let (add, remove) = match action {
            TriageAction::Archive | TriageAction::Snooze => (Vec::new(), own(&["INBOX"])),
            TriageAction::MoveToInbox | TriageAction::Unsnooze => (own(&["INBOX"]), Vec::new()),
            TriageAction::MarkRead => (Vec::new(), own(&["UNREAD"])),
            TriageAction::MarkUnread => (own(&["UNREAD"]), Vec::new()),
            TriageAction::Star => (own(&["STARRED"]), Vec::new()),
            TriageAction::Unstar => (Vec::new(), own(&["STARRED"])),
            // Gmail takes a trashed thread out of the inbox.
            TriageAction::Trash => (own(&["TRASH"]), own(&["INBOX"])),
            TriageAction::Untrash => (Vec::new(), own(&["TRASH"])),
            TriageAction::ApplyLabel | TriageAction::RemoveLabel => {
                let labels = store.provider_label_ids(account.id, label_ids).await?;
                if labels.is_empty() {
                    return Err(anyhow!("no known label to change"));
                }
                if action == TriageAction::ApplyLabel {
                    (labels, Vec::new())
                } else {
                    (Vec::new(), labels)
                }
            }
        };
        let until = match action {
            TriageAction::Snooze => {
                let until = snooze_until.ok_or_else(|| anyhow!("snoozeUntil is required"))?;
                if until <= Utc::now() {
                    return Err(anyhow!("snoozeUntil must be in the future"));
                }
                Some(until)
            }
            _ => None,
        };

        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, account)
            .await
            .map_err(|error| anyhow!(error))?;
        // Refused for the account's allowance, it is tried again for a few
        // seconds before the person is told.
        waiting_out_quota(Patience::SOMEONE_WAITING, || async {
            match action {
                TriageAction::Trash => gmail.trash_thread(&token, &provider_thread_id).await,
                TriageAction::Untrash => gmail.untrash_thread(&token, &provider_thread_id).await,
                _ => {
                    gmail
                        .modify_thread(&token, &provider_thread_id, &add, &remove)
                        .await
                }
            }
        })
        .await
        .map_err(|error| anyhow!(error))?;

        store.change_thread_labels(thread_id, &add, &remove).await?;
        match action {
            TriageAction::MarkRead => store.set_thread_read(thread_id, true).await?,
            TriageAction::MarkUnread => store.set_thread_read(thread_id, false).await?,
            TriageAction::Snooze => store.set_snooze(thread_id, until).await?,
            // Any move ends a snooze; the thread stays where the user put it.
            TriageAction::Archive
            | TriageAction::MoveToInbox
            | TriageAction::Unsnooze
            | TriageAction::Trash => store.set_snooze(thread_id, None).await?,
            _ => {}
        }

        let upserts = self
            .summaries_for_threads(account.id, &HashSet::from([thread_id]))
            .await?;
        self.publish_patch(account.id, upserts, Vec::new(), false);
        Ok(())
    }

    /// Bring back every snoozed thread whose time has come: into the Gmail
    /// inbox, unread, and at the top of the list.
    pub async fn wake_snoozed(&self) -> Result<usize> {
        let store = &self.backend.store;
        let due = store.due_snoozes(100).await?;
        let mut woken = 0;
        for (account_id, thread_id) in due {
            let Some(account) = store.account_by_id(account_id).await? else {
                continue;
            };
            match self.wake_thread(&account, thread_id).await {
                Ok(()) => woken += 1,
                Err(error) => {
                    tracing::error!(%account_id, %thread_id, %error, "snooze wake failed");
                }
            }
        }
        Ok(woken)
    }

    pub(super) async fn wake_thread(&self, account: &Account, thread_id: Uuid) -> Result<()> {
        let store = &self.backend.store;
        let Some(provider_thread_id) = store.thread_provider_id(account.id, thread_id).await?
        else {
            return store.set_snooze(thread_id, None).await;
        };
        let add = vec!["INBOX".to_string(), "UNREAD".to_string()];
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, account)
            .await
            .map_err(|error| anyhow!(error))?;
        match gmail
            .modify_thread(&token, &provider_thread_id, &add, &[])
            .await
        {
            Ok(_) => {}
            // The thread is gone from Gmail; drop the snooze so it is not retried.
            Err(error) if error.status == Some(reqwest::StatusCode::NOT_FOUND) => {
                return store.set_snooze(thread_id, None).await;
            }
            Err(error) => return Err(anyhow!(error)),
        }
        store.change_thread_labels(thread_id, &add, &[]).await?;
        store.set_thread_read(thread_id, false).await?;
        store.mark_resurfaced(thread_id).await?;

        let upserts = self
            .summaries_for_threads(account.id, &HashSet::from([thread_id]))
            .await?;
        let reminder = upserts.first().map(|summary| NewMailNotice {
            message_id: thread_id.to_string(),
            thread_id: thread_id.to_string(),
            subject: format!("Reminder: {}", summary.subject),
            from: summary
                .participants
                .first()
                .map(|participant| {
                    participant
                        .name
                        .clone()
                        .filter(|name| !name.trim().is_empty())
                        .unwrap_or_else(|| participant.email.clone())
                })
                .unwrap_or_default(),
            from_email: summary
                .participants
                .first()
                .map(|participant| participant.email.clone())
                .unwrap_or_default(),
            snippet: summary.snippet.clone(),
        });
        self.publish_patch(account.id, upserts, Vec::new(), false);

        // The reminder is the point of a snooze, so it notifies like new mail.
        if let (Some(notifications), Some(reminder)) = (self.backend.notifications(), reminder) {
            let now = Utc::now();
            if let Err(error) = notifications
                .deliver(
                    account,
                    &now.timestamp_micros().to_string(),
                    now,
                    &[reminder],
                )
                .await
            {
                tracing::error!(account_id = %account.id, %error, "snooze reminder push failed");
            }
        }
        Ok(())
    }
}
