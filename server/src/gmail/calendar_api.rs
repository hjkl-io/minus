//! Google Calendar's calls.

use anyhow::Result;
use reqwest::Method;
use serde_json::Value;

use super::{GmailClient, GmailError, url_encode};

impl GmailClient {
    /// The calendars on the account's list, whether shown or not.
    pub async fn calendar_list(&self, access_token: &str) -> Result<Value, GmailError> {
        let url = format!(
            "{}/calendar/v3/users/me/calendarList?maxResults=250",
            self.calendar_api_base
        );
        self.send(Method::GET, url, access_token, None).await
    }

    /// One page of a calendar's events that touch the range, with repeating
    /// events expanded into their occurrences, earliest first.
    pub async fn calendar_events(
        &self,
        access_token: &str,
        calendar_id: &str,
        time_min: &str,
        time_max: &str,
        page_token: Option<&str>,
    ) -> Result<Value, GmailError> {
        let mut url = format!(
            "{}/calendar/v3/calendars/{}/events?singleEvents=true&orderBy=startTime&maxResults=250&timeMin={}&timeMax={}",
            self.calendar_api_base,
            url_encode(calendar_id),
            url_encode(time_min),
            url_encode(time_max)
        );
        if let Some(token) = page_token {
            url.push_str("&pageToken=");
            url.push_str(&url_encode(token));
        }
        self.send(Method::GET, url, access_token, None).await
    }

    pub(super) fn calendar_event_url(&self, calendar_id: &str, event_id: Option<&str>) -> String {
        let mut url = format!(
            "{}/calendar/v3/calendars/{}/events",
            self.calendar_api_base,
            url_encode(calendar_id)
        );
        if let Some(event_id) = event_id {
            url.push('/');
            url.push_str(&url_encode(event_id));
        }
        // Guests and organisers are told of what changes, as they are from
        // Google Calendar itself; version 1 lets a call link be asked for.
        url.push_str("?sendUpdates=all&conferenceDataVersion=1");
        url
    }

    pub async fn calendar_event_get(
        &self,
        access_token: &str,
        calendar_id: &str,
        event_id: &str,
    ) -> Result<Value, GmailError> {
        let url = self.calendar_event_url(calendar_id, Some(event_id));
        self.send(Method::GET, url, access_token, None).await
    }

    pub async fn calendar_event_insert(
        &self,
        access_token: &str,
        calendar_id: &str,
        body: Value,
    ) -> Result<Value, GmailError> {
        let url = self.calendar_event_url(calendar_id, None);
        self.send(Method::POST, url, access_token, Some(body)).await
    }

    pub async fn calendar_event_patch(
        &self,
        access_token: &str,
        calendar_id: &str,
        event_id: &str,
        body: Value,
    ) -> Result<Value, GmailError> {
        let url = self.calendar_event_url(calendar_id, Some(event_id));
        self.send(Method::PATCH, url, access_token, Some(body))
            .await
    }

    pub async fn calendar_event_delete(
        &self,
        access_token: &str,
        calendar_id: &str,
        event_id: &str,
    ) -> Result<(), GmailError> {
        let url = self.calendar_event_url(calendar_id, Some(event_id));
        self.send(Method::DELETE, url, access_token, None).await?;
        Ok(())
    }
}
