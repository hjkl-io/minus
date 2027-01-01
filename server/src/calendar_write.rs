//! Changes to Google Calendar: new events, edits, answers to invitations and
//! deletions. Each is a request to Google on the account's behalf, and the
//! account must have granted the events scope for it. Google tells guests
//! and organisers what changed, as it does from Google Calendar itself.
//! Nothing is stored here.

use std::collections::HashSet;

use anyhow::{Result, anyhow, bail};
use async_graphql::ID;
use chrono::{DateTime, Duration, NaiveDate, SecondsFormat, Utc};
use serde_json::{Value, json};
use uuid::Uuid;

use crate::backend::Backend;
use crate::calendar::{event, flag, lacks_scope, text};
use crate::gmail::{CALENDAR_EVENTS_SCOPE, GmailClient, GmailError};
use crate::graphql::types::{
    CalendarEvent, CalendarEventInput, CalendarFrequency, CalendarInfo, CalendarRepeatInput,
    CalendarResponse,
};

/// What an account that only let its calendar be read is told.
pub const NOT_ALLOWED: &str = "Calendar changes have not been allowed for this account.";
const MAX_GUESTS: usize = 100;

pub async fn create(
    backend: &Backend,
    account_id: Uuid,
    input: CalendarEventInput,
) -> Result<CalendarEvent> {
    let body = event_body(&input, None)?;
    let (gmail, token) = writer(backend, account_id).await?;
    let calendar_id = input.calendar_id.as_str();
    let created = gmail
        .calendar_event_insert(&token, calendar_id, body)
        .await
        .map_err(failure)?;
    shown(&created, calendar_id)
}

/// Changes an event in place. It stays on its calendar, and a repeating
/// event keeps its pattern: with an occurrence's id only that one changes.
pub async fn update(
    backend: &Backend,
    account_id: Uuid,
    id: &str,
    input: CalendarEventInput,
) -> Result<CalendarEvent> {
    let (calendar_id, event_id) = split_id(id)?;
    let (gmail, token) = writer(backend, account_id).await?;
    let existing = gmail
        .calendar_event_get(&token, calendar_id, event_id)
        .await
        .map_err(failure)?;
    let body = event_body(&input, Some(&existing))?;
    let updated = gmail
        .calendar_event_patch(&token, calendar_id, event_id, body)
        .await
        .map_err(failure)?;
    shown(&updated, calendar_id)
}

/// Deletes one event; with a series' id, every occurrence of it.
pub async fn delete(backend: &Backend, account_id: Uuid, id: &str) -> Result<()> {
    let (calendar_id, event_id) = split_id(id)?;
    let (gmail, token) = writer(backend, account_id).await?;
    gmail
        .calendar_event_delete(&token, calendar_id, event_id)
        .await
        .map_err(failure)
}

/// Answers an invitation; with a series' id, for every occurrence.
pub async fn respond(
    backend: &Backend,
    account_id: Uuid,
    id: &str,
    response: CalendarResponse,
) -> Result<CalendarEvent> {
    let (calendar_id, event_id) = split_id(id)?;
    let (gmail, token) = writer(backend, account_id).await?;
    let existing = gmail
        .calendar_event_get(&token, calendar_id, event_id)
        .await
        .map_err(failure)?;
    let attendees = answered(&existing, response)
        .ok_or_else(|| anyhow!("This account is not a guest of that event."))?;
    let updated = gmail
        .calendar_event_patch(
            &token,
            calendar_id,
            event_id,
            json!({ "attendees": attendees }),
        )
        .await
        .map_err(failure)?;
    shown(&updated, calendar_id)
}

/// The Google client and a token for an account that may change its
/// calendar.
async fn writer(backend: &Backend, account_id: Uuid) -> Result<(&GmailClient, String)> {
    let store = &backend.store;
    let account = store
        .account_by_id(account_id)
        .await?
        .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
    let allowed = store.oauth_record(&account).await?.is_some_and(|record| {
        record
            .scopes
            .iter()
            .any(|scope| scope == CALENDAR_EVENTS_SCOPE)
    });
    if !allowed {
        bail!(NOT_ALLOWED);
    }
    let gmail = backend.gmail()?;
    let token = gmail
        .access_token(store, &account)
        .await
        .map_err(|error| anyhow!(error))?;
    Ok((gmail, token))
}

fn failure(error: GmailError) -> anyhow::Error {
    if lacks_scope(&error) {
        anyhow!(NOT_ALLOWED)
    } else {
        anyhow!(error)
    }
}

/// `calendar:event`, as the read side hands ids out. Neither part has a
/// colon of its own.
fn split_id(id: &str) -> Result<(&str, &str)> {
    id.rsplit_once(':')
        .filter(|(calendar, event)| !calendar.is_empty() && !event.is_empty())
        .ok_or_else(|| anyhow!("That is not an event id."))
}

fn shown(item: &Value, calendar_id: &str) -> Result<CalendarEvent> {
    // It was just written to, so it can be.
    let calendar = CalendarInfo {
        id: ID::from(calendar_id),
        name: calendar_id.to_string(),
        color: None,
        primary: false,
        can_edit: true,
        default_reminders: Vec::new(),
    };
    event(item, &calendar).ok_or_else(|| anyhow!("Google returned an event that cannot be shown."))
}

/// What Google is sent for a new event, or to change `existing` into what
/// the input says.
pub fn event_body(input: &CalendarEventInput, existing: Option<&Value>) -> Result<Value> {
    let (start, end) = times(input, existing.is_some())?;
    let mut body = json!({
        "summary": input.title.trim(),
        "location": input.location.as_deref().map(str::trim).unwrap_or_default(),
        "description": input.notes.as_deref().map(str::trim).unwrap_or_default(),
        "start": start,
        "end": end,
        "attendees": attendees(existing, &guests(&input.guests)?),
    });
    if existing.is_none() {
        if let Some(repeat) = &input.repeat {
            body["recurrence"] = json!([rrule(repeat, input.all_day)?]);
        }
    }
    let has_call = existing.is_some_and(|event| {
        text(event, "hangoutLink").is_some() || event.get("conferenceData").is_some()
    });
    if input.add_meet && !has_call {
        body["conferenceData"] = json!({
            "createRequest": {
                "requestId": Uuid::new_v4().to_string(),
                "conferenceSolutionKey": { "type": "hangoutsMeet" },
            }
        });
    }
    Ok(body)
}

/// The start and end as Google takes them.
///
/// A timed event is an instant with the IANA zone its clock times are meant
/// in: guests see it in their own zone, and a repeating event keeps to that
/// zone's clock when the clocks change. An all-day event is dates with no
/// zone, so it is the same days everywhere; Google's end is the day after
/// the last. When replacing, the other kind's fields are cleared.
fn times(input: &CalendarEventInput, replacing: bool) -> Result<(Value, Value)> {
    if input.all_day {
        let first = day(input.start_date.as_deref())?;
        let last = day(input.end_date.as_deref().or(input.start_date.as_deref()))?;
        if last < first {
            bail!("An event cannot end before it starts.");
        }
        let whole = |date: NaiveDate| {
            let mut value = json!({ "date": date.format("%Y-%m-%d").to_string() });
            if replacing {
                value["dateTime"] = Value::Null;
                value["timeZone"] = Value::Null;
            }
            value
        };
        return Ok((whole(first), whole(last + Duration::days(1))));
    }

    let (Some(start), Some(end)) = (input.start, input.end) else {
        bail!("A timed event needs a start and an end.");
    };
    if end <= start {
        bail!("An event must end after it starts.");
    }
    let zone = input
        .time_zone
        .as_deref()
        .map(str::trim)
        .filter(|zone| plausible_zone(zone))
        .ok_or_else(|| anyhow!("A timed event needs the time zone its times are in."))?;
    let instant = |at: DateTime<Utc>| {
        let mut value = json!({
            "dateTime": at.to_rfc3339_opts(SecondsFormat::Secs, true),
            "timeZone": zone,
        });
        if replacing {
            value["date"] = Value::Null;
        }
        value
    };
    Ok((instant(start), instant(end)))
}

fn day(value: Option<&str>) -> Result<NaiveDate> {
    let value = value.ok_or_else(|| anyhow!("An all-day event needs its days."))?;
    NaiveDate::parse_from_str(value.trim(), "%Y-%m-%d")
        .map_err(|_| anyhow!("\"{value}\" is not a date like 2026-12-24."))
}

/// An IANA name such as `Europe/Lisbon` or `UTC`: Google checks that it
/// exists, this only keeps anything else out of the request.
fn plausible_zone(zone: &str) -> bool {
    !zone.is_empty()
        && zone.len() <= 64
        && zone
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '/' | '_' | '-' | '+'))
}

/// The guest list as addresses: trimmed, each once, in the order given.
pub fn guests(raw: &[String]) -> Result<Vec<String>> {
    let mut seen = HashSet::new();
    let mut emails = Vec::new();
    for entry in raw {
        let email = entry.trim();
        if email.is_empty() {
            continue;
        }
        let parts: Vec<&str> = email.split('@').collect();
        let valid = parts.len() == 2
            && !parts[0].is_empty()
            && parts[1].contains('.')
            && !email
                .chars()
                .any(|c| c.is_whitespace() || matches!(c, ',' | ';' | '<' | '>'));
        if !valid {
            bail!("\"{email}\" is not an email address.");
        }
        if seen.insert(email.to_ascii_lowercase()) {
            emails.push(email.to_string());
        }
    }
    if emails.len() > MAX_GUESTS {
        bail!("An event can have at most {MAX_GUESTS} guests here.");
    }
    Ok(emails)
}

/// The attendee list to send. Someone already invited keeps their entry, and
/// with it their answer. The account itself, the organiser and any room stay
/// whether or not the form lists them. Anyone else not listed is removed.
pub fn attendees(existing: Option<&Value>, guests: &[String]) -> Vec<Value> {
    let mut listed = HashSet::new();
    let mut result = Vec::new();
    let current = existing
        .and_then(|event| event.get("attendees"))
        .and_then(Value::as_array)
        .into_iter()
        .flatten();
    for attendee in current {
        let email = text(attendee, "email")
            .unwrap_or_default()
            .to_ascii_lowercase();
        let stays = flag(attendee, "self")
            || flag(attendee, "organizer")
            || flag(attendee, "resource")
            || guests
                .iter()
                .any(|guest| guest.eq_ignore_ascii_case(&email));
        if stays && listed.insert(email) {
            result.push(attendee.clone());
        }
    }
    for guest in guests {
        if listed.insert(guest.to_ascii_lowercase()) {
            result.push(json!({ "email": guest }));
        }
    }
    result
}

/// The event's attendees with the account's own answer changed. `None` when
/// the account is not among them.
pub fn answered(event: &Value, response: CalendarResponse) -> Option<Vec<Value>> {
    let mut attendees = event.get("attendees")?.as_array()?.clone();
    let mine = attendees
        .iter_mut()
        .find(|attendee| flag(attendee, "self"))?;
    mine["responseStatus"] = json!(match response {
        CalendarResponse::Accepted => "accepted",
        CalendarResponse::Declined => "declined",
        CalendarResponse::Tentative => "tentative",
        CalendarResponse::NeedsAction => "needsAction",
    });
    Some(attendees)
}

/// The repeat pattern as an iCalendar rule. The last day of an all-day
/// series is a date; of a timed one, an instant in UTC, as the format wants.
pub fn rrule(repeat: &CalendarRepeatInput, all_day: bool) -> Result<String> {
    let frequency = match repeat.frequency {
        CalendarFrequency::Daily => "DAILY",
        CalendarFrequency::Weekly => "WEEKLY",
        CalendarFrequency::Monthly => "MONTHLY",
        CalendarFrequency::Yearly => "YEARLY",
    };
    let interval = repeat.interval.unwrap_or(1);
    if !(1..=99).contains(&interval) {
        bail!("An event can repeat every 1 to 99 days, weeks, months or years.");
    }
    let mut rule = format!("RRULE:FREQ={frequency}");
    if interval > 1 {
        rule = format!("{rule};INTERVAL={interval}");
    }
    if all_day {
        if let Some(last) = repeat.until_date.as_deref() {
            rule = format!("{rule};UNTIL={}", day(Some(last))?.format("%Y%m%d"));
        }
    } else if let Some(until) = repeat.until {
        rule = format!("{rule};UNTIL={}", until.format("%Y%m%dT%H%M%SZ"));
    }
    Ok(rule)
}

#[cfg(test)]
mod tests;
