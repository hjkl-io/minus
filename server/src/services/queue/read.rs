//! Reading the outbound queue: one row, a list, a body.

use anyhow::Result;
use async_graphql::ID;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{OutboundQueueRow, OutboundQueueState, QueueAuditEntry};
use sqlx::postgres::PgRow;

use super::super::Store;
use super::super::accounts::Account;
use super::super::sealing::{Vault, sealed};

#[derive(Debug, Clone)]
pub struct QueueRecord {
    pub id: Uuid,
    pub account_id: Uuid,
    pub state: String,
    pub idempotency_key: String,
    pub client_idempotency_key: Option<String>,
    pub from_address: Option<String>,
    pub to_addresses: Vec<String>,
    pub cc_addresses: Vec<String>,
    pub bcc_addresses: Vec<String>,
    pub subject: String,
    pub body_sha256: Option<String>,
    pub body_ciphertext: Option<Vec<u8>>,
    pub body_alg: String,
    pub body_envelope_version: i32,
    pub in_reply_to_message_id: Option<Uuid>,
    pub send_and_archive: bool,
    pub scheduled_at: Option<DateTime<Utc>>,
    pub hold_until: Option<DateTime<Utc>>,
    pub retract_until: Option<DateTime<Utc>>,
    pub next_attempt_at: DateTime<Utc>,
    pub attempts: i32,
    pub lease_owner: Option<String>,
    pub lease_expires_at: Option<DateTime<Utc>>,
    pub provider_message_id: Option<String>,
    pub last_error: Option<String>,
    pub needs_attention: bool,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub attachment_upload_ids: Vec<Uuid>,
    pub forward_attachment_ids: Vec<Uuid>,
}

#[derive(Debug, Clone)]
pub struct QueueAuditRecord {
    pub id: i64,
    pub queue_id: Uuid,
    pub from_state: Option<String>,
    pub to_state: String,
    pub actor: String,
    pub detail: Option<String>,
    pub idempotency_key: Option<String>,
    pub occurred_at: DateTime<Utc>,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub(in crate::services) struct QueueText {
    pub(in crate::services) from: Option<String>,
    pub(in crate::services) to: Vec<String>,
    pub(in crate::services) cc: Vec<String>,
    pub(in crate::services) bcc: Vec<String>,
    pub(in crate::services) subject: String,
}

pub(in crate::services) fn state_str(state: OutboundQueueState) -> &'static str {
    match state {
        OutboundQueueState::Held => "held",
        OutboundQueueState::Queued => "queued",
        OutboundQueueState::Scheduled => "scheduled",
        OutboundQueueState::Sent => "sent",
        OutboundQueueState::Cancelled => "cancelled",
        OutboundQueueState::Failed => "failed",
    }
}

pub(in crate::services) fn state_from_str(value: &str) -> OutboundQueueState {
    match value {
        "held" => OutboundQueueState::Held,
        "scheduled" => OutboundQueueState::Scheduled,
        "sent" => OutboundQueueState::Sent,
        "cancelled" => OutboundQueueState::Cancelled,
        "failed" => OutboundQueueState::Failed,
        _ => OutboundQueueState::Queued,
    }
}

impl QueueRecord {
    pub(in crate::services) fn to_graphql(&self, audit: Vec<QueueAuditRecord>) -> OutboundQueueRow {
        OutboundQueueRow {
            id: ID::from(self.id.to_string()),
            account_id: ID::from(self.account_id.to_string()),
            state: state_from_str(&self.state),
            idempotency_key: self.idempotency_key.clone(),
            client_idempotency_key: self.client_idempotency_key.clone(),
            to: self.to_addresses.clone(),
            cc: self.cc_addresses.clone(),
            bcc: self.bcc_addresses.clone(),
            subject: self.subject.clone(),
            body_sha256: self.body_sha256.clone(),
            in_reply_to_message_id: self
                .in_reply_to_message_id
                .map(|id| ID::from(id.to_string())),
            send_and_archive: self.send_and_archive,
            scheduled_at: self.scheduled_at,
            hold_until: self.hold_until,
            retract_until: self.retract_until,
            attempts: self.attempts,
            lease_owner: self.lease_owner.clone(),
            lease_expires_at: self.lease_expires_at,
            provider_message_id: self.provider_message_id.clone(),
            last_error: self.last_error.clone(),
            needs_attention: self.needs_attention,
            created_at: self.created_at,
            updated_at: self.updated_at,
            audit: audit
                .into_iter()
                .map(|entry| QueueAuditEntry {
                    id: ID::from(entry.id.to_string()),
                    queue_id: ID::from(entry.queue_id.to_string()),
                    from_state: entry.from_state.as_deref().map(state_from_str),
                    to_state: state_from_str(&entry.to_state),
                    actor: entry.actor,
                    detail: entry.detail,
                    idempotency_key: entry.idempotency_key,
                    occurred_at: entry.occurred_at,
                })
                .collect(),
        }
    }
}

pub(in crate::services) fn queue_from_row(row: &PgRow, vault: &Vault) -> Result<QueueRecord> {
    let text: QueueText = vault.open(sealed::QUEUE, row.get("sealed"))?;
    Ok(QueueRecord {
        id: row.get("id"),
        account_id: row.get("account_id"),
        state: row.get("state_text"),
        idempotency_key: row.get("idempotency_key"),
        client_idempotency_key: row.get("client_idempotency_key"),
        from_address: text.from,
        to_addresses: text.to,
        cc_addresses: text.cc,
        bcc_addresses: text.bcc,
        subject: text.subject,
        body_sha256: row.get("body_sha256"),
        body_ciphertext: row.get("body_ciphertext"),
        body_alg: row.get("body_alg"),
        body_envelope_version: row.get("body_envelope_version"),
        in_reply_to_message_id: row.get("in_reply_to_message_id"),
        send_and_archive: row.get("send_and_archive"),
        scheduled_at: row.get("scheduled_at"),
        hold_until: row.get("hold_until"),
        retract_until: row.get("retract_until"),
        next_attempt_at: row.get("next_attempt_at"),
        attempts: row.get("attempts"),
        lease_owner: row.get("lease_owner"),
        lease_expires_at: row.get("lease_expires_at"),
        provider_message_id: row.get("provider_message_id"),
        last_error: row.get("last_error"),
        needs_attention: row.get("needs_attention"),
        created_at: row.get("created_at"),
        updated_at: row.get("updated_at"),
        attachment_upload_ids: row.get("attachment_upload_ids"),
        forward_attachment_ids: row.get("forward_attachment_ids"),
    })
}

impl Store {
    pub async fn queue_record(
        &self,
        account_id: Uuid,
        id: Uuid,
    ) -> Result<Option<OutboundQueueRow>> {
        let row = sqlx::query(
            r#"
            SELECT q.*, q.state::text AS state_text
            FROM outbound_queue q
            WHERE q.account_id = $1 AND q.id = $2
            "#,
        )
        .bind(account_id)
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else {
            return Ok(None);
        };
        let record = queue_from_row(&row, &self.vault(account_id).await?)?;
        let audit = self.queue_audit(record.id).await?;
        Ok(Some(record.to_graphql(audit)))
    }

    /// What each of the account's queued messages is sent from, by its
    /// idempotency key and in that order. `None` is the default address.
    pub async fn queue_senders(&self, account_id: Uuid) -> Result<Vec<(String, Option<String>)>> {
        let vault = self.vault(account_id).await?;
        let rows = sqlx::query(
            r#"
            SELECT q.*, q.state::text AS state_text
            FROM outbound_queue q
            WHERE q.account_id = $1
            ORDER BY q.idempotency_key
            "#,
        )
        .bind(account_id)
        .fetch_all(&self.pool)
        .await?;
        rows.iter()
            .map(|row| {
                let record = queue_from_row(row, &vault)?;
                Ok((record.idempotency_key, record.from_address))
            })
            .collect()
    }

    pub async fn list_queue(
        &self,
        account_id: Uuid,
        states: Option<Vec<OutboundQueueState>>,
        limit: i32,
    ) -> Result<Vec<OutboundQueueRow>> {
        let state_filter: Vec<String> = states
            .unwrap_or_default()
            .into_iter()
            .map(state_str)
            .map(str::to_string)
            .collect();
        let rows = sqlx::query(
            r#"
            SELECT q.*, q.state::text AS state_text
            FROM outbound_queue q
            WHERE q.account_id = $1
              AND (cardinality($2) = 0 OR q.state::text = ANY($2))
            ORDER BY q.created_at DESC
            LIMIT $3
            "#,
        )
        .bind(account_id)
        .bind(&state_filter)
        .bind(limit.clamp(1, 500))
        .fetch_all(&self.pool)
        .await?;
        let vault = self.vault(account_id).await?;
        let mut output = Vec::with_capacity(rows.len());
        for row in rows {
            let record = queue_from_row(&row, &vault)?;
            let audit = self.queue_audit(record.id).await?;
            output.push(record.to_graphql(audit));
        }
        Ok(output)
    }

    pub async fn queue_body(
        &self,
        record: &QueueRecord,
        account: &Account,
    ) -> Result<Option<(String, Option<String>)>> {
        let Some(ciphertext) = record.body_ciphertext.as_deref() else {
            return Ok(None);
        };
        let dek = self.account_dek(account).await?;
        let plaintext = self
            .crypto
            .open_body(&dek, &account.id.to_string(), ciphertext)?;
        let value: serde_json::Value = serde_json::from_slice(&plaintext)?;
        let text = value
            .get("text")
            .and_then(|value| value.as_str())
            .unwrap_or_default()
            .to_string();
        let html = value
            .get("html")
            .and_then(|value| value.as_str())
            .map(str::to_string);
        Ok(Some((text, html)))
    }

    pub async fn provider_message_id(&self, message_id: Uuid) -> Result<Option<String>> {
        let row = sqlx::query("SELECT provider_message_id FROM messages WHERE id = $1")
            .bind(message_id)
            .fetch_optional(&self.pool)
            .await?;
        Ok(row.map(|row| row.get("provider_message_id")))
    }

    pub(in crate::services) async fn queue_audit(
        &self,
        queue_id: Uuid,
    ) -> Result<Vec<QueueAuditRecord>> {
        let rows = sqlx::query(
            r#"
            SELECT id, queue_id, from_state::text AS from_state, to_state::text AS to_state,
                   actor, detail, idempotency_key, occurred_at
            FROM outbound_queue_audit
            WHERE queue_id = $1
            ORDER BY occurred_at ASC, id ASC
            "#,
        )
        .bind(queue_id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .iter()
            .map(|row| QueueAuditRecord {
                id: row.get("id"),
                queue_id: row.get("queue_id"),
                from_state: row.get("from_state"),
                to_state: row.get("to_state"),
                actor: row.get("actor"),
                detail: row.get("detail"),
                idempotency_key: row.get("idempotency_key"),
                occurred_at: row.get("occurred_at"),
            })
            .collect())
    }
}
