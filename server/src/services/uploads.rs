//! Files a client uploaded to send with a message.

use anyhow::Result;
use chrono::{DateTime, Duration, Utc};
use sqlx::{Connection as _, Row};
use uuid::Uuid;

use tokio::sync::Semaphore;

use super::Store;
use super::accounts::Account;
use super::messages::FileText;
use super::sealing::sealed;

/// A file uploaded to go out with a message. The content stays in the
/// table, encrypted; this is what is known about it.
#[derive(Debug, Clone)]
pub struct Upload {
    pub id: Uuid,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: i64,
    pub sha256: String,
    pub created_at: DateTime<Utc>,
}

/// An uploaded file ready to send, decrypted.
pub struct UploadContent {
    pub filename: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

impl Store {
    /// Keeps a file a client uploaded, sealed with the account's key in the
    /// buffer it arrived in.
    pub async fn save_upload(
        &self,
        account_id: Uuid,
        filename: &str,
        content_type: &str,
        content: Vec<u8>,
    ) -> Result<Upload> {
        let vault = self.vault(account_id).await?;
        let text = vault.seal(
            sealed::UPLOAD,
            &FileText {
                filename: filename.to_string(),
                content_type: content_type.to_string(),
            },
        )?;
        // From here the file is briefly held more than once: sealed, bound
        // to the query, and in the connection's buffer. One file at a time
        // keeps that to one file's worth, however many arrive together.
        static STORING: Semaphore = Semaphore::const_new(1);
        let _storing = STORING.acquire().await?;
        let size_bytes = content.len() as i64;
        let sha256 = vault.hash(&content);
        let ciphertext =
            self.crypto
                .seal_attachment(&vault.dek, &account_id.to_string(), content)?;
        // Bound by value: the query holds its own copy from here on, and
        // this one is freed before the insert is sent.
        let mut connection = self.pool.acquire().await?;
        let inserted = sqlx::query(
            r#"
            INSERT INTO outbound_attachment_uploads
                (account_id, sealed, size_bytes, sha256, ciphertext)
            VALUES ($1, $2, $3, $4, $5)
            RETURNING id, created_at
            "#,
        )
        .bind(account_id)
        .bind(text)
        .bind(size_bytes)
        .bind(&sha256)
        .bind(ciphertext)
        .fetch_one(&mut *connection)
        .await;
        // A connection keeps the buffer it grew to send the file, and the
        // pool would come to hold one of those for each connection.
        connection.shrink_buffers();
        let row = inserted?;
        Ok(Upload {
            id: row.get("id"),
            filename: filename.to_string(),
            content_type: content_type.to_string(),
            size_bytes,
            sha256,
            created_at: row.get("created_at"),
        })
    }

    /// One of a queued message's uploads, decrypted for sending. `None`
    /// when the row is gone or was never this message's.
    pub async fn upload_content(
        &self,
        account: &Account,
        queue_id: Uuid,
        upload_id: Uuid,
    ) -> Result<Option<UploadContent>> {
        let mut connection = self.pool.acquire().await?;
        let found = sqlx::query(
            r#"
            SELECT sealed, ciphertext
            FROM outbound_attachment_uploads
            WHERE id = $1 AND account_id = $2 AND queue_id = $3
            "#,
        )
        .bind(upload_id)
        .bind(account.id)
        .bind(queue_id)
        .fetch_optional(&mut *connection)
        .await;
        // As in `save_upload`: the buffer the file was read into goes back
        // with the row, not into the pool.
        connection.shrink_buffers();
        drop(connection);
        let Some(row) = found? else {
            return Ok(None);
        };
        let text: Option<Vec<u8>> = row.get("sealed");
        let content: Vec<u8> = row.get("ciphertext");
        drop(row);
        let vault = self.vault_of(account)?;
        let text: FileText = vault.open(sealed::UPLOAD, text)?;
        let bytes = self
            .crypto
            .open_attachment(&vault.dek, &account.id.to_string(), content)?;
        Ok(Some(UploadContent {
            filename: text.filename,
            content_type: text.content_type,
            bytes,
        }))
    }

    /// Deletes uploads that no message has claimed within `max_age` of
    /// their arrival: files attached to a draft that was never sent.
    pub async fn sweep_unclaimed_uploads(&self, max_age: Duration) -> Result<u64> {
        let result = sqlx::query(
            r#"
            DELETE FROM outbound_attachment_uploads
            WHERE queue_id IS NULL
              AND created_at < now() - ($1 * interval '1 second')
            "#,
        )
        .bind(max_age.num_seconds())
        .execute(&self.pool)
        .await?;
        Ok(result.rows_affected())
    }
}
