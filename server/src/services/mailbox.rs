//! What the apps read: a mailbox's changes, its thread list, one thread.

use anyhow::Result;
use async_graphql::ID;
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{MailboxDelta, Thread, ThreadSummary};
use sqlx::postgres::PgRow;

use super::Store;
use super::labels::label_to_graphql;
use super::messages::ParticipantData;
use super::sealing::{Vault, sealed};
use super::threads::ThreadText;

pub(super) fn summary_from_row(row: &PgRow, vault: &Vault) -> Result<ThreadSummary> {
    let text: ThreadText = vault.open(sealed::THREAD, row.get("sealed"))?;
    let people: Vec<ParticipantData> =
        vault.open(sealed::THREAD_PEOPLE, row.get("people_sealed"))?;
    Ok(summary_from(row, text, people))
}

pub(super) fn summary_from(
    row: &PgRow,
    text: ThreadText,
    people: Vec<ParticipantData>,
) -> ThreadSummary {
    ThreadSummary {
        id: ID::from(row.get::<Uuid, _>("id").to_string()),
        subject: text.subject,
        snippet: text.snippet,
        participants: people.into_iter().map(Into::into).collect(),
        last_message_at: row.get("last_message_at"),
        unread: row.get("unread"),
        starred: row.get("starred"),
        labels: Vec::new(),
        message_count: row.get("message_count"),
        has_attachments: row.get("has_attachments"),
        snoozed_until: row.get("snoozed_until"),
    }
}

pub(super) fn parse_cursor(value: &str) -> Option<Option<DateTime<Utc>>> {
    let micros: i64 = value.parse().ok()?;
    Some(DateTime::<Utc>::from_timestamp_micros(micros))
}

impl Store {
    pub async fn mailbox_delta(
        &self,
        account_id: Uuid,
        cursor: Option<&str>,
    ) -> Result<MailboxDelta> {
        let vault = self.vault(account_id).await?;
        let parsed = cursor.map(parse_cursor);
        let reset_required = cursor.is_some() && parsed.is_none();
        let since = parsed.flatten();

        let rows = sqlx::query(
            r#"
            SELECT t.id, t.sealed, t.people_sealed,
                   GREATEST(t.last_message_at, t.resurfaced_at) AS last_message_at,
                   t.unread, t.starred, t.message_count, t.has_attachments, t.snoozed_until
            FROM threads t
            WHERE t.account_id = $1
              AND t.deleted_at IS NULL
              AND ($2::timestamptz IS NULL OR t.updated_at > $2)
            ORDER BY GREATEST(t.last_message_at, t.resurfaced_at) DESC
            LIMIT 500
            "#,
        )
        .bind(account_id)
        .bind(since)
        .fetch_all(&self.pool)
        .await?;

        let mut upserts = Vec::with_capacity(rows.len());
        let mut thread_ids = Vec::with_capacity(rows.len());
        for row in &rows {
            let id: Uuid = row.get("id");
            thread_ids.push(id);
            upserts.push(summary_from_row(row, &vault)?);
        }
        let label_map = self.labels_for_threads(&vault, &thread_ids).await?;
        for (summary, id) in upserts.iter_mut().zip(thread_ids.iter()) {
            summary.labels = label_map.get(id).cloned().unwrap_or_default();
        }

        let deleted_rows = sqlx::query(
            r#"
            SELECT id FROM threads
            WHERE account_id = $1 AND deleted_at IS NOT NULL
              AND ($2::timestamptz IS NULL OR deleted_at > $2)
            LIMIT 500
            "#,
        )
        .bind(account_id)
        .bind(since)
        .fetch_all(&self.pool)
        .await?;
        let deleted_thread_ids = deleted_rows
            .iter()
            .map(|row| ID::from(row.get::<Uuid, _>("id").to_string()))
            .collect();

        let labels = self
            .labels_of_account(&vault, account_id)
            .await?
            .into_iter()
            .map(label_to_graphql)
            .collect();

        Ok(MailboxDelta {
            next_cursor: Utc::now().timestamp_micros().to_string(),
            has_more: rows.len() == 500,
            reset_required,
            upserts,
            labels,
            deleted_thread_ids,
        })
    }

    pub async fn thread_summaries(
        &self,
        account_id: Uuid,
        limit: i64,
    ) -> Result<Vec<ThreadSummary>> {
        let rows = sqlx::query(
            r#"
            SELECT t.id, t.sealed, t.people_sealed,
                   GREATEST(t.last_message_at, t.resurfaced_at) AS last_message_at,
                   t.unread, t.starred, t.message_count, t.has_attachments, t.snoozed_until
            FROM threads t
            WHERE t.account_id = $1 AND t.deleted_at IS NULL
            ORDER BY GREATEST(t.last_message_at, t.resurfaced_at) DESC
            LIMIT $2
            "#,
        )
        .bind(account_id)
        .bind(limit.clamp(1, 1000))
        .fetch_all(&self.pool)
        .await?;
        let vault = self.vault(account_id).await?;
        let mut summaries = Vec::with_capacity(rows.len());
        let mut ids = Vec::with_capacity(rows.len());
        for row in &rows {
            ids.push(row.get::<Uuid, _>("id"));
            summaries.push(summary_from_row(row, &vault)?);
        }
        let label_map = self.labels_for_threads(&vault, &ids).await?;
        for (summary, id) in summaries.iter_mut().zip(ids.iter()) {
            summary.labels = label_map.get(id).cloned().unwrap_or_default();
        }
        Ok(summaries)
    }

    pub async fn thread_summary(
        &self,
        account_id: Uuid,
        thread_id: Uuid,
    ) -> Result<Option<ThreadSummary>> {
        let row = sqlx::query(
            r#"
            SELECT t.id, t.sealed, t.people_sealed,
                   GREATEST(t.last_message_at, t.resurfaced_at) AS last_message_at,
                   t.unread, t.starred, t.message_count, t.has_attachments, t.snoozed_until
            FROM threads t
            WHERE t.account_id = $1 AND t.id = $2 AND t.deleted_at IS NULL
            "#,
        )
        .bind(account_id)
        .bind(thread_id)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else {
            return Ok(None);
        };
        let vault = self.vault(account_id).await?;
        let mut summary = summary_from_row(&row, &vault)?;
        summary.labels = self
            .labels_for_threads(&vault, &[thread_id])
            .await?
            .get(&thread_id)
            .cloned()
            .unwrap_or_default();
        Ok(Some(summary))
    }

    pub async fn thread_full(&self, account_id: Uuid, thread_id: Uuid) -> Result<Option<Thread>> {
        let Some(summary) = self.thread_summary(account_id, thread_id).await? else {
            return Ok(None);
        };
        let messages = self.messages_for_thread(account_id, thread_id).await?;
        Ok(Some(Thread {
            id: summary.id,
            subject: summary.subject,
            participants: summary.participants,
            labels: summary.labels,
            last_message_at: summary.last_message_at,
            unread: summary.unread,
            starred: summary.starred,
            messages,
        }))
    }
}
