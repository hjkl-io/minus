//! Sending a message through Gmail, and finding it again afterwards.

use anyhow::Result;
use chrono::Utc;
use reqwest::Method;
use serde_json::Value;

use super::mime::ReplyTarget;
use super::parsing::{header_value, thread_id};
use super::{GmailClient, GmailError, MEDIA_UPLOAD_TIMEOUT, url_encode};

impl GmailClient {
    pub async fn send_raw(&self, access_token: &str, raw: &str) -> Result<Value, GmailError> {
        self.send_raw_in(access_token, raw, None).await
    }

    /// Sends into a thread Gmail already has, when one is named. Gmail
    /// only keeps an answer with what it answers when it is told the thread:
    /// the headers alone do not do it for a forward, whose subject and
    /// recipients are not the thread's.
    pub async fn send_raw_in(
        &self,
        access_token: &str,
        raw: &str,
        thread_id: Option<&str>,
    ) -> Result<Value, GmailError> {
        let mut body = serde_json::json!({ "raw": raw });
        if let Some(thread_id) = thread_id {
            body["threadId"] = Value::from(thread_id);
        }
        self.request(
            Method::POST,
            "/gmail/v1/users/me/messages/send",
            access_token,
            Some(body),
        )
        .await
    }

    /// As `send_mime`, into a thread Gmail already has. The thread is said
    /// in a part of its own before the message.
    pub async fn send_mime_in(
        &self,
        access_token: &str,
        mime: Vec<u8>,
        thread_id: Option<&str>,
    ) -> Result<Value, GmailError> {
        let Some(thread_id) = thread_id else {
            return self.send_mime(access_token, mime).await;
        };
        let boundary = format!("minus-upload-{}", uuid::Uuid::new_v4().simple());
        let about = serde_json::json!({ "threadId": thread_id }).to_string();
        let mut body = Vec::with_capacity(mime.len() + 512);
        body.extend_from_slice(
            format!(
                "--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{about}\r\n\
                 --{boundary}\r\nContent-Type: message/rfc822\r\n\r\n"
            )
            .as_bytes(),
        );
        body.extend_from_slice(&mime);
        body.extend_from_slice(format!("\r\n--{boundary}--\r\n").as_bytes());
        let request = self
            .http
            .post(format!(
                "{}/upload/gmail/v1/users/me/messages/send?uploadType=multipart",
                self.api_base
            ))
            .bearer_auth(access_token)
            .header("Accept", "application/json")
            .header(
                "Content-Type",
                format!("multipart/related; boundary={boundary}"),
            )
            .timeout(MEDIA_UPLOAD_TIMEOUT)
            .body(body);
        Self::answer(request).await
    }

    /// What an answer to a message needs to be kept with it: Gmail's thread,
    /// and the message's own id and the ids before it, as the message's
    /// headers give them.
    pub async fn reply_target(
        &self,
        access_token: &str,
        provider_message_id: &str,
    ) -> Result<ReplyTarget, GmailError> {
        let message = self
            .message_get(
                access_token,
                provider_message_id,
                "metadata",
                Some(vec!["Message-ID", "References"]),
            )
            .await?;
        Ok(ReplyTarget {
            thread_id: thread_id(&message),
            message_id: header_value(&message, "Message-ID"),
            references: header_value(&message, "References"),
        })
    }

    /// Sends a whole RFC 5322 message, as it is, through the media upload
    /// endpoint. A message with attachments is too large for the JSON body
    /// `send_raw` puts it in.
    pub async fn send_mime(&self, access_token: &str, mime: Vec<u8>) -> Result<Value, GmailError> {
        let request = self
            .http
            .post(format!(
                "{}/upload/gmail/v1/users/me/messages/send?uploadType=media",
                self.api_base
            ))
            .bearer_auth(access_token)
            .header("Accept", "application/json")
            .header("Content-Type", "message/rfc822")
            .timeout(MEDIA_UPLOAD_TIMEOUT)
            .body(mime);
        Self::answer(request).await
    }

    pub async fn find_by_rfc822_message_id(
        &self,
        access_token: &str,
        message_id: &str,
    ) -> Result<Option<String>, GmailError> {
        let query = format!("rfc822msgid:{}", message_id);
        let path = format!(
            "/gmail/v1/users/me/messages?q={}&maxResults=1",
            url_encode(&query)
        );
        let value = self.request(Method::GET, &path, access_token, None).await?;
        Ok(value
            .get("messages")
            .and_then(Value::as_array)
            .and_then(|messages| messages.first())
            .and_then(|message| message.get("id"))
            .and_then(Value::as_str)
            .map(str::to_string))
    }

    /// Locate a queue dispatch in the live mailbox before a resend.
    ///
    /// `Message-ID:` survives on SMTP-level providers, so the direct
    /// `rfc822msgid:` search is tried first. Gmail's REST send endpoint
    /// rewrites the Message-ID on every outgoing message, so as a second
    /// step this scans the newest `in:sent` messages and matches the
    /// preserved `X-Minus-Message-ID` stamp header instead.
    pub async fn find_sent_message(
        &self,
        access_token: &str,
        stable_message_id: &str,
    ) -> Result<Option<String>, GmailError> {
        if let Some(id) = self
            .find_by_rfc822_message_id(access_token, stable_message_id)
            .await?
        {
            return Ok(Some(id));
        }
        let query = format!("in:sent after:{}", Utc::now().timestamp() - 86_400);
        let path = format!(
            "/gmail/v1/users/me/messages?q={}&maxResults=25",
            url_encode(&query)
        );
        let value = self.request(Method::GET, &path, access_token, None).await?;
        let Some(ids) = value
            .get("messages")
            .and_then(Value::as_array)
            .map(|messages| {
                messages
                    .iter()
                    .filter_map(|message| {
                        message
                            .get("id")
                            .and_then(Value::as_str)
                            .map(str::to_string)
                    })
                    .collect::<Vec<String>>()
            })
        else {
            return Ok(None);
        };
        for id in ids {
            let detail = self
                .message_get(
                    access_token,
                    &id,
                    "metadata",
                    Some(vec!["X-Minus-Message-ID"]),
                )
                .await?;
            let stamp = detail
                .get("payload")
                .and_then(|payload| payload.get("headers"))
                .and_then(Value::as_array)
                .and_then(|headers| {
                    headers
                        .iter()
                        .filter(|header| {
                            header.get("name").and_then(Value::as_str) == Some("X-Minus-Message-ID")
                        })
                        .filter_map(|header| header.get("value").and_then(Value::as_str))
                        .next()
                        .map(str::to_string)
                });
            if stamp
                .as_deref()
                .is_some_and(|stamp| stamp.trim_matches(['<', '>']) == stable_message_id)
            {
                return Ok(Some(id));
            }
        }
        Ok(None)
    }
}
