use super::*;
use chrono::TimeZone;

fn input() -> CalendarEventInput {
    CalendarEventInput {
        calendar_id: ID::from("me@example.com"),
        title: "  Design review ".to_string(),
        all_day: false,
        start: Some(Utc.with_ymd_and_hms(2026, 12, 21, 10, 0, 0).unwrap()),
        end: Some(Utc.with_ymd_and_hms(2026, 12, 21, 11, 0, 0).unwrap()),
        start_date: None,
        end_date: None,
        time_zone: Some("Europe/Lisbon".to_string()),
        location: Some("Room 4".to_string()),
        notes: None,
        guests: vec![
            " ada@example.com ".to_string(),
            "ADA@example.com".to_string(),
        ],
        add_meet: true,
        repeat: None,
    }
}

#[test]
fn a_timed_event_is_an_instant_in_a_named_zone() {
    let body = event_body(&input(), None).expect("body");

    assert_eq!(body["summary"], "Design review");
    assert_eq!(body["location"], "Room 4");
    assert_eq!(body["description"], "");
    assert_eq!(
        body["start"],
        json!({ "dateTime": "2026-12-21T10:00:00Z", "timeZone": "Europe/Lisbon" })
    );
    assert_eq!(body["end"]["dateTime"], "2026-12-21T11:00:00Z");
    assert_eq!(body["attendees"], json!([{ "email": "ada@example.com" }]));
    assert_eq!(
        body["conferenceData"]["createRequest"]["conferenceSolutionKey"]["type"],
        "hangoutsMeet"
    );
    assert!(body.get("recurrence").is_none());
}

#[test]
fn a_timed_event_must_say_its_zone_and_run_forwards() {
    let mut no_zone = input();
    no_zone.time_zone = None;
    assert!(event_body(&no_zone, None).is_err());

    let mut odd_zone = input();
    odd_zone.time_zone = Some("Europe/Lisbon\"}".to_string());
    assert!(event_body(&odd_zone, None).is_err());

    let mut backwards = input();
    backwards.end = backwards.start;
    assert!(event_body(&backwards, None).is_err());
}

#[test]
fn an_all_day_event_is_dates_and_ends_the_day_after_its_last() {
    let mut offsite = input();
    offsite.all_day = true;
    offsite.start_date = Some("2026-12-24".to_string());
    offsite.end_date = Some("2026-12-25".to_string());
    let body = event_body(&offsite, None).expect("body");
    assert_eq!(body["start"], json!({ "date": "2026-12-24" }));
    assert_eq!(body["end"], json!({ "date": "2026-12-26" }));

    // Changing a timed event into this one clears its clock times.
    let replaced = event_body(&offsite, Some(&json!({}))).expect("body");
    assert_eq!(
        replaced["start"],
        json!({ "date": "2026-12-24", "dateTime": null, "timeZone": null })
    );

    let mut one_day = offsite.clone();
    one_day.end_date = None;
    assert_eq!(
        event_body(&one_day, None).expect("body")["end"],
        json!({ "date": "2026-12-25" })
    );

    let mut backwards = offsite;
    backwards.end_date = Some("2026-12-23".to_string());
    assert!(event_body(&backwards, None).is_err());
}

#[test]
fn repeat_rules_follow_the_kind_of_event() {
    let weekly = CalendarRepeatInput {
        frequency: CalendarFrequency::Weekly,
        interval: Some(2),
        until: Some(Utc.with_ymd_and_hms(2027, 3, 31, 22, 59, 59).unwrap()),
        until_date: Some("2027-03-31".to_string()),
    };
    assert_eq!(
        rrule(&weekly, false).expect("rule"),
        "RRULE:FREQ=WEEKLY;INTERVAL=2;UNTIL=20270331T225959Z"
    );
    assert_eq!(
        rrule(&weekly, true).expect("rule"),
        "RRULE:FREQ=WEEKLY;INTERVAL=2;UNTIL=20270331"
    );

    let daily = CalendarRepeatInput {
        frequency: CalendarFrequency::Daily,
        interval: None,
        until: None,
        until_date: None,
    };
    assert_eq!(rrule(&daily, false).expect("rule"), "RRULE:FREQ=DAILY");

    let too_often = CalendarRepeatInput {
        interval: Some(0),
        ..daily
    };
    assert!(rrule(&too_often, false).is_err());

    let mut repeating = input();
    repeating.repeat = Some(weekly);
    let created = event_body(&repeating, None).expect("body");
    assert_eq!(
        created["recurrence"],
        json!(["RRULE:FREQ=WEEKLY;INTERVAL=2;UNTIL=20270331T225959Z"])
    );
    // An edit leaves the pattern alone.
    let edited = event_body(&repeating, Some(&json!({}))).expect("body");
    assert!(edited.get("recurrence").is_none());
}

#[test]
fn an_edit_keeps_answers_and_whoever_must_stay() {
    let existing = json!({
        "hangoutLink": "https://meet.google.com/abc",
        "attendees": [
            { "email": "me@example.com", "self": true, "organizer": true, "responseStatus": "accepted" },
            { "email": "ada@example.com", "responseStatus": "declined" },
            { "email": "bob@example.com", "responseStatus": "accepted" },
            { "email": "room@resource.calendar.google.com", "resource": true }
        ]
    });
    let mut edit = input();
    edit.guests = vec!["Ada@Example.com".to_string(), "cy@example.com".to_string()];
    let body = event_body(&edit, Some(&existing)).expect("body");

    assert_eq!(
        body["attendees"],
        json!([
            { "email": "me@example.com", "self": true, "organizer": true, "responseStatus": "accepted" },
            { "email": "ada@example.com", "responseStatus": "declined" },
            { "email": "room@resource.calendar.google.com", "resource": true },
            { "email": "cy@example.com" }
        ])
    );
    // It has a call already; a second is not asked for.
    assert!(body.get("conferenceData").is_none());
}

#[test]
fn guests_must_be_addresses() {
    assert_eq!(
        guests(&["a@example.com".to_string(), " ".to_string()]).expect("guests"),
        ["a@example.com"]
    );
    for bad in [
        "ada",
        "ada@",
        "@example.com",
        "a b@example.com",
        "a@b",
        "a@example.com, b@example.com",
    ] {
        assert!(guests(&[bad.to_string()]).is_err(), "{bad}");
    }
}

#[test]
fn an_answer_changes_only_the_accounts_own_entry() {
    let invited = json!({ "attendees": [
            { "email": "ada@example.com", "organizer": true, "responseStatus": "accepted" },
            { "email": "me@example.com", "self": true, "responseStatus": "needsAction" }
        ] });
    let attendees = answered(&invited, CalendarResponse::Tentative).expect("a guest");
    assert_eq!(attendees[0]["responseStatus"], "accepted");
    assert_eq!(attendees[1]["responseStatus"], "tentative");

    let not_invited = json!({ "attendees": [{ "email": "ada@example.com" }] });
    assert!(answered(&not_invited, CalendarResponse::Accepted).is_none());
    assert!(answered(&json!({}), CalendarResponse::Accepted).is_none());
}

#[test]
fn ids_name_a_calendar_and_an_event() {
    assert_eq!(
        split_id("me@example.com:abc123_20261221T100000Z").expect("id"),
        ("me@example.com", "abc123_20261221T100000Z")
    );
    assert!(split_id("no-colon").is_err());
    assert!(split_id(":event").is_err());
    assert!(split_id("calendar:").is_err());
}
