use super::*;
use crate::graphql::types::ThreadSummary;
use async_graphql::ID;
use chrono::Utc;

fn patch(upserts: usize) -> Event {
    Event::ListPatch(ListPatch {
        account_id: ID::from("account"),
        cursor: "1".to_string(),
        reset_required: false,
        upserts: (0..upserts)
            .map(|index| ThreadSummary {
                id: ID::from(format!("thread-{index}")),
                subject: "a subject that takes a little space".to_string(),
                snippet: "snippet".to_string(),
                participants: Vec::new(),
                last_message_at: Utc::now(),
                unread: false,
                starred: false,
                labels: Vec::new(),
                message_count: 1,
                has_attachments: false,
                snoozed_until: None,
            })
            .collect(),
        deleted_thread_ids: Vec::new(),
    })
}

#[test]
fn notification_round_trips_through_json() {
    let payload = encode_notification("replica-a", &patch(1)).expect("payload");
    let envelope = decode_notification(&payload).expect("decode");
    assert_eq!(envelope.origin, "replica-a");
    match envelope.event {
        Event::ListPatch(patch) => assert_eq!(patch.upserts.len(), 1),
        other => panic!("unexpected event: {other:?}"),
    }
}

#[test]
fn oversized_patch_degrades_to_a_reset_signal() {
    let payload = encode_notification("replica-a", &patch(400)).expect("payload");
    assert!(payload.len() <= NOTIFY_PAYLOAD_LIMIT);
    match decode_notification(&payload).expect("decode").event {
        Event::ListPatch(patch) => {
            assert!(patch.reset_required);
            assert!(patch.upserts.is_empty());
        }
        other => panic!("unexpected event: {other:?}"),
    }
}
