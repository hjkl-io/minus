//! Threads: their flags, counts and people.

use anyhow::Result;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use sqlx::Row;
use uuid::Uuid;

use super::Store;
use super::messages::{MessageText, ParticipantData};
use super::sealing::{Vault, sealed};

/// What a thread's row says in words. The people are kept apart, because
/// they change with every message while these do not.
#[derive(Debug, Default, Serialize, Deserialize)]
pub(super) struct ThreadText {
    pub(super) subject: String,
    pub(super) snippet: String,
}

impl Store {
    /// The cached thread of a Gmail message, when the message is cached.
    pub async fn thread_of_provider_message(
        &self,
        account_id: Uuid,
        provider_message_id: &str,
    ) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            SELECT m.thread_id FROM messages m
            JOIN threads t ON t.id = m.thread_id
            WHERE m.account_id = $1 AND m.provider_message_id = $2
              AND t.deleted_at IS NULL
            "#,
        )
        .bind(account_id)
        .bind(provider_message_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("thread_id")))
    }

    /// The Gmail thread id for one of the account's threads.
    pub async fn thread_provider_id(
        &self,
        account_id: Uuid,
        thread_id: Uuid,
    ) -> Result<Option<String>> {
        let row = sqlx::query(
            r#"
            SELECT provider_thread_id FROM threads
            WHERE account_id = $1 AND id = $2 AND deleted_at IS NULL
            "#,
        )
        .bind(account_id)
        .bind(thread_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("provider_thread_id")))
    }

    /// The Gmail thread id of a thread whose whole conversation has not been
    /// read from Gmail yet. `None` once it has, or when there is no such thread.
    pub async fn thread_awaiting_completion(
        &self,
        account_id: Uuid,
        thread_id: Uuid,
    ) -> Result<Option<String>> {
        let row = sqlx::query(
            r#"
            SELECT provider_thread_id FROM threads
            WHERE account_id = $1 AND id = $2
              AND deleted_at IS NULL AND completed_at IS NULL
            "#,
        )
        .bind(account_id)
        .bind(thread_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("provider_thread_id")))
    }

    /// Records that every message Gmail has for the thread is cached. Later
    /// messages arrive one at a time through the history feed.
    pub async fn mark_thread_complete(&self, thread_id: Uuid) -> Result<()> {
        sqlx::query("UPDATE threads SET completed_at = now() WHERE id = $1")
            .bind(thread_id)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Marks one message read or unread. The thread is brought in line by
    /// `recompute_thread`. A message the cache does not hold is no error.
    pub async fn set_message_unread(
        &self,
        account_id: Uuid,
        provider_message_id: &str,
        unread: bool,
    ) -> Result<()> {
        sqlx::query(
            "UPDATE messages SET unread = $3 WHERE account_id = $1 AND provider_message_id = $2",
        )
        .bind(account_id)
        .bind(provider_message_id)
        .bind(unread)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn set_thread_read(&self, thread_id: Uuid, read: bool) -> Result<()> {
        sqlx::query("UPDATE messages SET unread = $2 WHERE thread_id = $1")
            .bind(thread_id)
            .bind(!read)
            .execute(&self.pool)
            .await?;
        self.recompute_thread(thread_id).await
    }

    pub async fn set_snooze(&self, thread_id: Uuid, until: Option<DateTime<Utc>>) -> Result<()> {
        sqlx::query("UPDATE threads SET snoozed_until = $2, updated_at = now() WHERE id = $1")
            .bind(thread_id)
            .bind(until)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    /// Ends a snooze and moves the thread to the top of the list.
    pub async fn mark_resurfaced(&self, thread_id: Uuid) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE threads
            SET snoozed_until = NULL, resurfaced_at = now(), updated_at = now()
            WHERE id = $1
            "#,
        )
        .bind(thread_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Snoozed threads whose time has come: `(account id, thread id)`.
    pub async fn due_snoozes(&self, limit: i64) -> Result<Vec<(Uuid, Uuid)>> {
        let rows = sqlx::query(
            r#"
            SELECT account_id, id FROM threads
            WHERE snoozed_until IS NOT NULL AND snoozed_until <= now()
              AND deleted_at IS NULL
            ORDER BY snoozed_until
            LIMIT $1
            "#,
        )
        .bind(limit)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .iter()
            .map(|row| (row.get("account_id"), row.get("id")))
            .collect())
    }

    #[allow(clippy::too_many_arguments)]
    pub(super) async fn upsert_thread(
        &self,
        vault: &Vault,
        account_id: Uuid,
        provider_thread_id: &str,
        subject: &str,
        snippet: &str,
        participants: &[ParticipantData],
        last_message_at: DateTime<Utc>,
        starred: bool,
    ) -> Result<Uuid> {
        let text = vault.seal(
            sealed::THREAD,
            &ThreadText {
                subject: subject.to_string(),
                snippet: snippet.to_string(),
            },
        )?;
        let people = vault.seal(sealed::THREAD_PEOPLE, participants)?;
        let row = sqlx::query(
            r#"
            INSERT INTO threads
                (id, account_id, provider_thread_id, sealed, people_sealed,
                 last_message_at, starred, deleted_at)
            VALUES ($1, $2, $3, $4, $5, $6, $7, NULL)
            ON CONFLICT (account_id, provider_thread_id) DO UPDATE SET
                sealed = $4,
                people_sealed = $5,
                last_message_at = GREATEST(threads.last_message_at, $6),
                starred = $7,
                deleted_at = NULL,
                updated_at = now()
            RETURNING id
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(account_id)
        .bind(provider_thread_id)
        .bind(text)
        .bind(people)
        .bind(last_message_at)
        .bind(starred)
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get("id"))
    }

    /// Brings a thread's counts, flags and people in line with its
    /// messages. The people are who each message is from, newest first; a
    /// thread with no messages keeps the people it had.
    pub async fn recompute_thread(&self, thread_id: Uuid) -> Result<()> {
        let Some(thread) = sqlx::query("SELECT account_id FROM threads WHERE id = $1")
            .bind(thread_id)
            .fetch_optional(&self.pool)
            .await?
        else {
            return Ok(());
        };
        let vault = self.vault(thread.get("account_id")).await?;
        let rows = sqlx::query(
            "SELECT sealed FROM messages WHERE thread_id = $1 ORDER BY received_at DESC",
        )
        .bind(thread_id)
        .fetch_all(&self.pool)
        .await?;
        let mut people = Vec::with_capacity(rows.len());
        for row in &rows {
            let text: MessageText = vault.open(sealed::MESSAGE, row.get("sealed"))?;
            people.push(text.from);
        }
        let people = if people.is_empty() {
            None
        } else {
            Some(vault.seal(sealed::THREAD_PEOPLE, &people)?)
        };
        sqlx::query(
            r#"
            UPDATE threads t
            SET message_count = stats.message_count,
                unread = stats.unread,
                has_attachments = stats.has_attachments,
                last_message_at = COALESCE(stats.last_message_at, t.last_message_at),
                people_sealed = COALESCE($2, t.people_sealed),
                updated_at = now()
            FROM (
                SELECT
                    count(*)::int AS message_count,
                    COALESCE(bool_or(unread), false) AS unread,
                    COALESCE(bool_or(has_attachments), false) AS has_attachments,
                    max(received_at) AS last_message_at
                FROM messages
                WHERE thread_id = $1
            ) stats
            WHERE t.id = $1
            "#,
        )
        .bind(thread_id)
        .bind(people)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn thread_uuid_by_provider(
        &self,
        account_id: Uuid,
        provider_thread_id: &str,
    ) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            SELECT id FROM threads
            WHERE account_id = $1 AND provider_thread_id = $2
            "#,
        )
        .bind(account_id)
        .bind(provider_thread_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("id")))
    }

    /// The newest message of one of the account's threads: the one an
    /// answer to the thread answers.
    pub async fn latest_message_of_thread(
        &self,
        account_id: Uuid,
        thread_id: Uuid,
    ) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            SELECT id FROM messages
            WHERE thread_id = $1 AND account_id = $2
            ORDER BY received_at DESC
            LIMIT 1
            "#,
        )
        .bind(thread_id)
        .bind(account_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("id")))
    }

    pub async fn thread_message_count(&self, thread_id: Uuid) -> Result<i64> {
        let row = sqlx::query("SELECT count(*) AS count FROM messages WHERE thread_id = $1")
            .bind(thread_id)
            .fetch_one(&self.pool)
            .await?;
        Ok(row.get("count"))
    }

    pub async fn soft_delete_thread(
        &self,
        account_id: Uuid,
        provider_thread_id: &str,
    ) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            UPDATE threads
            SET deleted_at = now(), updated_at = now()
            WHERE account_id = $1 AND provider_thread_id = $2
            RETURNING id
            "#,
        )
        .bind(account_id)
        .bind(provider_thread_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("id")))
    }
}
