//! Where sync has got to in an account's Gmail history.

use anyhow::Result;
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use super::Store;

#[derive(Debug, Clone)]
pub struct SyncCursor {
    pub history_id: Option<String>,
    pub last_history_id: Option<String>,
    pub watch_expires_at: Option<DateTime<Utc>>,
}

impl Store {
    pub async fn sync_cursor(&self, account_id: Uuid) -> Result<Option<SyncCursor>> {
        let row = sqlx::query(
            r#"
            SELECT history_id, last_history_id, watch_expires_at
            FROM sync_cursors WHERE account_id = $1
            "#,
        )
        .bind(account_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| SyncCursor {
            history_id: row.get("history_id"),
            last_history_id: row.get("last_history_id"),
            watch_expires_at: row.get("watch_expires_at"),
        }))
    }

    pub async fn set_history_cursor(&self, account_id: Uuid, history_id: &str) -> Result<()> {
        sqlx::query(
            r#"
            INSERT INTO sync_cursors (account_id, history_id, last_history_id, last_delta_at)
            VALUES ($1, $2, $2, now())
            ON CONFLICT (account_id) DO UPDATE SET
                history_id = $2,
                last_history_id = $2,
                last_delta_at = now(),
                updated_at = now()
            "#,
        )
        .bind(account_id)
        .bind(history_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    pub async fn set_watch_expiry(
        &self,
        account_id: Uuid,
        expires_at: DateTime<Utc>,
    ) -> Result<()> {
        sqlx::query(
            r#"
            INSERT INTO sync_cursors (account_id, watch_expires_at)
            VALUES ($1, $2)
            ON CONFLICT (account_id) DO UPDATE SET
                watch_expires_at = $2,
                updated_at = now()
            "#,
        )
        .bind(account_id)
        .bind(expires_at)
        .execute(&self.pool)
        .await?;
        Ok(())
    }
}
