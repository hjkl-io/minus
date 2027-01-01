//! Sending through the notification relay.

use std::time::Duration as StdDuration;

use anyhow::{Context, Result};
use async_trait::async_trait;
use reqwest::Client;
use serde_json::{Value, json};
use sha2::{Digest, Sha256};

use crate::seal;
use crate::services::PushDevice;

use super::{PushMessage, PushReceipt, PushSending};

/// Asks the relay to reach a device, with the key the device got from the
/// relay and handed to this server.
///
/// For a device that gave a key of its own for alerts, a new-mail alert is
/// sealed with it and the relay passes on what it cannot read. For any
/// other device the relay sends a silent push and nothing else: the app
/// wakes, asks this server what is new, and says so itself. Either way no
/// text of any mail is readable outside this server and the device.
pub struct RelayPusher {
    pub(super) http: Client,
    pub(super) endpoint: String,
}

impl RelayPusher {
    pub fn new(relay: &str) -> Self {
        Self {
            http: Client::builder()
                .timeout(StdDuration::from_secs(15))
                .build()
                .unwrap_or_default(),
            endpoint: format!("{}/v1/notify", relay.trim_end_matches('/')),
        }
    }
}

#[async_trait]
impl PushSending for RelayPusher {
    async fn send(&self, device: &PushDevice, message: &PushMessage) -> Result<PushReceipt> {
        let Some(key) = device.relay_key.as_deref() else {
            return Ok(PushReceipt::failed(
                "the device has not registered with the relay",
            ));
        };
        let response = self
            .http
            .post(&self.endpoint)
            .bearer_auth(key)
            .json(&relay_request(device, message)?)
            .send()
            .await
            .context("relay request failed")?;
        let status = response.status();
        if status.is_success() {
            return Ok(PushReceipt::accepted());
        }
        let reason = response
            .json::<Value>()
            .await
            .ok()
            .and_then(|value| {
                value
                    .get("error")
                    .and_then(Value::as_str)
                    .map(str::to_string)
            })
            .unwrap_or_else(|| format!("the relay returned HTTP {status}"));
        // The relay no longer knows the key: the device has to register
        // again, which it does at its next start.
        if status == reqwest::StatusCode::GONE || status == reqwest::StatusCode::UNAUTHORIZED {
            return Ok(PushReceipt::unregistered(reason));
        }
        Ok(PushReceipt::failed(reason))
    }
}

/// True for a device the relay can carry a readable alert to: it has the
/// relay's key and gave a key of its own to seal alerts with.
pub fn takes_sealed_alerts(device: &PushDevice) -> bool {
    device.relay_key.is_some() && sealing_key(device).is_some()
}

pub(super) fn sealing_key(device: &PushDevice) -> Option<[u8; seal::KEY_BYTES]> {
    device.alert_key.as_deref().and_then(seal::device_key)
}

/// What the relay is asked. Always the number for the icon; for an alert
/// to a device that can open one, the alert sealed for it and a name under
/// which a later alert for the same thread replaces this one. The name is
/// a hash, so neither the relay nor Apple sees which thread it is.
pub(super) fn relay_request(device: &PushDevice, message: &PushMessage) -> Result<Value> {
    let (Some(alert), Some(key)) = (message.alert.as_ref(), sealing_key(device)) else {
        return Ok(json!({ "badge": message.badge }));
    };
    let readable = json!({
        "title": alert.title,
        "body": alert.body,
        "senderName": alert.sender_name,
        "senderEmail": alert.sender_email,
        "threadId": alert.thread_id,
        "messageId": alert.message_id,
        "accountId": message.account_id,
        "cursor": message.cursor,
        "eventAt": message.event_at.to_rfc3339(),
    });
    let sealed = seal::seal(&key, &serde_json::to_vec(&readable)?)?;
    let collapse = Sha256::digest(alert.thread_id.as_bytes())
        .iter()
        .take(16)
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>();
    Ok(json!({ "badge": message.badge, "sealed": sealed, "collapse": collapse }))
}
