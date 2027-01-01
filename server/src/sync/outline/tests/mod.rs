use serde_json::json;

use super::looks_to_carry_files;

fn message_of_type(content_type: &str) -> serde_json::Value {
    json!({
        "id": "m1",
        "payload": { "headers": [
            { "name": "Subject", "value": "Invoice" },
            { "name": "content-type", "value": content_type },
        ]}
    })
}

#[test]
fn mail_sent_as_mixed_parts_looks_to_carry_files() {
    assert!(looks_to_carry_files(&message_of_type(
        "multipart/mixed; boundary=\"abc\""
    )));
    assert!(looks_to_carry_files(&message_of_type(" Multipart/Mixed")));
}

#[test]
fn a_plain_body_or_one_with_pictures_in_it_does_not() {
    assert!(!looks_to_carry_files(&message_of_type("text/plain")));
    assert!(!looks_to_carry_files(&message_of_type(
        "multipart/alternative; boundary=x"
    )));
    assert!(!looks_to_carry_files(&message_of_type(
        "multipart/related; boundary=x"
    )));
    assert!(!looks_to_carry_files(&json!({ "id": "m1" })));
}
