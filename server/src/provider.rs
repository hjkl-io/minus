//! Narrow provider surface used by the outbound queue.
//!
//! Keeping this behind a trait lets the queue worker run against a fake
//! provider in integration tests without weakening the real Gmail path.

use async_trait::async_trait;

use crate::gmail::{GmailClient, GmailError, ReplyTarget};
use crate::services::{Account, Store};
use std::error;
use std::fmt;

#[derive(Debug, Clone)]
pub struct DispatchError {
    pub message: String,
    pub retryable: bool,
    pub permanent: bool,
}

impl DispatchError {
    pub fn retryable(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            retryable: true,
            permanent: false,
        }
    }

    pub fn permanent(message: impl Into<String>) -> Self {
        Self {
            message: message.into(),
            retryable: false,
            permanent: true,
        }
    }
}

impl From<GmailError> for DispatchError {
    fn from(error: GmailError) -> Self {
        Self {
            message: error.to_string(),
            retryable: error.retryable(),
            permanent: error.permanent(),
        }
    }
}

impl fmt::Display for DispatchError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl error::Error for DispatchError {}

#[async_trait]
pub trait MailProvider: Send + Sync {
    async fn access_token(&self, store: &Store, account: &Account)
    -> Result<String, DispatchError>;
    async fn find_sent(
        &self,
        access_token: &str,
        rfc822_message_id: &str,
    ) -> Result<Option<String>, DispatchError>;
    async fn send_raw(&self, access_token: &str, raw: &str) -> Result<String, DispatchError>;
    /// Sends a message that carries attachments: the whole RFC 5322 message
    /// as bytes, which is too large for the call `send_raw` makes.
    async fn send_mime(&self, access_token: &str, mime: Vec<u8>) -> Result<String, DispatchError>;
    /// Where an answer to one of the account's messages belongs. `None`
    /// from a provider that keeps answers together by itself.
    async fn reply_target(
        &self,
        _access_token: &str,
        _provider_message_id: &str,
    ) -> Result<Option<ReplyTarget>, DispatchError> {
        Ok(None)
    }
    /// As `send_raw`, into a thread the provider already has.
    async fn send_raw_in(
        &self,
        access_token: &str,
        raw: &str,
        _thread_id: Option<&str>,
    ) -> Result<String, DispatchError> {
        self.send_raw(access_token, raw).await
    }
    /// As `send_mime`, into a thread the provider already has.
    async fn send_mime_in(
        &self,
        access_token: &str,
        mime: Vec<u8>,
        _thread_id: Option<&str>,
    ) -> Result<String, DispatchError> {
        self.send_mime(access_token, mime).await
    }
    async fn archive(
        &self,
        access_token: &str,
        provider_message_id: &str,
    ) -> Result<(), DispatchError>;
}

#[async_trait]
impl MailProvider for GmailClient {
    async fn access_token(
        &self,
        store: &Store,
        account: &Account,
    ) -> Result<String, DispatchError> {
        GmailClient::access_token(self, store, account)
            .await
            .map_err(Into::into)
    }

    async fn find_sent(
        &self,
        access_token: &str,
        rfc822_message_id: &str,
    ) -> Result<Option<String>, DispatchError> {
        GmailClient::find_sent_message(self, access_token, rfc822_message_id)
            .await
            .map_err(Into::into)
    }

    async fn send_raw(&self, access_token: &str, raw: &str) -> Result<String, DispatchError> {
        let value = GmailClient::send_raw(self, access_token, raw)
            .await
            .map_err(DispatchError::from)?;
        Ok(value
            .get("id")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string())
    }

    async fn send_mime(&self, access_token: &str, mime: Vec<u8>) -> Result<String, DispatchError> {
        let value = GmailClient::send_mime(self, access_token, mime)
            .await
            .map_err(DispatchError::from)?;
        Ok(value
            .get("id")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string())
    }

    async fn reply_target(
        &self,
        access_token: &str,
        provider_message_id: &str,
    ) -> Result<Option<ReplyTarget>, DispatchError> {
        GmailClient::reply_target(self, access_token, provider_message_id)
            .await
            .map(Some)
            .map_err(Into::into)
    }

    async fn send_raw_in(
        &self,
        access_token: &str,
        raw: &str,
        thread_id: Option<&str>,
    ) -> Result<String, DispatchError> {
        let value = GmailClient::send_raw_in(self, access_token, raw, thread_id)
            .await
            .map_err(DispatchError::from)?;
        Ok(value
            .get("id")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string())
    }

    async fn send_mime_in(
        &self,
        access_token: &str,
        mime: Vec<u8>,
        thread_id: Option<&str>,
    ) -> Result<String, DispatchError> {
        let value = GmailClient::send_mime_in(self, access_token, mime, thread_id)
            .await
            .map_err(DispatchError::from)?;
        Ok(value
            .get("id")
            .and_then(serde_json::Value::as_str)
            .unwrap_or_default()
            .to_string())
    }

    async fn archive(
        &self,
        access_token: &str,
        provider_message_id: &str,
    ) -> Result<(), DispatchError> {
        GmailClient::modify_message(
            self,
            access_token,
            provider_message_id,
            &[],
            &["INBOX".to_string()],
        )
        .await
        .map(|_| ())
        .map_err(Into::into)
    }
}
