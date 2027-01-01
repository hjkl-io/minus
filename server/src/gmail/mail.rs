//! Gmail's mail calls: history, messages, threads, labels and their changes.

use anyhow::Result;
use reqwest::Method;
use serde_json::Value;

use super::{GmailClient, GmailError, url_encode};

impl GmailClient {
    pub async fn watch(
        &self,
        access_token: &str,
        topic: &str,
        label_ids: &[String],
    ) -> Result<Value, GmailError> {
        let body = serde_json::json!({
            "topicName": topic,
            "labelIds": if label_ids.is_empty() { serde_json::json!(["INBOX"]) } else { serde_json::json!(label_ids) },
        });
        self.request(
            Method::POST,
            "/gmail/v1/users/me/watch",
            access_token,
            Some(body),
        )
        .await
    }

    pub async fn history_list(
        &self,
        access_token: &str,
        start_history_id: &str,
        page_token: Option<&str>,
    ) -> Result<Value, GmailError> {
        let mut path = format!(
            "/gmail/v1/users/me/history?startHistoryId={}&maxResults=100",
            url_encode(start_history_id)
        );
        if let Some(token) = page_token {
            path.push_str("&pageToken=");
            path.push_str(&url_encode(token));
        }
        self.request(Method::GET, &path, access_token, None).await
    }

    pub async fn messages_list(
        &self,
        access_token: &str,
        max_results: u32,
        page_token: Option<&str>,
    ) -> Result<Value, GmailError> {
        self.messages_find(access_token, max_results, page_token, None, None)
            .await
    }

    /// `messages.list` narrowed by one label, a Gmail search query, or both.
    pub async fn messages_find(
        &self,
        access_token: &str,
        max_results: u32,
        page_token: Option<&str>,
        label_id: Option<&str>,
        query: Option<&str>,
    ) -> Result<Value, GmailError> {
        let mut path = format!(
            "/gmail/v1/users/me/messages?maxResults={}",
            max_results.clamp(1, 500)
        );
        if let Some(label) = label_id {
            path.push_str("&labelIds=");
            path.push_str(&url_encode(label));
        }
        if let Some(query) = query {
            path.push_str("&q=");
            path.push_str(&url_encode(query));
        }
        if let Some(token) = page_token {
            path.push_str("&pageToken=");
            path.push_str(&url_encode(token));
        }
        self.request(Method::GET, &path, access_token, None).await
    }

    pub async fn message_get(
        &self,
        access_token: &str,
        id: &str,
        format: &str,
        metadata_headers: Option<Vec<&str>>,
    ) -> Result<Value, GmailError> {
        let mut path = format!(
            "/gmail/v1/users/me/messages/{}?format={}",
            url_encode(id),
            url_encode(format)
        );
        if let Some(headers) = metadata_headers {
            for header in headers {
                path.push_str("&metadataHeaders=");
                path.push_str(&url_encode(header));
            }
        }
        self.request(Method::GET, &path, access_token, None).await
    }

    pub async fn thread_get(
        &self,
        access_token: &str,
        id: &str,
        format: &str,
    ) -> Result<Value, GmailError> {
        let path = format!(
            "/gmail/v1/users/me/threads/{}?format={}",
            url_encode(id),
            url_encode(format)
        );
        self.request(Method::GET, &path, access_token, None).await
    }

    /// One attachment's content, base64url in `data`.
    pub async fn attachment_get(
        &self,
        access_token: &str,
        message_id: &str,
        attachment_id: &str,
    ) -> Result<Value, GmailError> {
        let path = format!(
            "/gmail/v1/users/me/messages/{}/attachments/{}",
            url_encode(message_id),
            url_encode(attachment_id)
        );
        self.request(Method::GET, &path, access_token, None).await
    }

    pub async fn labels_list(&self, access_token: &str) -> Result<Value, GmailError> {
        self.request(Method::GET, "/gmail/v1/users/me/labels", access_token, None)
            .await
    }

    /// The account's "Send mail as" addresses.
    pub async fn send_as_list(&self, access_token: &str) -> Result<Value, GmailError> {
        self.request(
            Method::GET,
            "/gmail/v1/users/me/settings/sendAs",
            access_token,
            None,
        )
        .await
    }

    pub async fn modify_message(
        &self,
        access_token: &str,
        id: &str,
        add: &[String],
        remove: &[String],
    ) -> Result<Value, GmailError> {
        let path = format!("/gmail/v1/users/me/messages/{}/modify", url_encode(id));
        self.request(
            Method::POST,
            &path,
            access_token,
            Some(serde_json::json!({ "addLabelIds": add, "removeLabelIds": remove })),
        )
        .await
    }

    /// Change labels on every message of a thread.
    pub async fn modify_thread(
        &self,
        access_token: &str,
        id: &str,
        add: &[String],
        remove: &[String],
    ) -> Result<Value, GmailError> {
        let path = format!("/gmail/v1/users/me/threads/{}/modify", url_encode(id));
        self.request(
            Method::POST,
            &path,
            access_token,
            Some(serde_json::json!({ "addLabelIds": add, "removeLabelIds": remove })),
        )
        .await
    }

    pub async fn trash_thread(&self, access_token: &str, id: &str) -> Result<Value, GmailError> {
        let path = format!("/gmail/v1/users/me/threads/{}/trash", url_encode(id));
        self.request(
            Method::POST,
            &path,
            access_token,
            Some(serde_json::json!({})),
        )
        .await
    }

    pub async fn untrash_thread(&self, access_token: &str, id: &str) -> Result<Value, GmailError> {
        let path = format!("/gmail/v1/users/me/threads/{}/untrash", url_encode(id));
        self.request(
            Method::POST,
            &path,
            access_token,
            Some(serde_json::json!({})),
        )
        .await
    }
}
