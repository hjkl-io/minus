//! The worker's side of the outbound queue: leases, attempts and endings.

use std::collections::HashMap;

use anyhow::Result;
use chrono::{DateTime, Duration, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{OutboundQueueRow, OutboundQueueState};

use super::super::Store;
use super::super::queue::read::{QueueRecord, queue_from_row, state_str};
use super::super::sealing::Vault;

pub(in crate::services) async fn insert_audit(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    queue_id: Uuid,
    from_state: Option<OutboundQueueState>,
    to_state: OutboundQueueState,
    actor: &str,
    detail: Option<&str>,
    idempotency_key: Option<&str>,
) -> Result<()> {
    sqlx::query(
        r#"
        INSERT INTO outbound_queue_audit
            (queue_id, from_state, to_state, actor, detail, idempotency_key)
        VALUES ($1, $2::outbound_queue_state, $3::outbound_queue_state, $4, $5, $6)
        "#,
    )
    .bind(queue_id)
    .bind(from_state.map(state_str))
    .bind(state_str(to_state))
    .bind(actor)
    .bind(detail)
    .bind(idempotency_key)
    .execute(&mut **tx)
    .await?;
    Ok(())
}

/// A message that was sent or cancelled has no more use for its uploads.
pub(in crate::services) async fn delete_uploads(
    tx: &mut sqlx::Transaction<'_, sqlx::Postgres>,
    queue_id: Uuid,
) -> Result<()> {
    sqlx::query("DELETE FROM outbound_attachment_uploads WHERE queue_id = $1")
        .bind(queue_id)
        .execute(&mut **tx)
        .await?;
    Ok(())
}

pub fn backoff_for_attempt(attempt: i32) -> Duration {
    let seconds = 2i64.saturating_pow(attempt.clamp(0, 8) as u32).min(900);
    Duration::seconds(seconds)
}

impl Store {
    pub async fn claim_due(
        &self,
        worker_id: &str,
        lease_seconds: i64,
        limit: i64,
    ) -> Result<Vec<QueueRecord>> {
        let rows = sqlx::query(
            r#"
            WITH due AS (
                SELECT id FROM outbound_queue
                WHERE state::text IN ('held', 'queued', 'scheduled')
                  AND next_attempt_at <= now()
                  AND (lease_expires_at IS NULL OR lease_expires_at < now())
                ORDER BY next_attempt_at ASC
                LIMIT $3
                FOR UPDATE SKIP LOCKED
            )
            UPDATE outbound_queue q
            SET lease_owner = $1,
                lease_expires_at = now() + ($2 * interval '1 second'),
                updated_at = now()
            FROM due
            WHERE q.id = due.id
            RETURNING q.*, q.state::text AS state_text
            "#,
        )
        .bind(worker_id)
        .bind(lease_seconds)
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        let mut vaults: HashMap<Uuid, Vault> = HashMap::new();
        let mut records = Vec::with_capacity(rows.len());
        for row in &rows {
            let account_id: Uuid = row.get("account_id");
            let vault = self.vault_in(&mut vaults, account_id).await?;
            records.push(queue_from_row(row, vault)?);
        }
        Ok(records)
    }

    /// Clear leases left behind by a killed process. The next sweep claims the
    /// rows again; no in-memory timer is trusted.
    pub async fn sweep_expired_leases(&self) -> Result<u64> {
        let result = sqlx::query(
            r#"
            UPDATE outbound_queue
            SET lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
            WHERE state::text IN ('held', 'queued', 'scheduled')
              AND lease_expires_at IS NOT NULL
              AND lease_expires_at < now()
            "#,
        )
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected())
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn transition(
        &self,
        account_id: Uuid,
        id: Uuid,
        from_states: &[OutboundQueueState],
        to_state: OutboundQueueState,
        actor: &str,
        detail: Option<&str>,
        idempotency_key: Option<&str>,
    ) -> Result<Option<OutboundQueueRow>> {
        let from: Vec<String> = from_states
            .iter()
            .map(|state| state_str(*state).to_string())
            .collect();
        let mut tx = self.pool.begin().await?;
        let row = sqlx::query(
            r#"
            UPDATE outbound_queue
            SET state = $3::outbound_queue_state,
                lease_owner = NULL,
                lease_expires_at = NULL,
                updated_at = now()
            WHERE account_id = $1 AND id = $2 AND state::text = ANY($4)
            RETURNING id
            "#,
        )
        .bind(account_id)
        .bind(id)
        .bind(state_str(to_state))
        .bind(&from)
        .fetch_optional(&mut *tx)
        .await?;

        let Some(row) = row else {
            tx.rollback().await?;
            return Ok(None);
        };
        if to_state == OutboundQueueState::Cancelled {
            delete_uploads(&mut tx, id).await?;
        }
        let previous = from_states.first().copied();
        insert_audit(
            &mut tx,
            row.get("id"),
            previous,
            to_state,
            actor,
            detail,
            idempotency_key,
        )
        .await?;
        tx.commit().await?;
        self.queue_record(account_id, id).await
    }

    pub async fn record_attempt(
        &self,
        record: &QueueRecord,
        provider_request_id: &str,
    ) -> Result<i32> {
        let attempt_no = record.attempts + 1;
        sqlx::query(
            r#"
            INSERT INTO outbound_dispatch_attempts
                (queue_id, attempt_no, provider_request_id, outcome)
            VALUES ($1, $2, $3, 'started')
            ON CONFLICT (queue_id, attempt_no) DO NOTHING
            "#,
        )
        .bind(record.id)
        .bind(attempt_no)
        .bind(provider_request_id)
        .execute(&self.pool)
        .await?;
        sqlx::query(
            r#"
            UPDATE outbound_queue
            SET attempts = GREATEST(attempts, $2), updated_at = now()
            WHERE id = $1
            "#,
        )
        .bind(record.id)
        .bind(attempt_no)
        .execute(&self.pool)
        .await?;
        Ok(attempt_no)
    }

    pub async fn finish_attempt(
        &self,
        record: &QueueRecord,
        attempt_no: i32,
        outcome: &str,
        provider_message_id: Option<&str>,
        error: Option<&str>,
    ) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE outbound_dispatch_attempts
            SET outcome = $3, provider_message_id = $4, error = $5, finished_at = now()
            WHERE queue_id = $1 AND attempt_no = $2
            "#,
        )
        .bind(record.id)
        .bind(attempt_no)
        .bind(outcome)
        .bind(provider_message_id)
        .bind(error)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn mark_sent(
        &self,
        account_id: Uuid,
        id: Uuid,
        provider_message_id: &str,
        idempotency_key: Option<&str>,
    ) -> Result<Option<OutboundQueueRow>> {
        let mut tx = self.pool.begin().await?;
        let row = sqlx::query(
            r#"
            UPDATE outbound_queue
            SET state = 'sent', provider_message_id = $3, last_error = NULL,
                needs_attention = false, lease_owner = NULL, lease_expires_at = NULL,
                updated_at = now()
            WHERE account_id = $1 AND id = $2 AND state::text IN ('queued', 'held', 'scheduled')
            RETURNING id
            "#,
        )
        .bind(account_id)
        .bind(id)
        .bind(provider_message_id)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(row) = row else {
            tx.rollback().await?;
            return Ok(None);
        };
        delete_uploads(&mut tx, id).await?;
        insert_audit(
            &mut tx,
            row.get("id"),
            Some(OutboundQueueState::Queued),
            OutboundQueueState::Sent,
            "worker",
            Some("provider accepted the message"),
            idempotency_key,
        )
        .await?;
        tx.commit().await?;
        self.queue_record(account_id, id).await
    }

    pub async fn mark_retry(
        &self,
        account_id: Uuid,
        id: Uuid,
        attempts: i32,
        error: &str,
        next_attempt_at: DateTime<Utc>,
    ) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE outbound_queue
            SET attempts = $3, last_error = $4, next_attempt_at = $5,
                lease_owner = NULL, lease_expires_at = NULL, updated_at = now()
            WHERE account_id = $1 AND id = $2
            "#,
        )
        .bind(account_id)
        .bind(id)
        .bind(attempts)
        .bind(error)
        .bind(next_attempt_at)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn mark_failed(
        &self,
        account_id: Uuid,
        id: Uuid,
        attempts: i32,
        error: &str,
        idempotency_key: Option<&str>,
    ) -> Result<Option<OutboundQueueRow>> {
        let mut tx = self.pool.begin().await?;
        let row = sqlx::query(
            r#"
            UPDATE outbound_queue
            SET state = 'failed', attempts = $3, last_error = $4,
                needs_attention = true, lease_owner = NULL, lease_expires_at = NULL,
                updated_at = now()
            WHERE account_id = $1 AND id = $2 AND state::text IN ('queued', 'held', 'scheduled')
            RETURNING id
            "#,
        )
        .bind(account_id)
        .bind(id)
        .bind(attempts)
        .bind(error)
        .fetch_optional(&mut *tx)
        .await?;
        let Some(row) = row else {
            tx.rollback().await?;
            return Ok(None);
        };
        // A failed message is not sent again, but what failed may be put
        // right and sent as a new one, so its files are free to be claimed
        // for as long as an unclaimed upload is kept.
        sqlx::query("UPDATE outbound_attachment_uploads SET queue_id = NULL WHERE queue_id = $1")
            .bind(id)
            .execute(&mut *tx)
            .await?;
        insert_audit(
            &mut tx,
            row.get("id"),
            Some(OutboundQueueState::Queued),
            OutboundQueueState::Failed,
            "worker",
            Some("retry budget exhausted; needs attention"),
            idempotency_key,
        )
        .await?;
        tx.commit().await?;
        self.queue_record(account_id, id).await
    }
}
