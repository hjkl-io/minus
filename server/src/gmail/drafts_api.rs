//! Gmail's draft calls.

use anyhow::Result;
use reqwest::Method;
use serde_json::Value;

use super::{GmailClient, GmailError, url_encode};

impl GmailClient {
    /// The account's drafts, newest first: their ids only.
    pub async fn drafts_list(&self, access_token: &str, most: usize) -> Result<Value, GmailError> {
        self.request(
            Method::GET,
            &format!("/gmail/v1/users/me/drafts?maxResults={most}"),
            access_token,
            None,
        )
        .await
    }

    /// One draft, with its whole message.
    pub async fn draft_get(&self, access_token: &str, id: &str) -> Result<Value, GmailError> {
        self.request(
            Method::GET,
            &format!("/gmail/v1/users/me/drafts/{}?format=full", url_encode(id)),
            access_token,
            None,
        )
        .await
    }

    pub async fn draft_create(&self, access_token: &str, body: Value) -> Result<Value, GmailError> {
        self.request(
            Method::POST,
            "/gmail/v1/users/me/drafts",
            access_token,
            Some(body),
        )
        .await
    }

    /// Writes a draft again, in place. Gmail gives its message a new id.
    pub async fn draft_update(
        &self,
        access_token: &str,
        id: &str,
        body: Value,
    ) -> Result<Value, GmailError> {
        self.request(
            Method::PUT,
            &format!("/gmail/v1/users/me/drafts/{}", url_encode(id)),
            access_token,
            Some(body),
        )
        .await
    }

    pub async fn draft_delete(&self, access_token: &str, id: &str) -> Result<Value, GmailError> {
        self.request(
            Method::DELETE,
            &format!("/gmail/v1/users/me/drafts/{}", url_encode(id)),
            access_token,
            None,
        )
        .await
    }
}
