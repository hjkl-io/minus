//! An account's send-as addresses and labels, read from Gmail.

use std::collections::HashMap;
use std::sync::{LazyLock, Mutex, PoisonError};
use std::time::Instant;

use anyhow::{Result, anyhow};
use serde_json::Value;
use uuid::Uuid;

use crate::gmail::signature_text;
use crate::services::{Account, SendAs, StoredLabel};
use std::time;

use super::SyncService;

/// How long the send-as addresses and their signatures are taken as read
/// before Gmail is asked again.
pub(super) const SEND_AS_MAX_AGE: time::Duration = time::Duration::from_secs(60 * 60);

/// When each account's send-as addresses were last asked for by this
/// process. A restart forgets it, which only means one more question.
pub(super) static SEND_AS_ASKED: LazyLock<Mutex<HashMap<Uuid, Instant>>> =
    LazyLock::new(|| Mutex::new(HashMap::new()));

impl SyncService {
    /// Stores the addresses Gmail lets this account send from. Only
    /// verified ones count; the primary address is always verified.
    pub async fn refresh_send_as(&self, account: &Account, token: &str) -> Result<()> {
        let gmail = self.backend.gmail()?;
        let value = gmail
            .send_as_list(token)
            .await
            .map_err(|error| anyhow!(error))?;
        let addresses: Vec<SendAs> = value
            .get("sendAs")
            .and_then(Value::as_array)
            .map(Vec::as_slice)
            .unwrap_or_default()
            .iter()
            .filter(|entry| {
                entry.get("isPrimary").and_then(Value::as_bool) == Some(true)
                    || entry.get("verificationStatus").and_then(Value::as_str) == Some("accepted")
            })
            .filter_map(|entry| {
                let email = entry.get("sendAsEmail").and_then(Value::as_str)?;
                Some(SendAs {
                    email: email.to_string(),
                    name: entry
                        .get("displayName")
                        .and_then(Value::as_str)
                        .map(str::trim)
                        .filter(|name| !name.is_empty())
                        .map(str::to_string),
                    is_default: entry.get("isDefault").and_then(Value::as_bool) == Some(true),
                    signature: entry
                        .get("signature")
                        .and_then(Value::as_str)
                        .and_then(signature_text),
                })
            })
            .collect();
        self.backend.store.set_send_as(account.id, &addresses).await
    }

    /// Reads the send-as addresses again unless they were read within the
    /// hour, so a signature or an alias changed in Gmail reaches the app
    /// without signing in again. A failure is logged and what is stored
    /// stays in use.
    pub async fn refresh_send_as_if_stale(&self, account_id: Uuid) {
        {
            let mut asked = SEND_AS_ASKED.lock().unwrap_or_else(PoisonError::into_inner);
            let now = Instant::now();
            if asked
                .get(&account_id)
                .is_some_and(|at| now.duration_since(*at) < SEND_AS_MAX_AGE)
            {
                return;
            }
            // Claimed before the request, so two callers do not both ask.
            asked.insert(account_id, now);
        }
        let read = async {
            let store = &self.backend.store;
            let account = store
                .account_by_id(account_id)
                .await?
                .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
            let token = self
                .backend
                .gmail()?
                .access_token(store, &account)
                .await
                .map_err(|error| anyhow!(error))?;
            self.refresh_send_as(&account, &token).await
        };
        if let Err(error) = read.await {
            tracing::warn!(%account_id, %error, "could not refresh send-as addresses");
        }
    }

    pub async fn refresh_labels(&self, account: &Account, token: &str) -> Result<()> {
        let gmail = self.backend.gmail()?;
        let value = gmail
            .labels_list(token)
            .await
            .map_err(|error| anyhow!(error))?;
        let labels = value
            .get("labels")
            .and_then(Value::as_array)
            .cloned()
            .unwrap_or_default();
        for label in labels {
            let Some(provider_id) = label.get("id").and_then(Value::as_str) else {
                continue;
            };
            let name = label
                .get("name")
                .and_then(Value::as_str)
                .unwrap_or(provider_id);
            let kind = if label.get("type").and_then(Value::as_str) == Some("system") {
                "system"
            } else {
                "user"
            };
            let color = label
                .pointer("/color/backgroundColor")
                .and_then(Value::as_str)
                .map(str::to_string);
            let unread = label
                .get("messagesUnread")
                .and_then(Value::as_i64)
                .unwrap_or(0) as i32;
            self.backend
                .store
                .upsert_label(
                    account.id,
                    &StoredLabel {
                        id: Uuid::new_v4(),
                        provider_label_id: Some(provider_id.to_string()),
                        name: name.to_string(),
                        kind: kind.to_string(),
                        color,
                        unread_count: unread,
                    },
                )
                .await?;
        }
        Ok(())
    }
}
