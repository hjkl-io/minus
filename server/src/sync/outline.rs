//! A message known by its headers alone.
//!
//! Gmail charges a third as much for a message's headers as for the whole
//! of it, so the first index asks only for those: enough for the lists. The
//! body and the files are read with the rest of the conversation, the first
//! time it is opened.

use anyhow::{Result, anyhow};
use serde_json::Value;

use super::SyncService;
use super::history::{CachedMessage, Fetched};
use super::pace::{Patience, waiting_out_quota};
use crate::services::Account;

/// The headers a list row is made of, and the one that hints at files.
const OUTLINE_HEADERS: [&str; 6] = ["From", "To", "Cc", "Subject", "Date", "Content-Type"];

/// Whether a message's own type says it carries files. Mail with files is
/// sent as `multipart/mixed`; a body with pictures in it is not. Only a
/// hint: the whole message settles it when the conversation is opened.
pub(super) fn looks_to_carry_files(message: &Value) -> bool {
    message
        .pointer("/payload/headers")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|header| {
            header
                .get("name")
                .and_then(Value::as_str)
                .is_some_and(|name| name.eq_ignore_ascii_case("content-type"))
        })
        .filter_map(|header| header.get("value").and_then(Value::as_str))
        .any(|value| {
            value
                .trim_start()
                .to_ascii_lowercase()
                .starts_with("multipart/mixed")
        })
}

impl SyncService {
    /// Fetch one message's headers and write them to the cache, leaving
    /// its body for when the conversation is opened.
    pub(super) async fn cache_message_outline(
        &self,
        account: &Account,
        token: &str,
        provider_message_id: &str,
        patience: Patience,
    ) -> Result<Option<CachedMessage>> {
        let gmail = self.backend.gmail()?;
        let value = waiting_out_quota(patience, || {
            gmail.message_get(
                token,
                provider_message_id,
                "metadata",
                Some(OUTLINE_HEADERS.to_vec()),
            )
        })
        .await
        .map_err(|error| anyhow!(error))?;
        self.cache_fetched(account, &value, Fetched::Outline).await
    }
}

#[cfg(test)]
mod tests;
