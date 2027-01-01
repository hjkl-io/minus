//! Gmail OAuth and REST client.
//!
//! Tokens are decrypted only for the lifetime of an API call. The client never
//! logs request bodies, authorization headers, or message content.

use anyhow::{Context, Result, anyhow};
use chrono::{Duration, Utc};
use reqwest::{Client, Method, StatusCode};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::config::GmailConfig;
use crate::services::{Account, Store};
use std::error;
use std::fmt;
use std::result;
use std::time;
use url::form_urlencoded;

mod calendar_api;
mod drafts_api;
mod leaving;
mod mail;
mod mime;
mod parsing;
mod sending;

pub use mime::{
    MAX_FILENAME_BYTES, MixedMessage, OutgoingMessage, ReplyTarget, attachment_filename,
    build_raw_message, from_header, queue_message_id, safe_content_type,
};
pub use parsing::{
    AttachmentPart, MessageHeaders, attachment_part, attachments, b64url_decode,
    b64url_decode_bytes, b64url_encode, extract_bodies, has_attachments, header_value,
    inline_image_part, label_ids, message_id, parse_address, parse_address_list, parse_gmail_date,
    parse_headers, parse_timestamp, signature_text, snippet, thread_id, unescape_html,
    without_filler,
};

/// Reading, organising, drafting and sending: one permission covers them.
pub const GMAIL_SCOPES: &str = "https://www.googleapis.com/auth/gmail.modify";

/// Read-only access to the account's calendars. Asked for with the mail
/// scopes, but an account may not have granted it: it signed in before this
/// was asked, or unticked it on Google's consent screen. Mail works without.
pub const CALENDAR_SCOPE: &str = "https://www.googleapis.com/auth/calendar.readonly";

/// Creating, changing, answering and deleting events. A further permission
/// on top of reading: an account that granted only that keeps a read-only
/// calendar.
pub const CALENDAR_EVENTS_SCOPE: &str = "https://www.googleapis.com/auth/calendar.events";

/// The account's name and picture, as Google shows them. Asked for so the
/// app can show the picture beside the account; an account that did not
/// grant it has none, and everything else works without.
pub const PROFILE_SCOPE: &str = "https://www.googleapis.com/auth/userinfo.profile";

const AUTHORIZE_URL: &str = "https://accounts.google.com/o/oauth2/v2/auth";

const TOKEN_URL: &str = "https://oauth2.googleapis.com/token";

const REVOKE_URL: &str = "https://oauth2.googleapis.com/revoke";

const DEFAULT_API_BASE: &str = "https://gmail.googleapis.com";

const DEFAULT_CALENDAR_API_BASE: &str = "https://www.googleapis.com";

/// How long a message with attachments may take to reach Gmail. The other
/// calls are small and keep the client's shorter limit.
const MEDIA_UPLOAD_TIMEOUT: time::Duration = time::Duration::from_secs(45);

#[derive(Debug, Clone)]
pub struct GmailClient {
    http: Client,
    client_id: String,
    client_secret: Option<String>,
    redirect_uri: String,
    api_base: String,
    calendar_api_base: String,
    revoke_url: String,
}

#[derive(Debug, Clone, Deserialize)]
pub struct TokenResponse {
    pub access_token: String,
    #[serde(default)]
    pub expires_in: i64,
    #[serde(default)]
    pub refresh_token: Option<String>,
    #[serde(default)]
    pub scope: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Profile {
    #[serde(rename = "emailAddress")]
    pub email_address: String,
    #[serde(rename = "historyId", default)]
    pub history_id: Option<String>,
}

#[derive(Debug, Clone)]
pub struct GmailError {
    pub status: Option<StatusCode>,
    pub message: String,
}

impl GmailError {
    pub fn retryable(&self) -> bool {
        match self.status {
            Some(status) => {
                status.is_server_error()
                    || status == StatusCode::REQUEST_TIMEOUT
                    || self.rate_limited()
            }
            None => true,
        }
    }

    /// Google refused the call because the account or the project has used
    /// its allowance for now. Gmail says so with a 403 as well as a 429, and
    /// the same call succeeds later.
    pub fn rate_limited(&self) -> bool {
        if self.status == Some(StatusCode::TOO_MANY_REQUESTS) {
            return true;
        }
        let message = self.message.to_ascii_lowercase();
        self.status == Some(StatusCode::FORBIDDEN)
            && (message.contains("quota exceeded") || message.contains("rate limit"))
    }

    /// Google no longer honours the refresh token: it expired, or access was
    /// taken away. Only a new sign-in fixes it.
    pub fn sign_in_refused(&self) -> bool {
        self.status == Some(StatusCode::BAD_REQUEST) && self.message.contains("invalid_grant")
    }

    pub fn permanent(&self) -> bool {
        !self.rate_limited()
            && matches!(
                self.status,
                Some(StatusCode::BAD_REQUEST)
                    | Some(StatusCode::UNAUTHORIZED)
                    | Some(StatusCode::FORBIDDEN)
                    | Some(StatusCode::NOT_FOUND)
            )
    }
}

impl fmt::Display for GmailError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self.status {
            Some(status) => write!(formatter, "gmail {status}: {}", self.message),
            None => write!(formatter, "gmail request failed: {}", self.message),
        }
    }
}

impl error::Error for GmailError {}

/// Store failures (decrypt, persist) have no provider status. Treat them as
/// transient so the queue retries with backoff instead of dropping the send.
fn store_error(error: anyhow::Error) -> GmailError {
    GmailError {
        status: None,
        message: error.to_string(),
    }
}

/// Records that the account must sign in again, so the app can say so.
async fn note_reconnect_needed(store: &Store, account: &Account) {
    tracing::warn!(account = %account.id, "google refused the stored sign-in; reconnect needed");
    if let Err(error) = store.mark_reconnect_needed(account.id).await {
        tracing::warn!(account = %account.id, %error, "could not record that a reconnect is needed");
    }
}

impl GmailClient {
    pub fn new(config: &GmailConfig) -> Self {
        let http = Client::builder()
            .user_agent("minus-sync/0.1")
            .timeout(time::Duration::from_secs(20))
            .build()
            .unwrap_or_else(|_| Client::new());
        Self {
            http,
            client_id: config.client_id.clone(),
            client_secret: config.client_secret.clone(),
            redirect_uri: config.redirect_uri.clone(),
            api_base: DEFAULT_API_BASE.to_string(),
            calendar_api_base: DEFAULT_CALENDAR_API_BASE.to_string(),
            revoke_url: REVOKE_URL.to_string(),
        }
    }

    /// Point the REST client at a local mock in integration tests. The one
    /// mock answers for Gmail, for Calendar and for a permission given back.
    pub fn with_api_base(mut self, api_base: impl Into<String>) -> Self {
        self.api_base = api_base.into();
        self.calendar_api_base = self.api_base.clone();
        self.revoke_url = format!("{}/revoke", self.api_base);
        self
    }

    pub fn authorize_url(&self, state: &str, login_hint: Option<&str>) -> String {
        let mut url = url::Url::parse(AUTHORIZE_URL).expect("static authorize url");
        {
            let mut query = url.query_pairs_mut();
            query.append_pair("client_id", &self.client_id);
            query.append_pair("redirect_uri", &self.redirect_uri);
            query.append_pair("response_type", "code");
            query.append_pair(
                "scope",
                &format!("{GMAIL_SCOPES} {CALENDAR_SCOPE} {CALENDAR_EVENTS_SCOPE} {PROFILE_SCOPE}"),
            );
            query.append_pair("access_type", "offline");
            query.append_pair("include_granted_scopes", "true");
            query.append_pair("prompt", "consent");
            query.append_pair("state", state);
            if let Some(hint) = login_hint {
                query.append_pair("login_hint", hint);
            }
        }
        url.to_string()
    }

    pub async fn exchange_code(&self, code: &str) -> Result<TokenResponse, GmailError> {
        let mut form = vec![
            ("client_id", self.client_id.as_str()),
            ("code", code),
            ("grant_type", "authorization_code"),
            ("redirect_uri", self.redirect_uri.as_str()),
        ];
        if let Some(secret) = self.client_secret.as_deref() {
            form.push(("client_secret", secret));
        }
        self.token_request(&form).await
    }

    pub async fn refresh(&self, refresh_token: &str) -> Result<TokenResponse, GmailError> {
        let mut form = vec![
            ("client_id", self.client_id.as_str()),
            ("refresh_token", refresh_token),
            ("grant_type", "refresh_token"),
        ];
        if let Some(secret) = self.client_secret.as_deref() {
            form.push(("client_secret", secret));
        }
        self.token_request(&form).await
    }

    async fn token_request(&self, form: &[(&str, &str)]) -> Result<TokenResponse, GmailError> {
        let response = self
            .http
            .post(TOKEN_URL)
            .form(form)
            .send()
            .await
            .map_err(|error| GmailError {
                status: error.status(),
                message: error.to_string(),
            })?;
        let status = response.status();
        let bytes = response.bytes().await.map_err(|error| GmailError {
            status: Some(status),
            message: error.to_string(),
        })?;
        if !status.is_success() {
            return Err(parse_error(status, &bytes));
        }
        serde_json::from_slice(&bytes).map_err(|error| GmailError {
            status: Some(status),
            message: format!("invalid token response: {error}"),
        })
    }

    /// Return a live access token, refreshing and persisting it when needed.
    ///
    /// Errors keep the provider's retryability signal: a missing refresh token
    /// is permanent (the user must re-consent), while a transient refresh
    /// failure must not strand a queued message.
    pub async fn access_token(
        &self,
        store: &Store,
        account: &Account,
    ) -> result::Result<String, GmailError> {
        let cached = store
            .decrypt_access_token(account)
            .await
            .map_err(store_error)?;
        if let Some((token, expires_at)) = cached {
            let still_valid = expires_at
                .map(|expiry| expiry > Utc::now() + Duration::seconds(90))
                .unwrap_or(false);
            if still_valid {
                return Ok(token);
            }
        }

        let Some(refresh_token) = store
            .decrypt_refresh_token(account)
            .await
            .map_err(store_error)?
        else {
            note_reconnect_needed(store, account).await;
            return Err(GmailError {
                status: Some(StatusCode::UNAUTHORIZED),
                message: format!("account {} has no refresh token", account.id),
            });
        };
        let response = match self.refresh(&refresh_token).await {
            Ok(response) => response,
            Err(error) => {
                if error.sign_in_refused() {
                    note_reconnect_needed(store, account).await;
                }
                return Err(error);
            }
        };
        let expires_at = Utc::now() + Duration::seconds(response.expires_in.max(60));
        store
            .save_access_token(account, &response.access_token, expires_at)
            .await
            .map_err(store_error)?;
        Ok(response.access_token)
    }

    pub async fn profile(&self, access_token: &str) -> Result<Profile, GmailError> {
        let value = self
            .request(
                Method::GET,
                "/gmail/v1/users/me/profile",
                access_token,
                None,
            )
            .await?;
        serde_json::from_value(value).map_err(|error| GmailError {
            status: None,
            message: format!("invalid profile response: {error}"),
        })
    }

    /// Where the account's picture is, when the account let its profile be
    /// seen and has one.
    pub async fn picture(&self, access_token: &str) -> Result<Option<String>, GmailError> {
        let url = format!("{}/oauth2/v3/userinfo", self.calendar_api_base);
        let value = self.send(Method::GET, url, access_token, None).await?;
        Ok(picture_in(&value))
    }

    async fn request(
        &self,
        method: Method,
        path: &str,
        access_token: &str,
        body: Option<Value>,
    ) -> Result<Value, GmailError> {
        self.send(
            method,
            format!("{}{}", self.api_base, path),
            access_token,
            body,
        )
        .await
    }

    async fn send(
        &self,
        method: Method,
        url: String,
        access_token: &str,
        body: Option<Value>,
    ) -> Result<Value, GmailError> {
        let mut request = self
            .http
            .request(method, url)
            .bearer_auth(access_token)
            .header("Accept", "application/json");
        if let Some(body) = body {
            request = request.json(&body);
        }
        Self::answer(request).await
    }

    async fn answer(request: reqwest::RequestBuilder) -> Result<Value, GmailError> {
        let response = request.send().await.map_err(|error| GmailError {
            status: error.status(),
            message: error.to_string(),
        })?;
        let status = response.status();
        let bytes = response.bytes().await.map_err(|error| GmailError {
            status: Some(status),
            message: error.to_string(),
        })?;
        if !status.is_success() {
            return Err(parse_error(status, &bytes));
        }
        if bytes.is_empty() {
            return Ok(Value::Null);
        }
        serde_json::from_slice(&bytes).map_err(|error| GmailError {
            status: Some(status),
            message: format!("invalid gmail response: {error}"),
        })
    }
}

fn parse_error(status: StatusCode, bytes: &[u8]) -> GmailError {
    let message = serde_json::from_slice::<Value>(bytes)
        .ok()
        .and_then(|value| {
            value
                .pointer("/error/message")
                .and_then(Value::as_str)
                .map(str::to_string)
        })
        .unwrap_or_else(|| String::from_utf8_lossy(bytes).chars().take(300).collect());
    GmailError {
        status: Some(status),
        message,
    }
}

fn url_encode(value: &str) -> String {
    form_urlencoded::byte_serialize(value.as_bytes()).collect()
}

pub fn context<T>(result: Result<T, GmailError>) -> Result<T> {
    result.map_err(|error| anyhow!(error)).context("gmail call")
}

/// The picture in Google's answer about who is signed in: an address over
/// HTTPS of a sensible length, or nothing.
fn picture_in(userinfo: &Value) -> Option<String> {
    let picture = userinfo.get("picture")?.as_str()?.trim();
    (picture.starts_with("https://") && picture.len() <= 2048).then(|| picture.to_string())
}

#[cfg(test)]
mod tests;
