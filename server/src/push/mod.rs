//! Telling a person's devices that mail has arrived.
//!
//! This server never speaks to Apple. It asks the notification relay
//! (`PUSH_RELAY_URL`) to reach each registered device: a silent push that
//! wakes the app, and for each new message an alert sealed with a key only
//! the device holds. How long each took is recorded, so the server's share
//! of the time from Gmail's announcement to the alert can be read at any
//! time.

use std::sync::Arc;

use anyhow::Result;
use async_trait::async_trait;
use chrono::{DateTime, Utc};

use crate::services::{Account, NewPushDelivery, PushDeliveryKind, PushDevice, Store};

mod relay;

pub use relay::{RelayPusher, takes_sealed_alerts};

const MAX_ALERT_TITLE: usize = 120;

const MAX_ALERT_BODY: usize = 180;

const MAX_ALERTS_PER_DELTA: usize = 5;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PushKind {
    Alert,
    Silent,
}

impl PushKind {
    pub fn as_str(self) -> &'static str {
        match self {
            PushKind::Alert => "alert",
            PushKind::Silent => "silent",
        }
    }
}

/// One new-mail item from a webhook delta, used to build the visible alert.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct NewMailNotice {
    pub message_id: String,
    /// A later alert for the same thread replaces an older one.
    pub thread_id: String,
    pub subject: String,
    pub from: String,
    /// The sender's address, for the picture beside the alert.
    pub from_email: String,
    pub snippet: String,
}

/// What a visible alert says, cut to the lengths a device shows.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AlertText {
    pub title: String,
    pub body: String,
    pub sender_name: String,
    pub sender_email: String,
    pub thread_id: String,
    pub message_id: String,
}

/// One thing to tell one device.
#[derive(Clone, Debug)]
pub struct PushMessage {
    pub kind: PushKind,
    pub cursor: String,
    pub account_id: String,
    /// When Gmail announced the mail. The app measures its own share of
    /// the time to the alert from it.
    pub event_at: DateTime<Utc>,
    /// The number for the app's icon, when it is known.
    pub badge: Option<i64>,
    /// Present on an alert, absent on a silent push.
    pub alert: Option<AlertText>,
}

impl PushMessage {
    pub fn silent(cursor: &str, account_id: &str, event_at: DateTime<Utc>) -> Self {
        Self {
            kind: PushKind::Silent,
            cursor: cursor.to_string(),
            account_id: account_id.to_string(),
            event_at,
            badge: None,
            alert: None,
        }
    }

    pub fn with_badge(mut self, badge: i64) -> Self {
        self.badge = Some(badge.max(0));
        self
    }

    pub fn alert(
        cursor: &str,
        account_id: &str,
        event_at: DateTime<Utc>,
        mail: &NewMailNotice,
    ) -> Self {
        Self {
            kind: PushKind::Alert,
            cursor: cursor.to_string(),
            account_id: account_id.to_string(),
            event_at,
            badge: None,
            alert: Some(AlertText {
                title: truncate(&subject_or_placeholder(&mail.subject), MAX_ALERT_TITLE),
                body: truncate(&snippet_or_from(mail), MAX_ALERT_BODY),
                sender_name: truncate(&mail.from, MAX_ALERT_TITLE),
                sender_email: mail.from_email.clone(),
                thread_id: mail.thread_id.clone(),
                message_id: mail.message_id.clone(),
            }),
        }
    }
}

fn subject_or_placeholder(subject: &str) -> String {
    let trimmed = subject.trim();
    if trimmed.is_empty() {
        "New mail".to_string()
    } else {
        trimmed.to_string()
    }
}

fn snippet_or_from(mail: &NewMailNotice) -> String {
    let snippet = mail.snippet.trim();
    if !snippet.is_empty() {
        return snippet.to_string();
    }
    let from = mail.from.trim();
    if from.is_empty() {
        "You have new mail".to_string()
    } else {
        from.to_string()
    }
}

fn truncate(value: &str, limit: usize) -> String {
    let mut output = value.chars().take(limit).collect::<String>();
    if value.chars().count() > limit {
        output.push('…');
    }
    output
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PushStatus {
    Accepted,
    Failed,
    Unregistered,
}

impl PushStatus {
    pub fn as_str(self) -> &'static str {
        match self {
            PushStatus::Accepted => "accepted",
            PushStatus::Failed => "failed",
            PushStatus::Unregistered => "unregistered",
        }
    }
}

#[derive(Clone, Debug)]
pub struct PushReceipt {
    pub status: PushStatus,
    pub error: Option<String>,
}

impl PushReceipt {
    pub fn accepted() -> Self {
        Self {
            status: PushStatus::Accepted,
            error: None,
        }
    }

    pub fn failed(error: impl Into<String>) -> Self {
        Self {
            status: PushStatus::Failed,
            error: Some(error.into()),
        }
    }

    pub fn unregistered(error: impl Into<String>) -> Self {
        Self {
            status: PushStatus::Unregistered,
            error: Some(error.into()),
        }
    }
}

#[async_trait]
pub trait PushSending: Send + Sync {
    async fn send(&self, device: &PushDevice, message: &PushMessage) -> Result<PushReceipt>;
}

/// Fans a webhook delta out to every registered device and records the
/// server-observable delivery latency.
#[derive(Clone)]
pub struct NotificationService {
    store: Arc<Store>,
    pusher: Arc<dyn PushSending>,
}

impl NotificationService {
    pub fn new(store: Arc<Store>, pusher: Arc<dyn PushSending>) -> Self {
        Self { store, pusher }
    }

    /// `event_at` is the Gmail webhook receipt timestamp. Errors are recorded
    /// per device; a push failure never fails the mailbox pipeline.
    pub async fn deliver(
        &self,
        account: &Account,
        cursor: &str,
        event_at: DateTime<Utc>,
        new_mail: &[NewMailNotice],
    ) -> Result<()> {
        let devices = self.store.push_devices(account.id).await?;
        if devices.is_empty() {
            return Ok(());
        }
        let delta_completed_at = Utc::now();
        let account_id = account.id.to_string();
        // The icon shows unread inbox threads. Without a count the alert
        // still goes out and the app sets the number when it next syncs.
        let badge = match self.store.unread_inbox_count(account.id).await {
            Ok(count) => Some(count),
            Err(error) => {
                tracing::warn!(account = %account.id, %error, "could not count unread threads");
                None
            }
        };

        for device in devices {
            let mut unregistered = false;
            let silent = PushMessage::silent(cursor, &account_id, event_at);
            unregistered |= self
                .send_and_record(account.id, &device, &silent, event_at, delta_completed_at)
                .await
                == PushStatus::Unregistered;

            for mail in new_mail.iter().take(MAX_ALERTS_PER_DELTA) {
                let mut alert = PushMessage::alert(cursor, &account_id, event_at, mail);
                if let Some(badge) = badge {
                    alert = alert.with_badge(badge);
                }
                unregistered |= self
                    .send_and_record(account.id, &device, &alert, event_at, delta_completed_at)
                    .await
                    == PushStatus::Unregistered;
            }

            // Drop the token only after every attempt for it is recorded, so
            // the telemetry rows keep their device reference.
            if unregistered {
                if let Err(error) = self
                    .store
                    .delete_push_device(account.id, &device.token)
                    .await
                {
                    tracing::warn!(%error, device_id = %device.id, "failed to drop a device the relay no longer knows");
                }
            }
        }
        Ok(())
    }

    async fn send_and_record(
        &self,
        account_id: uuid::Uuid,
        device: &PushDevice,
        message: &PushMessage,
        event_at: DateTime<Utc>,
        delta_completed_at: DateTime<Utc>,
    ) -> PushStatus {
        let sent_at = Utc::now();
        let (status, error) = match self.pusher.send(device, message).await {
            Ok(receipt) => (receipt.status, receipt.error),
            Err(error) => (PushStatus::Failed, Some(error.to_string())),
        };
        let kind = match message.kind {
            PushKind::Alert => PushDeliveryKind::Alert,
            PushKind::Silent => PushDeliveryKind::Silent,
        };
        if let Err(error) = self
            .store
            .record_push_delivery(NewPushDelivery {
                account_id,
                device_id: Some(device.id),
                kind,
                status: status.as_str().to_string(),
                event_at,
                delta_completed_at,
                sent_at,
                error,
            })
            .await
        {
            tracing::warn!(%error, device_id = %device.id, "failed to record push delivery");
        }
        tracing::debug!(
            device_id = %device.id,
            kind = message.kind.as_str(),
            status = status.as_str(),
            latency_ms = (sent_at - event_at).num_milliseconds(),
            "push attempted"
        );
        status
    }
}

#[cfg(test)]
mod tests;
