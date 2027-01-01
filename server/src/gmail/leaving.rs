//! What Google is told when an account leaves the server for good.

use reqwest::Method;
use serde_json::Value;

use super::{GmailClient, GmailError};

impl GmailClient {
    /// Ends the mailbox watch, so Google stops announcing its changes.
    pub async fn stop_watch(&self, access_token: &str) -> Result<Value, GmailError> {
        self.request(Method::POST, "/gmail/v1/users/me/stop", access_token, None)
            .await
    }

    /// Gives the account's permission back: Google forgets the grant, and
    /// with it every token made under it. The person sees Minus gone from
    /// the apps that may reach their Google account.
    pub async fn revoke(&self, refresh_token: &str) -> Result<(), GmailError> {
        let response = self
            .http
            .post(&self.revoke_url)
            .form(&[("token", refresh_token)])
            .send()
            .await
            .map_err(|error| GmailError {
                status: error.status(),
                message: error.to_string(),
            })?;
        let status = response.status();
        if status.is_success() {
            return Ok(());
        }
        Err(GmailError {
            status: Some(status),
            message: "google did not take the permission back".to_string(),
        })
    }
}
