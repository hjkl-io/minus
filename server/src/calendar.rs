//! Google Calendar, read on request. Nothing is kept: every query asks Google
//! for the calendars the account shows and their events in the range, and
//! passes them on. Access is a scope of its own that an account may lack.

use anyhow::{Result, anyhow};
use async_graphql::ID;
use chrono::{DateTime, Duration, NaiveDate, SecondsFormat, Utc};
use reqwest::StatusCode;
use serde_json::Value;
use uuid::Uuid;

use crate::backend::Backend;
use crate::gmail::{CALENDAR_EVENTS_SCOPE, CALENDAR_SCOPE, GmailError};
use crate::graphql::types::{
    CalendarAttendee, CalendarEvent, CalendarEvents, CalendarInfo, CalendarResponse,
};
use futures::future;

/// The longest range one query may cover; a month view asks for six weeks.
const MAX_RANGE_DAYS: i64 = 100;
/// More calendars than anyone shows at once; a bound on the fan-out.
const MAX_CALENDARS: usize = 25;
/// Pages of 250 events read from one calendar before stopping.
const MAX_PAGES: usize = 4;

/// The events between `from` and `to` on the calendars the account shows.
pub async fn events(
    backend: &Backend,
    account_id: Uuid,
    from: DateTime<Utc>,
    to: DateTime<Utc>,
) -> Result<CalendarEvents> {
    if to <= from {
        return Err(anyhow!("the range must end after it starts"));
    }
    let to = to.min(from + Duration::days(MAX_RANGE_DAYS));

    let store = &backend.store;
    let account = store
        .account_by_id(account_id)
        .await?
        .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
    let scopes = store
        .oauth_record(&account)
        .await?
        .map(|record| record.scopes)
        .unwrap_or_default();
    if !scopes.iter().any(|scope| scope == CALENDAR_SCOPE) {
        return Ok(no_access());
    }
    // Changing events is a second permission the account may not have given.
    let can_write = scopes.iter().any(|scope| scope == CALENDAR_EVENTS_SCOPE);

    let gmail = backend.gmail()?;
    let token = gmail
        .access_token(store, &account)
        .await
        .map_err(|error| anyhow!(error))?;
    let list = match gmail.calendar_list(&token).await {
        Ok(list) => list,
        Err(error) if lacks_scope(&error) => return Ok(no_access()),
        Err(error) => return Err(anyhow!(error)),
    };
    let calendars = shown_calendars(&list);

    let time_min = from.to_rfc3339_opts(SecondsFormat::Secs, true);
    let time_max = to.to_rfc3339_opts(SecondsFormat::Secs, true);
    let token = token.as_str();
    let (time_min, time_max) = (time_min.as_str(), time_max.as_str());
    let pages = future::join_all(calendars.iter().map(|calendar| async move {
        let mut found = Vec::new();
        let mut page_token: Option<String> = None;
        for _ in 0..MAX_PAGES {
            let page = gmail
                .calendar_events(
                    token,
                    calendar.id.as_str(),
                    time_min,
                    time_max,
                    page_token.as_deref(),
                )
                .await?;
            found.extend(
                page.get("items")
                    .and_then(Value::as_array)
                    .into_iter()
                    .flatten()
                    .filter_map(|item| event(item, calendar)),
            );
            page_token = page
                .get("nextPageToken")
                .and_then(Value::as_str)
                .map(str::to_string);
            if page_token.is_none() {
                break;
            }
        }
        Ok::<_, GmailError>(found)
    }))
    .await;

    let mut events = Vec::new();
    for (calendar, page) in calendars.iter().zip(pages) {
        match page {
            Ok(found) => events.extend(found),
            // One calendar that cannot be read should not hide the others.
            Err(error) => {
                tracing::warn!(%account_id, calendar = %calendar.name, %error, "calendar could not be read");
            }
        }
    }
    events.sort_by(|a, b| a.start.cmp(&b.start).then_with(|| a.end.cmp(&b.end)));
    Ok(CalendarEvents {
        has_access: true,
        can_write,
        calendars,
        events,
    })
}

fn no_access() -> CalendarEvents {
    CalendarEvents {
        has_access: false,
        can_write: false,
        calendars: Vec::new(),
        events: Vec::new(),
    }
}

/// Google answers 403 for a token without the calendar scope, and also for a
/// quota or a disabled API; only the first means "ask the account again".
pub(crate) fn lacks_scope(error: &GmailError) -> bool {
    error.status == Some(StatusCode::FORBIDDEN)
        && error.message.to_ascii_lowercase().contains("insufficient")
}

/// The calendars ticked in Google Calendar, the account's own first. With
/// none ticked, the account's own calendar alone.
pub fn shown_calendars(list: &Value) -> Vec<CalendarInfo> {
    let items: Vec<&Value> = list
        .get("items")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|item| !flag(item, "deleted") && !flag(item, "hidden"))
        .collect();
    let mut shown: Vec<CalendarInfo> = items
        .iter()
        .filter(|item| flag(item, "selected"))
        .filter_map(|item| calendar(item))
        .collect();
    if shown.is_empty() {
        shown = items
            .iter()
            .filter(|item| flag(item, "primary"))
            .filter_map(|item| calendar(item))
            .collect();
    }
    shown.sort_by(|a, b| {
        b.primary
            .cmp(&a.primary)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });
    shown.truncate(MAX_CALENDARS);
    shown
}

fn calendar(item: &Value) -> Option<CalendarInfo> {
    let id = text(item, "id")?;
    // The name the account gave it, when it renamed someone else's calendar.
    let name = text(item, "summaryOverride")
        .or_else(|| text(item, "summary"))
        .unwrap_or_else(|| id.clone());
    Some(CalendarInfo {
        id: ID::from(id),
        name,
        color: text(item, "backgroundColor"),
        primary: flag(item, "primary"),
        can_edit: matches!(
            text(item, "accessRole").as_deref(),
            Some("owner") | Some("writer")
        ),
        default_reminders: popups(item.get("defaultReminders")),
    })
}

/// One event as the apps show it. `None` for a cancelled event or one
/// without usable times.
pub fn event(item: &Value, calendar: &CalendarInfo) -> Option<CalendarEvent> {
    let calendar_id = &calendar.id;
    if text(item, "status").as_deref() == Some("cancelled") {
        return None;
    }
    let id = text(item, "id")?;
    let (start, all_day) = moment(item.get("start")?)?;
    let (end, _) = moment(item.get("end")?)?;

    let attendees: Vec<CalendarAttendee> = item
        .get("attendees")
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        // Rooms and equipment are booked like guests but are not people.
        .filter(|attendee| !flag(attendee, "resource"))
        .filter_map(|attendee| {
            Some(CalendarAttendee {
                name: text(attendee, "displayName"),
                email: text(attendee, "email")?,
                response: response(attendee),
                is_self: flag(attendee, "self"),
                organizer: flag(attendee, "organizer"),
            })
        })
        .collect();
    let my_response = attendees
        .iter()
        .find(|attendee| attendee.is_self)
        .map(|attendee| attendee.response);

    // An event can be changed by whoever organises it, on a calendar they
    // may write to. A guest may only answer, unless the organiser said
    // guests may change it. A shared calendar organises its own events.
    let organizer = item.get("organizer");
    let is_organizer = organizer.is_none_or(|organizer| flag(organizer, "self"));
    let organized_by_calendar = organizer
        .and_then(|organizer| text(organizer, "email"))
        .is_some_and(|email| email.eq_ignore_ascii_case(calendar_id.as_str()));
    let can_edit = calendar.can_edit
        && (is_organizer || organized_by_calendar || flag(item, "guestsCanModify"));

    Some(CalendarEvent {
        id: ID::from(format!("{}:{id}", calendar_id.as_str())),
        calendar_id: calendar_id.clone(),
        recurring_event_id: text(item, "recurringEventId")
            .map(|series| ID::from(format!("{}:{series}", calendar_id.as_str()))),
        title: text(item, "summary").unwrap_or_default(),
        start,
        end,
        all_day,
        time_zone: item
            .pointer("/start/timeZone")
            .and_then(Value::as_str)
            .map(str::to_string),
        is_organizer,
        can_edit,
        location: text(item, "location"),
        notes: text(item, "description"),
        attendees,
        my_response,
        web_url: text(item, "htmlLink"),
        meeting_url: meeting_url(item),
        reminder_minutes: reminder_minutes(item, calendar),
    })
}

/// The reminders that are shown, as opposed to sent by mail, in minutes
/// before the start, soonest first.
fn popups(reminders: Option<&Value>) -> Vec<i32> {
    let mut minutes: Vec<i32> = reminders
        .and_then(Value::as_array)
        .into_iter()
        .flatten()
        .filter(|reminder| text(reminder, "method").as_deref() == Some("popup"))
        .filter_map(|reminder| reminder.get("minutes").and_then(Value::as_i64))
        .filter_map(|minutes| i32::try_from(minutes).ok())
        .filter(|minutes| *minutes >= 0)
        .collect();
    minutes.sort_unstable();
    minutes.dedup();
    minutes
}

/// An event's own reminders, or its calendar's when it keeps to those.
fn reminder_minutes(item: &Value, calendar: &CalendarInfo) -> Option<Vec<i32>> {
    let reminders = item.get("reminders")?;
    if flag(reminders, "useDefault") {
        return Some(calendar.default_reminders.clone());
    }
    Some(popups(reminders.get("overrides")))
}

/// A start or end: an instant, or for an all-day event a date, carried as
/// midnight UTC of that date.
fn moment(value: &Value) -> Option<(DateTime<Utc>, bool)> {
    if let Some(instant) = value.get("dateTime").and_then(Value::as_str) {
        let parsed = DateTime::parse_from_rfc3339(instant).ok()?;
        return Some((parsed.with_timezone(&Utc), false));
    }
    let date = value.get("date").and_then(Value::as_str)?;
    let day = NaiveDate::parse_from_str(date, "%Y-%m-%d").ok()?;
    Some((day.and_hms_opt(0, 0, 0)?.and_utc(), true))
}

fn response(attendee: &Value) -> CalendarResponse {
    match text(attendee, "responseStatus").as_deref() {
        Some("accepted") => CalendarResponse::Accepted,
        Some("declined") => CalendarResponse::Declined,
        Some("tentative") => CalendarResponse::Tentative,
        _ => CalendarResponse::NeedsAction,
    }
}

/// The video link: Meet's own field, or the video entry of another provider.
fn meeting_url(item: &Value) -> Option<String> {
    text(item, "hangoutLink").or_else(|| {
        item.pointer("/conferenceData/entryPoints")
            .and_then(Value::as_array)?
            .iter()
            .find(|entry| text(entry, "entryPointType").as_deref() == Some("video"))
            .and_then(|entry| text(entry, "uri"))
    })
}

pub(crate) fn text(value: &Value, key: &str) -> Option<String> {
    value
        .get(key)
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|text| !text.is_empty())
        .map(str::to_string)
}

pub(crate) fn flag(value: &Value, key: &str) -> bool {
    value.get(key).and_then(Value::as_bool).unwrap_or(false)
}

#[cfg(test)]
mod tests;
