//! Labels, and which thread carries which.

use std::collections::HashMap;

use anyhow::Result;
use async_graphql::ID;
use serde::{Deserialize, Serialize};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{Label, LabelKind};
use sqlx::postgres::PgRow;

use super::Store;
use super::sealing::{Vault, sealed};

#[derive(Debug, Clone)]
pub struct StoredLabel {
    pub id: Uuid,
    pub provider_label_id: Option<String>,
    pub name: String,
    pub kind: String,
    pub color: Option<String>,
    pub unread_count: i32,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub(super) struct LabelText {
    pub(super) name: String,
}

pub(super) fn label_from_row(row: &PgRow, vault: &Vault) -> Result<StoredLabel> {
    let text: LabelText = vault.open(sealed::LABEL, row.get("sealed"))?;
    Ok(StoredLabel {
        id: row.get("id"),
        provider_label_id: row.get("provider_label_id"),
        name: text.name,
        kind: row.get("kind"),
        color: row.get("color"),
        unread_count: row.get("unread_count"),
    })
}

/// System labels before the account's own, each kind by name whatever its
/// case. The database sorted these while it could read the names.
pub(super) fn label_order(label: &StoredLabel) -> (String, String, String) {
    (
        label.kind.clone(),
        label.name.to_lowercase(),
        label.name.clone(),
    )
}

pub(super) fn label_to_graphql(label: StoredLabel) -> Label {
    Label {
        id: ID::from(label.id.to_string()),
        name: label.name,
        kind: if label.kind == "system" {
            LabelKind::System
        } else {
            LabelKind::User
        },
        color: label.color,
        unread_count: label.unread_count,
    }
}

impl Store {
    pub async fn upsert_label(&self, account_id: Uuid, label: &StoredLabel) -> Result<Uuid> {
        let text = self.vault(account_id).await?.seal(
            sealed::LABEL,
            &LabelText {
                name: label.name.clone(),
            },
        )?;
        let row = sqlx::query(
            r#"
            INSERT INTO labels
                (id, account_id, provider_label_id, sealed, kind, color, unread_count)
            VALUES ($1, $2, $3, $4, $5, $6, $7)
            ON CONFLICT (account_id, provider_label_id) DO UPDATE SET
                sealed = $4, kind = $5, color = $6, unread_count = $7,
                deleted_at = NULL, updated_at = now()
            RETURNING id
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(account_id)
        .bind(&label.provider_label_id)
        .bind(text)
        .bind(&label.kind)
        .bind(&label.color)
        .bind(label.unread_count)
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get("id"))
    }

    pub async fn set_thread_labels(
        &self,
        thread_id: Uuid,
        provider_label_ids: &[String],
    ) -> Result<()> {
        let mut tx = self.pool.begin().await?;
        sqlx::query("DELETE FROM thread_labels WHERE thread_id = $1")
            .bind(thread_id)
            .execute(&mut *tx)
            .await?;
        if !provider_label_ids.is_empty() {
            sqlx::query(
                r#"
                INSERT INTO thread_labels (thread_id, label_id)
                SELECT t.id, l.id FROM threads t
                JOIN labels l ON l.account_id = t.account_id
                WHERE t.id = $1 AND l.provider_label_id = ANY($2)
                ON CONFLICT DO NOTHING
                "#,
            )
            .bind(thread_id)
            .bind(provider_label_ids)
            .execute(&mut *tx)
            .await?;
        }
        tx.commit().await?;
        self.sync_thread_flags(thread_id).await
    }

    pub async fn add_thread_labels(
        &self,
        thread_id: Uuid,
        provider_label_ids: &[String],
    ) -> Result<()> {
        self.change_thread_labels(thread_id, provider_label_ids, &[])
            .await
    }

    /// Add and remove labels by provider id, then bring the thread's starred
    /// and trashed flags in line with its labels.
    pub async fn change_thread_labels(
        &self,
        thread_id: Uuid,
        add: &[String],
        remove: &[String],
    ) -> Result<()> {
        if !remove.is_empty() {
            sqlx::query(
                r#"
                DELETE FROM thread_labels tl
                USING labels l
                WHERE tl.thread_id = $1 AND l.id = tl.label_id
                  AND l.provider_label_id = ANY($2)
                "#,
            )
            .bind(thread_id)
            .bind(remove)
            .execute(&self.pool)
            .await?;
        }
        if !add.is_empty() {
            sqlx::query(
                r#"
                INSERT INTO thread_labels (thread_id, label_id)
                SELECT t.id, l.id FROM threads t
                JOIN labels l ON l.account_id = t.account_id
                WHERE t.id = $1 AND l.provider_label_id = ANY($2)
                ON CONFLICT DO NOTHING
                "#,
            )
            .bind(thread_id)
            .bind(add)
            .execute(&self.pool)
            .await?;
        }
        self.sync_thread_flags(thread_id).await
    }

    pub(super) async fn sync_thread_flags(&self, thread_id: Uuid) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE threads t
            SET starred = EXISTS (
                    SELECT 1 FROM thread_labels tl JOIN labels l ON l.id = tl.label_id
                    WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'STARRED'),
                trashed = EXISTS (
                    SELECT 1 FROM thread_labels tl JOIN labels l ON l.id = tl.label_id
                    WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'TRASH'),
                updated_at = now()
            WHERE t.id = $1
            "#,
        )
        .bind(thread_id)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Gmail label ids for the account's label UUIDs. Unknown ids are dropped.
    pub async fn provider_label_ids(
        &self,
        account_id: Uuid,
        label_ids: &[Uuid],
    ) -> Result<Vec<String>> {
        let rows = sqlx::query(
            r#"
            SELECT provider_label_id FROM labels
            WHERE account_id = $1 AND id = ANY($2)
              AND provider_label_id IS NOT NULL AND deleted_at IS NULL
            "#,
        )
        .bind(account_id)
        .bind(label_ids)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows
            .iter()
            .map(|row| row.get("provider_label_id"))
            .collect())
    }

    pub async fn labels_for_account(&self, account_id: Uuid) -> Result<Vec<StoredLabel>> {
        let vault = self.vault(account_id).await?;
        self.labels_of_account(&vault, account_id).await
    }

    /// The account's labels: system labels first, then by name.
    pub(super) async fn labels_of_account(
        &self,
        vault: &Vault,
        account_id: Uuid,
    ) -> Result<Vec<StoredLabel>> {
        let rows = sqlx::query(
            r#"
            SELECT id, provider_label_id, sealed, kind, color, unread_count
            FROM labels
            WHERE account_id = $1 AND deleted_at IS NULL
            "#,
        )
        .bind(account_id)
        .fetch_all(&self.pool)
        .await?;
        let mut labels = rows
            .iter()
            .map(|row| label_from_row(row, vault))
            .collect::<Result<Vec<_>>>()?;
        labels.sort_by_cached_key(label_order);
        Ok(labels)
    }

    pub(super) async fn labels_for_threads(
        &self,
        vault: &Vault,
        thread_ids: &[Uuid],
    ) -> Result<HashMap<Uuid, Vec<Label>>> {
        if thread_ids.is_empty() {
            return Ok(HashMap::new());
        }
        let rows = sqlx::query(
            r#"
            SELECT tl.thread_id, l.id, l.provider_label_id, l.sealed, l.kind, l.color,
                   l.unread_count
            FROM thread_labels tl
            JOIN labels l ON l.id = tl.label_id
            WHERE tl.thread_id = ANY($1) AND l.deleted_at IS NULL
            "#,
        )
        .bind(thread_ids)
        .fetch_all(&self.pool)
        .await?;
        // A label is opened once, however many threads carry it.
        let mut opened: HashMap<Uuid, StoredLabel> = HashMap::new();
        let mut map: HashMap<Uuid, Vec<StoredLabel>> = HashMap::new();
        for row in &rows {
            let id: Uuid = row.get("id");
            let label = match opened.get(&id) {
                Some(label) => label.clone(),
                None => {
                    let label = label_from_row(row, vault)?;
                    opened.insert(id, label.clone());
                    label
                }
            };
            map.entry(row.get("thread_id")).or_default().push(label);
        }
        Ok(map
            .into_iter()
            .map(|(thread_id, mut labels)| {
                labels.sort_by_cached_key(label_order);
                (
                    thread_id,
                    labels.into_iter().map(label_to_graphql).collect(),
                )
            })
            .collect())
    }

    /// Unread threads in the inbox: the number for the app icon.
    pub async fn unread_inbox_count(&self, account_id: Uuid) -> Result<i64> {
        let row = sqlx::query(
            r#"
            SELECT count(*) AS unread
            FROM threads t
            WHERE t.account_id = $1 AND t.unread AND NOT t.trashed
              AND EXISTS (
                  SELECT 1 FROM thread_labels tl
                  JOIN labels l ON l.id = tl.label_id
                  WHERE tl.thread_id = t.id AND l.account_id = t.account_id AND l.provider_label_id = 'INBOX'
              )
            "#,
        )
        .bind(account_id)
        .fetch_one(&self.pool)
        .await?;
        Ok(row.get("unread"))
    }
}
