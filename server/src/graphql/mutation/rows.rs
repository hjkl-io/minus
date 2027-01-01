//! Queue rows for a server with no database: what a send would have stored.

use async_graphql::ID;
use chrono::Utc;
use sha2::{Digest, Sha256};
use uuid::Uuid;

use super::super::types::{MessageBodyInput, OutboundQueueRow, OutboundQueueState};

/// The plaintext hash reported for a composed body.
pub(super) fn body_hash(body: &MessageBodyInput) -> String {
    let payload = serde_json::json!({ "text": body.text, "html": body.html });
    let bytes = serde_json::to_vec(&payload).unwrap_or_default();
    let digest = Sha256::digest(&bytes);
    digest
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>()
}

pub(super) struct RowDraft {
    pub(super) account_id: ID,
    pub(super) state: OutboundQueueState,
    pub(super) idempotency_key: String,
    pub(super) client_idempotency_key: Option<String>,
    pub(super) to: Vec<String>,
    pub(super) cc: Vec<String>,
    pub(super) bcc: Vec<String>,
    pub(super) subject: String,
    pub(super) body_sha256: Option<String>,
    pub(super) in_reply_to_message_id: Option<ID>,
    pub(super) send_and_archive: bool,
    pub(super) scheduled_at: Option<chrono::DateTime<Utc>>,
    pub(super) hold_until: Option<chrono::DateTime<Utc>>,
    pub(super) retract_until: Option<chrono::DateTime<Utc>>,
}

pub(super) fn draft_row(draft: RowDraft) -> OutboundQueueRow {
    let now = Utc::now();
    let id = ID::from(Uuid::new_v4().to_string());
    OutboundQueueRow {
        id: id.clone(),
        account_id: draft.account_id,
        state: draft.state,
        idempotency_key: draft.idempotency_key,
        client_idempotency_key: draft.client_idempotency_key,
        to: draft.to,
        cc: draft.cc,
        bcc: draft.bcc,
        subject: draft.subject,
        body_sha256: draft.body_sha256,
        in_reply_to_message_id: draft.in_reply_to_message_id,
        send_and_archive: draft.send_and_archive,
        scheduled_at: draft.scheduled_at,
        hold_until: draft.hold_until,
        retract_until: draft.retract_until,
        attempts: 0,
        lease_owner: None,
        lease_expires_at: None,
        provider_message_id: None,
        last_error: None,
        needs_attention: false,
        created_at: now,
        updated_at: now,
        audit: vec![super::super::types::QueueAuditEntry {
            id: ID::from(Uuid::new_v4().to_string()),
            queue_id: id,
            from_state: None,
            to_state: draft.state,
            actor: "stub".to_string(),
            detail: Some("stub: no provider dispatch performed".to_string()),
            idempotency_key: None,
            occurred_at: now,
        }],
    }
}

pub(super) fn draft_existing_row(
    id: ID,
    state: OutboundQueueState,
    idempotency_key: String,
    now: chrono::DateTime<Utc>,
) -> OutboundQueueRow {
    OutboundQueueRow {
        id: id.clone(),
        account_id: ID::from("stub-account"),
        state,
        idempotency_key,
        client_idempotency_key: None,
        to: Vec::new(),
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: String::new(),
        body_sha256: None,
        in_reply_to_message_id: None,
        send_and_archive: false,
        scheduled_at: None,
        hold_until: None,
        retract_until: None,
        attempts: 0,
        lease_owner: None,
        lease_expires_at: None,
        provider_message_id: None,
        last_error: None,
        needs_attention: false,
        created_at: now,
        updated_at: now,
        audit: vec![super::super::types::QueueAuditEntry {
            id: ID::from(Uuid::new_v4().to_string()),
            queue_id: id,
            from_state: None,
            to_state: state,
            actor: "stub".to_string(),
            detail: Some("stub: no provider dispatch performed".to_string()),
            idempotency_key: None,
            occurred_at: now,
        }],
    }
}
