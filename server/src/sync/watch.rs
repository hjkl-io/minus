//! Keeping watch: Gmail's push notifications, the poll behind them and the worker that runs both.

use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use chrono::{DateTime, Duration, Utc};
use serde_json::Value;

use crate::gmail;
use crate::services::Account;
use std::time;
use tokio::time as tokio_time;
use tokio::time::MissedTickBehavior;

use super::SyncService;

pub struct SyncWorker {
    pub(super) service: Arc<SyncService>,
}

impl SyncWorker {
    pub fn new(service: Arc<SyncService>) -> Self {
        Self { service }
    }

    pub async fn run(self) {
        if let Err(error) = self.service.rearm_watches().await {
            tracing::error!(%error, "startup watch re-arm failed");
        }
        let mut ticker = tokio_time::interval(time::Duration::from_secs(30 * 60));
        ticker.set_missed_tick_behavior(MissedTickBehavior::Skip);
        let mut snoozes = tokio_time::interval(time::Duration::from_secs(30));
        snoozes.set_missed_tick_behavior(MissedTickBehavior::Skip);
        let config = self.service.backend.config.clone();
        let polls = config.polls_gmail();
        if polls {
            tracing::info!(
                every_seconds = config.gmail_poll_seconds,
                "no Pub/Sub topic is set; asking Gmail for news at an interval"
            );
        }
        let mut poll = tokio_time::interval(time::Duration::from_secs(config.gmail_poll_seconds));
        poll.set_missed_tick_behavior(MissedTickBehavior::Delay);
        loop {
            tokio::select! {
                _ = poll.tick(), if polls => {
                    if let Err(error) = self.service.poll_mailboxes().await {
                        tracing::error!(%error, "asking Gmail for news failed");
                    }
                }
                _ = ticker.tick() => {
                    if let Err(error) = self.service.rearm_watches().await {
                        tracing::error!(%error, "watch re-arm sweep failed");
                    }
                }
                _ = snoozes.tick() => {
                    match self.service.wake_snoozed().await {
                        Ok(0) => {}
                        Ok(woken) => tracing::info!(woken, "snoozed threads returned to the inbox"),
                        Err(error) => tracing::error!(%error, "snooze wake sweep failed"),
                    }
                }
            }
        }
    }
}

/// Decode the Pub/Sub push envelope and return `(emailAddress, historyId)`.
pub fn decode_pubsub_push(body: &Value) -> Result<Option<(String, String)>> {
    let data = body
        .pointer("/message/data")
        .and_then(Value::as_str)
        .context("pubsub push body has no message.data")?;
    let decoded = gmail::b64url_decode(data)
        .ok_or_else(|| anyhow!("pubsub message.data is not valid base64"))?;
    let payload: Value = serde_json::from_str(&decoded).context("decode pubsub payload")?;
    let email = payload
        .get("emailAddress")
        .and_then(Value::as_str)
        .map(str::to_string);
    let history_id = payload.get("historyId").and_then(|value| match value {
        Value::String(value) => Some(value.clone()),
        Value::Number(value) => Some(value.to_string()),
        _ => None,
    });
    Ok(match (email, history_id) {
        (Some(email), Some(history_id)) => Some((email, history_id)),
        _ => None,
    })
}

impl SyncService {
    pub async fn watch_account(&self, account: &Account) -> Result<()> {
        let Some(gmail_config) = self.backend.config.gmail.as_ref() else {
            return Ok(());
        };
        let Some(topic) = gmail_config.pubsub_topic.as_deref() else {
            // Without a topic Gmail announces nothing, and the mailboxes
            // are asked at an interval instead: see `poll_mailboxes`.
            return Ok(());
        };
        let gmail = self.backend.gmail()?;
        let token = gmail.access_token(&self.backend.store, account).await?;
        let value = gmail
            .watch(&token, topic, &[])
            .await
            .map_err(|error| anyhow!(error))?;
        let expires_at = value
            .get("expiration")
            .and_then(Value::as_str)
            .and_then(|raw| raw.parse::<i64>().ok())
            .and_then(DateTime::<Utc>::from_timestamp_millis)
            .unwrap_or_else(|| Utc::now() + Duration::days(7));
        self.backend
            .store
            .set_watch_expiry(account.id, expires_at)
            .await?;
        if let Some(history_id) = value.get("historyId").and_then(Value::as_str) {
            if self.backend.store.sync_cursor(account.id).await?.is_none() {
                self.backend
                    .store
                    .set_history_cursor(account.id, history_id)
                    .await?;
            }
        }
        tracing::info!(
            account_id = %account.id,
            %expires_at,
            "gmail users.watch armed"
        );
        Ok(())
    }

    /// Asks Gmail where each mailbox stands and takes in what changed since
    /// the last look. This is how new mail is learned of on a server with
    /// no Pub/Sub topic. The cost is one small request per mailbox, and the
    /// work of a change only when there is one. Answers how many mailboxes
    /// had news.
    pub async fn poll_mailboxes(&self) -> Result<usize> {
        let gmail = self.backend.gmail()?;
        let mut changed = 0;
        for account in self.backend.store.gmail_accounts().await? {
            // A sign-in that has to be made again is not asked for until
            // it is: every look would fail the same way.
            if self.needs_reconnect(account.id).await {
                continue;
            }
            let looked_at = Utc::now();
            let history_id = match async {
                let token = gmail.access_token(&self.backend.store, &account).await?;
                let profile = gmail
                    .profile(&token)
                    .await
                    .map_err(|error| anyhow!(error))?;
                anyhow::Ok(profile.history_id)
            }
            .await
            {
                Ok(Some(history_id)) => history_id,
                Ok(None) => continue,
                Err(error) => {
                    tracing::warn!(account_id = %account.id, %error, "could not ask Gmail for news");
                    continue;
                }
            };
            let before = self
                .backend
                .store
                .sync_cursor(account.id)
                .await?
                .and_then(|cursor| cursor.last_history_id);
            if before.as_deref() == Some(history_id.as_str()) {
                continue;
            }
            match self
                .handle_push_at(&account.email, &history_id, looked_at)
                .await
            {
                Ok(()) => changed += 1,
                Err(error) => {
                    tracing::error!(account_id = %account.id, %error, "taking in polled changes failed")
                }
            }
        }
        Ok(changed)
    }

    /// Jittered re-arm loop. Gmail watches expire after ~7 days; re-arm well
    /// before that and spread accounts so a restart does not stampede.
    pub async fn rearm_watches(&self) -> Result<()> {
        let due = self
            .backend
            .store
            .accounts_due_for_watch(Utc::now() + Duration::days(1))
            .await?;
        for (index, account) in due.into_iter().enumerate() {
            if index > 0 {
                let jitter_ms =
                    Utc::now().timestamp_nanos_opt().unwrap_or(0).unsigned_abs() % 2_000;
                tokio_time::sleep(time::Duration::from_millis(jitter_ms)).await;
            }
            if let Err(error) = self.watch_account(&account).await {
                tracing::error!(account_id = %account.id, %error, "users.watch re-arm failed");
            }
        }
        Ok(())
    }
}
