use super::*;
use serde_json::json;

fn writable(id: &str) -> CalendarInfo {
    CalendarInfo {
        id: ID::from(id),
        name: id.to_string(),
        color: None,
        primary: true,
        can_edit: true,
        default_reminders: vec![10],
    }
}

#[test]
fn an_event_keeps_its_own_reminders_or_its_calendars() {
    let base = json!({
        "id": "e1",
        "start": {"dateTime": "2026-12-24T10:00:00Z"},
        "end": {"dateTime": "2026-12-24T11:00:00Z"},
    });
    let with = |reminders: Value| {
        let mut item = base.clone();
        item["reminders"] = reminders;
        event(&item, &writable("primary")).unwrap().reminder_minutes
    };
    assert_eq!(with(json!({"useDefault": true})), Some(vec![10]));
    assert_eq!(
        with(json!({"useDefault": false, "overrides": [
            {"method": "popup", "minutes": 30},
            {"method": "email", "minutes": 60},
            {"method": "popup", "minutes": 5},
        ]})),
        Some(vec![5, 30])
    );
    assert_eq!(with(json!({"useDefault": false})), Some(vec![]));
    assert_eq!(
        event(&base, &writable("primary")).unwrap().reminder_minutes,
        None
    );
}

#[test]
fn a_timed_event_keeps_its_instant_and_its_people() {
    let item = json!({
        "id": "e1",
        "summary": " Design review ",
        "location": "Room 4",
        "htmlLink": "https://calendar.google.com/event?eid=e1",
        "hangoutLink": "https://meet.google.com/abc-defg-hij",
        "start": { "dateTime": "2026-12-21T10:00:00+01:00", "timeZone": "Europe/Lisbon" },
        "end": { "dateTime": "2026-12-21T11:30:00+01:00" },
        "attendees": [
            { "email": "ada@example.com", "displayName": "Ada", "responseStatus": "accepted", "organizer": true },
            { "email": "me@example.com", "self": true, "responseStatus": "tentative" },
            { "email": "room-4@resource.calendar.google.com", "resource": true, "responseStatus": "accepted" }
        ]
    });
    let event = event(&item, &writable("primary")).expect("event");

    assert_eq!(event.id, ID::from("primary:e1"));
    assert_eq!(event.title, "Design review");
    assert!(!event.all_day);
    assert_eq!(event.start.to_rfc3339(), "2026-12-21T09:00:00+00:00");
    assert_eq!(event.end.to_rfc3339(), "2026-12-21T10:30:00+00:00");
    assert_eq!(event.location.as_deref(), Some("Room 4"));
    assert_eq!(
        event.meeting_url.as_deref(),
        Some("https://meet.google.com/abc-defg-hij")
    );
    assert_eq!(event.attendees.len(), 2, "the room is not a guest");
    assert!(event.attendees[0].organizer);
    assert_eq!(event.my_response, Some(CalendarResponse::Tentative));
}

#[test]
fn an_all_day_event_is_carried_as_dates() {
    let item = json!({
        "id": "e2",
        "summary": "Offsite",
        "start": { "date": "2026-12-24" },
        "end": { "date": "2026-12-26" }
    });
    let event = event(&item, &writable("work")).expect("event");

    assert!(event.all_day);
    assert_eq!(event.start.to_rfc3339(), "2026-12-24T00:00:00+00:00");
    assert_eq!(event.end.to_rfc3339(), "2026-12-26T00:00:00+00:00");
    assert_eq!(event.my_response, None);
    assert!(event.attendees.is_empty());
}

#[test]
fn cancelled_and_timeless_events_are_left_out() {
    let calendar = writable("primary");
    let cancelled = json!({
        "id": "e3", "status": "cancelled",
        "start": { "date": "2026-12-24" }, "end": { "date": "2026-12-25" }
    });
    assert!(event(&cancelled, &calendar).is_none());
    assert!(event(&json!({ "id": "e4", "summary": "No times" }), &calendar).is_none());
}

#[test]
fn another_provider_supplies_the_meeting_link() {
    let item = json!({
        "id": "e5",
        "start": { "date": "2026-12-24" }, "end": { "date": "2026-12-25" },
        "conferenceData": { "entryPoints": [
            { "entryPointType": "phone", "uri": "tel:+1-555-0100" },
            { "entryPointType": "video", "uri": "https://zoom.example/j/1" }
        ] }
    });
    let event = event(&item, &writable("primary")).expect("event");
    assert_eq!(
        event.meeting_url.as_deref(),
        Some("https://zoom.example/j/1")
    );
    assert_eq!(event.title, "");
}

#[test]
fn only_ticked_calendars_are_shown_own_first() {
    let list = json!({ "items": [
            { "id": "holidays", "summary": "Holidays in Portugal", "selected": true, "backgroundColor": "#16a765" },
            { "id": "me@example.com", "summary": "me@example.com", "primary": true, "selected": true },
            { "id": "team", "summary": "Team (shared)", "summaryOverride": "Team", "selected": true },
            { "id": "old", "summary": "Old project" },
            { "id": "gone", "summary": "Gone", "selected": true, "deleted": true },
            { "id": "tucked", "summary": "Tucked away", "selected": true, "hidden": true }
        ] });
    let shown = shown_calendars(&list);

    assert_eq!(
        shown
            .iter()
            .map(|calendar| calendar.name.as_str())
            .collect::<Vec<_>>(),
        ["me@example.com", "Holidays in Portugal", "Team"]
    );
    assert!(shown[0].primary);
    assert_eq!(shown[1].color.as_deref(), Some("#16a765"));
}

#[test]
fn with_nothing_ticked_the_own_calendar_is_shown() {
    let list = json!({ "items": [
            { "id": "me@example.com", "summary": "me@example.com", "primary": true },
            { "id": "team", "summary": "Team" }
        ] });
    let shown = shown_calendars(&list);
    assert_eq!(shown.len(), 1);
    assert_eq!(shown[0].id, ID::from("me@example.com"));
    assert!(shown_calendars(&json!({})).is_empty());
}

#[test]
fn only_a_missing_scope_means_no_access() {
    let forbidden = |message: &str| GmailError {
        status: Some(StatusCode::FORBIDDEN),
        message: message.to_string(),
    };
    assert!(lacks_scope(&forbidden(
        "Request had insufficient authentication scopes."
    )));
    assert!(!lacks_scope(&forbidden("Rate Limit Exceeded")));
    assert!(!lacks_scope(&GmailError {
        status: Some(StatusCode::UNAUTHORIZED),
        message: "insufficient".to_string(),
    }));
}
