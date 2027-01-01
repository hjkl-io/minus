//! Durable outbound queue.
//!
//! Postgres rows are the source of truth. The in-memory `Notify` only shortens
//! latency between an enqueue and the next sweep; a restart re-arms everything
//! from `next_attempt_at`.

use anyhow::{Result, anyhow};
use chrono::{DateTime, Utc};
use uuid::Uuid;

use crate::backend::Backend;
use crate::events::Event;
use crate::gmail;
use crate::graphql::types::{
    OutboundQueueRow, OutboundQueueState, QueueStateEvent, SendMessagePayload,
};
use crate::services::NewQueueRow;

mod worker;

pub use worker::QueueWorker;

pub const MAX_ATTEMPTS: i32 = 6;

pub const LEASE_SECONDS: i64 = 60;

/// How long an uploaded file waits for a message to claim it.
pub const UPLOAD_KEEP_HOURS: i64 = 24;

#[derive(Debug, Clone)]
pub struct SendDraft {
    /// One of the account's send-as addresses, or `None` for the default.
    pub from: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    pub text: String,
    pub html: Option<String>,
    pub in_reply_to_message_id: Option<Uuid>,
    pub send_and_archive: bool,
    pub idempotency_key: String,
    pub client_idempotency_key: Option<String>,
    /// Files from the upload route to send with the message.
    pub attachment_ids: Vec<Uuid>,
    /// Attachments of received messages to send again.
    pub forward_attachment_ids: Vec<Uuid>,
}

/// The `From` header for a requested sender. Only an address Gmail lists
/// as one of the account's own is accepted, so a client cannot name
/// anyone else. The account's default address needs no header.
pub(crate) async fn resolve_from(
    backend: &Backend,
    account_id: Uuid,
    requested: Option<&str>,
) -> Result<Option<String>> {
    let Some(requested) = requested.map(str::trim).filter(|value| !value.is_empty()) else {
        return Ok(None);
    };
    let known = backend.store.send_as(account_id).await?;
    let Some(address) = known
        .iter()
        .find(|address| address.email.eq_ignore_ascii_case(requested))
    else {
        return Err(anyhow!(
            "{requested} is not one of this account's addresses"
        ));
    };
    if address.is_default {
        return Ok(None);
    }
    Ok(Some(gmail::from_header(
        address.name.as_deref(),
        &address.email,
    )))
}

pub async fn send_now(
    backend: &Backend,
    account_id: Uuid,
    draft: SendDraft,
) -> Result<SendMessagePayload> {
    let now = Utc::now();
    let grace = i64::from(backend.config.grace_hold_seconds.min(30));
    let (state, hold_until, retract_until, next_attempt_at) = if grace > 0 {
        let deadline = now + chrono::Duration::seconds(grace);
        (
            OutboundQueueState::Held,
            Some(deadline),
            Some(deadline),
            deadline,
        )
    } else {
        (OutboundQueueState::Queued, None, None, now)
    };

    let from = resolve_from(backend, account_id, draft.from.as_deref()).await?;
    let (row, deduplicated) = backend
        .store
        .enqueue(NewQueueRow {
            account_id,
            from,
            state,
            idempotency_key: draft.idempotency_key,
            client_idempotency_key: draft.client_idempotency_key,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            body_json: Some(
                serde_json::to_vec(&serde_json::json!({
                    "text": draft.text,
                    "html": draft.html,
                }))
                .expect("serializing body"),
            ),
            in_reply_to_message_id: draft.in_reply_to_message_id,
            send_and_archive: draft.send_and_archive,
            scheduled_at: None,
            hold_until,
            retract_until,
            next_attempt_at,
            attachment_upload_ids: draft.attachment_ids,
            forward_attachment_ids: draft.forward_attachment_ids,
        })
        .await?;

    if !deduplicated {
        publish(backend, &row, None);
        backend.wake_queue();
    }
    Ok(SendMessagePayload { row, deduplicated })
}

pub async fn schedule(
    backend: &Backend,
    account_id: Uuid,
    draft: SendDraft,
    scheduled_at: DateTime<Utc>,
) -> Result<SendMessagePayload> {
    let from = resolve_from(backend, account_id, draft.from.as_deref()).await?;
    let (row, deduplicated) = backend
        .store
        .enqueue(NewQueueRow {
            account_id,
            from,
            state: OutboundQueueState::Scheduled,
            idempotency_key: draft.idempotency_key,
            client_idempotency_key: draft.client_idempotency_key,
            to: draft.to,
            cc: draft.cc,
            bcc: draft.bcc,
            subject: draft.subject,
            body_json: Some(
                serde_json::to_vec(&serde_json::json!({
                    "text": draft.text,
                    "html": draft.html,
                }))
                .expect("serializing body"),
            ),
            in_reply_to_message_id: draft.in_reply_to_message_id,
            send_and_archive: draft.send_and_archive,
            scheduled_at: Some(scheduled_at),
            hold_until: None,
            retract_until: None,
            next_attempt_at: scheduled_at,
            attachment_upload_ids: draft.attachment_ids,
            forward_attachment_ids: draft.forward_attachment_ids,
        })
        .await?;
    if !deduplicated {
        publish(backend, &row, None);
        backend.wake_queue();
    }
    Ok(SendMessagePayload { row, deduplicated })
}

pub async fn cancel(
    backend: &Backend,
    account_id: Uuid,
    id: Uuid,
    idempotency_key: &str,
) -> Result<OutboundQueueRow> {
    let previous = backend
        .store
        .queue_record(account_id, id)
        .await?
        .map(|row| row.state);
    let row = backend
        .store
        .transition(
            account_id,
            id,
            &[
                OutboundQueueState::Scheduled,
                OutboundQueueState::Held,
                OutboundQueueState::Queued,
            ],
            OutboundQueueState::Cancelled,
            "client",
            Some("cancelled before provider dispatch"),
            Some(idempotency_key),
        )
        .await?
        .ok_or_else(|| anyhow!("queue row is no longer cancellable"))?;
    publish(backend, &row, previous);
    Ok(row)
}

pub async fn retract(
    backend: &Backend,
    account_id: Uuid,
    id: Uuid,
    idempotency_key: &str,
) -> Result<OutboundQueueRow> {
    let now = Utc::now();
    let row = backend
        .store
        .queue_record(account_id, id)
        .await?
        .ok_or_else(|| anyhow!("queue row not found"))?;
    if let Some(deadline) = row.retract_until {
        if now > deadline {
            return Err(anyhow!("the retract window has closed"));
        }
    } else if row.state != OutboundQueueState::Held {
        return Err(anyhow!(
            "retract is only available during a server grace hold; the shipped default is client-side"
        ));
    }
    let previous = row.state;

    let row = backend
        .store
        .transition(
            account_id,
            id,
            &[OutboundQueueState::Held, OutboundQueueState::Queued],
            OutboundQueueState::Cancelled,
            "client",
            Some("retracted during the server grace window"),
            Some(idempotency_key),
        )
        .await?
        .ok_or_else(|| anyhow!("queue row is no longer retractable"))?;
    publish(backend, &row, Some(previous));
    Ok(row)
}

fn publish(backend: &Backend, row: &OutboundQueueRow, previous: Option<OutboundQueueState>) {
    backend
        .bus
        .publish(Event::QueueState(Box::new(QueueStateEvent {
            queue_id: row.id.clone(),
            account_id: row.account_id.clone(),
            previous_state: previous,
            state: row.state,
            row: row.clone(),
            occurred_at: Utc::now(),
        })));
}
