use super::relay::relay_request;
use super::*;
use crate::graphql::types::{DevicePlatform, PushEnvironment};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use serde_json::json;

fn test_device() -> PushDevice {
    PushDevice {
        id: uuid::Uuid::new_v4(),
        account_id: uuid::Uuid::new_v4(),
        token: "a".repeat(64),
        platform: DevicePlatform::Macos,
        environment: PushEnvironment::Sandbox,
        bundle_id: String::new(),
        relay_key: None,
        alert_key: None,
        created_at: Utc::now(),
        last_seen_at: Utc::now(),
    }
}

#[test]
fn an_alert_carries_what_the_device_shows() {
    let event_at = Utc::now();
    let mail = NewMailNotice {
        message_id: "m1".to_string(),
        thread_id: "t1".to_string(),
        subject: "Quarterly plan".to_string(),
        from: "Ada <ada@example.com>".to_string(),
        from_email: "ada@example.com".to_string(),
        snippet: "The numbers are ready".to_string(),
    };
    let message = PushMessage::alert("42", "acct", event_at, &mail);
    assert_eq!(message.kind, PushKind::Alert);
    assert_eq!(message.badge, None);
    assert_eq!(message.clone().with_badge(7).badge, Some(7));
    assert_eq!(message.clone().with_badge(-1).badge, Some(0));
    assert_eq!(message.cursor, "42");
    assert_eq!(message.event_at, event_at);
    let alert = message.alert.expect("alert");
    assert_eq!(alert.title, "Quarterly plan");
    assert_eq!(alert.body, "The numbers are ready");
    assert_eq!(alert.sender_name, "Ada <ada@example.com>");
    assert_eq!(alert.sender_email, "ada@example.com");
    assert_eq!(alert.thread_id, "t1");
    assert_eq!(alert.message_id, "m1");
}

#[test]
fn empty_subject_falls_back_and_long_text_is_truncated() {
    let mail = NewMailNotice {
        message_id: "m1".to_string(),
        thread_id: "t1".to_string(),
        subject: String::new(),
        from: "Ada".to_string(),
        from_email: "ada@example.com".to_string(),
        snippet: "x".repeat(400),
    };
    let alert = PushMessage::alert("1", "acct", Utc::now(), &mail)
        .alert
        .expect("alert");
    assert_eq!(alert.title, "New mail");
    assert_eq!(alert.body.chars().count(), MAX_ALERT_BODY + 1);
    assert!(alert.body.ends_with('…'));
}

#[test]
fn a_silent_push_carries_the_cursor_and_no_text() {
    let event_at = Utc::now();
    let message = PushMessage::silent("99", "acct", event_at);
    assert_eq!(message.kind, PushKind::Silent);
    assert!(message.alert.is_none());
    assert_eq!(message.cursor, "99");
    assert_eq!(message.event_at, event_at);
}

fn mail() -> NewMailNotice {
    NewMailNotice {
        message_id: "message-0001".to_string(),
        thread_id: "thread-1".to_string(),
        subject: "Quarterly plan".to_string(),
        from: "Ada Lovelace".to_string(),
        from_email: "ada@example.com".to_string(),
        snippet: "The numbers are ready".to_string(),
    }
}

fn sealing_device() -> PushDevice {
    let mut device = test_device();
    device.relay_key = Some("relay-key".to_string());
    device.alert_key = Some(URL_SAFE_NO_PAD.encode([9u8; 32]));
    device
}

#[test]
fn the_relay_is_given_a_sealed_alert_and_nothing_it_can_read() {
    let alert = PushMessage::alert("42", "acct", Utc::now(), &mail()).with_badge(3);
    let request = relay_request(&sealing_device(), &alert).expect("request");
    assert_eq!(request["badge"], 3);
    let sealed = request["sealed"].as_str().expect("sealed");
    assert!(sealed.len() > 100);
    let whole = request.to_string();
    // Long enough that none turns up by chance in what is sealed.
    for secret in [
        "Quarterly",
        "numbers",
        "Ada Lovelace",
        "ada@example.com",
        "thread-1",
        "message-0001",
    ] {
        assert!(!whole.contains(secret), "{secret} is readable");
    }
    // The same thread is the same name, and not the thread's own.
    let again = relay_request(&sealing_device(), &alert).expect("request");
    assert_eq!(request["collapse"], again["collapse"]);
    assert_eq!(request["collapse"].as_str().expect("collapse").len(), 32);
    assert_ne!(request["sealed"], again["sealed"]);
}

#[test]
fn a_device_without_a_key_and_a_silent_push_get_only_the_number() {
    let alert = PushMessage::alert("42", "acct", Utc::now(), &mail()).with_badge(3);
    let mut plain = test_device();
    plain.relay_key = Some("relay-key".to_string());
    assert_eq!(
        relay_request(&plain, &alert).expect("request"),
        json!({ "badge": 3 })
    );

    let mut wrong = sealing_device();
    wrong.alert_key = Some("not a key".to_string());
    assert_eq!(
        relay_request(&wrong, &alert).expect("request"),
        json!({ "badge": 3 })
    );

    let silent = PushMessage::silent("42", "acct", Utc::now());
    assert_eq!(
        relay_request(&sealing_device(), &silent).expect("request"),
        json!({ "badge": null })
    );
}

#[test]
fn a_device_takes_a_sealed_alert_only_with_both_keys() {
    let mut silent_only = test_device();
    silent_only.relay_key = Some("relay-key".to_string());

    assert!(takes_sealed_alerts(&sealing_device()));
    assert!(!takes_sealed_alerts(&silent_only));
    assert!(!takes_sealed_alerts(&test_device()));
}
