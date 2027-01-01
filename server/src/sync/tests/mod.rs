use super::history::deserves_notice;
use super::*;
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;

#[test]
fn only_unread_inbox_mail_from_others_is_announced() {
    let labels =
        |names: &[&str]| -> Vec<String> { names.iter().map(|name| name.to_string()).collect() };
    assert!(deserves_notice(&labels(&["INBOX", "UNREAD"]), false));
    assert!(deserves_notice(
        &labels(&["INBOX", "UNREAD", "CATEGORY_PERSONAL"]),
        false
    ));
    // Spam is unread too, and never in the inbox.
    assert!(!deserves_notice(&labels(&["SPAM", "UNREAD"]), false));
    assert!(!deserves_notice(
        &labels(&["INBOX", "SPAM", "UNREAD"]),
        false
    ));
    assert!(!deserves_notice(&labels(&["TRASH", "UNREAD"]), false));
    // A filter that skips the inbox.
    assert!(!deserves_notice(&labels(&["UNREAD", "Label_7"]), false));
    assert!(!deserves_notice(&labels(&["INBOX"]), false));
    assert!(!deserves_notice(&labels(&["INBOX", "UNREAD"]), true));
}

#[test]
fn decodes_pubsub_push_envelope() {
    let payload = serde_json::json!({
        "emailAddress": "noor@example.com",
        "historyId": 12345,
    });
    let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&payload).expect("payload"));
    let body = serde_json::json!({
        "message": { "data": encoded },
        "subscription": "projects/example/subscriptions/gmail",
    });
    let decoded = decode_pubsub_push(&body).expect("decode").expect("payload");
    assert_eq!(decoded.0, "noor@example.com");
    assert_eq!(decoded.1, "12345");
}

#[test]
fn rejects_incomplete_pubsub_payload() {
    let payload = serde_json::json!({ "emailAddress": "noor@example.com" });
    let encoded = URL_SAFE_NO_PAD.encode(serde_json::to_vec(&payload).expect("payload"));
    let body = serde_json::json!({ "message": { "data": encoded } });
    assert!(decode_pubsub_push(&body).expect("decode").is_none());
}
