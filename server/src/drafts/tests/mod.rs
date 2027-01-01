use super::*;
use crate::gmail::b64url_encode;

fn draft(payload: Value) -> Value {
    json!({
        "id": "r-1",
        "message": {
            "id": "m-9",
            "threadId": "t-4",
            "labelIds": ["DRAFT"],
            "internalDate": "1798761600000",
            "payload": payload,
        }
    })
}

#[test]
fn a_draft_is_read_with_who_it_is_to_and_its_text() {
    let value = draft(json!({
        "mimeType": "text/plain",
        "headers": [
            { "name": "To", "value": "Ada <ada@example.com>, bob@example.com" },
            { "name": "Cc", "value": "" },
            { "name": "From", "value": "Me <me@example.com>" },
            { "name": "Subject", "value": "Lunch" },
        ],
        "body": { "data": b64url_encode("Shall we?\r\nNoon.".as_bytes()) },
    }));

    let shown = shown(&value).expect("a draft");

    assert_eq!(shown.id.as_str(), "r-1");
    assert_eq!(shown.message_id, "m-9");
    assert_eq!(shown.to, vec!["ada@example.com", "bob@example.com"]);
    assert!(shown.cc.is_empty());
    assert_eq!(shown.from.as_deref(), Some("me@example.com"));
    assert_eq!(shown.subject, "Lunch");
    assert_eq!(shown.body_text, "Shall we?\nNoon.");
    assert!(!shown.has_attachments);
    assert!(shown.thread_id.is_none());
}

#[test]
fn a_draft_written_as_html_is_read_as_its_text() {
    let value = draft(json!({
        "mimeType": "text/html",
        "headers": [{ "name": "Subject", "value": "" }],
        "body": { "data": b64url_encode("<div>One</div><div>Two<br>Three</div>".as_bytes()) },
    }));

    let shown = shown(&value).expect("a draft");

    assert_eq!(shown.body_text, "One\nTwo\nThree");
    assert!(shown.to.is_empty());
    assert_eq!(shown.subject, "");
}

#[test]
fn what_gmail_is_sent_names_the_thread_only_for_an_answer() {
    assert_eq!(
        draft_body("abc", None),
        json!({ "message": { "raw": "abc" } })
    );
    assert_eq!(
        draft_body("abc", Some("t-4")),
        json!({ "message": { "raw": "abc", "threadId": "t-4" } })
    );
}

#[test]
fn the_draft_gmail_kept_is_known_by_both_its_ids() {
    let kept = reference(&json!({ "id": "r-1", "message": { "id": "m-10" } })).expect("ids");
    assert_eq!(kept.id.as_str(), "r-1");
    assert_eq!(kept.message_id, "m-10");
    assert!(reference(&json!({ "id": "r-1" })).is_none());
}
