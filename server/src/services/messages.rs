//! Cached messages and their attachments.

use std::collections::HashMap;

use anyhow::Result;
use async_graphql::ID;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{Attachment, Message, Participant};
use std::slice;

use super::Store;
use super::sealing::{Vault, sealed};

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
pub struct ParticipantData {
    pub name: Option<String>,
    pub email: String,
}

impl From<ParticipantData> for Participant {
    fn from(value: ParticipantData) -> Self {
        Self {
            name: value.name,
            email: value.email,
        }
    }
}

#[derive(Debug, Clone)]
pub struct StoredMessage {
    pub id: Uuid,
    pub thread_id: Uuid,
    pub provider_message_id: String,
    pub from: ParticipantData,
    pub to: Vec<ParticipantData>,
    pub cc: Vec<ParticipantData>,
    pub subject: String,
    pub snippet: String,
    pub body_ciphertext: Option<Vec<u8>>,
    pub body_sha256: Option<String>,
    pub body_alg: String,
    pub body_envelope_version: i32,
    pub received_at: DateTime<Utc>,
    pub unread: bool,
    pub has_attachments: bool,
}

#[derive(Debug, Clone)]
pub struct NewMessage {
    pub account_id: Uuid,
    pub provider_message_id: String,
    pub provider_thread_id: String,
    pub from: ParticipantData,
    pub to: Vec<ParticipantData>,
    pub cc: Vec<ParticipantData>,
    pub subject: String,
    pub snippet: String,
    pub body_json: Option<Vec<u8>>,
    pub received_at: DateTime<Utc>,
    pub unread: bool,
    pub has_attachments: bool,
    pub attachments: Vec<NewAttachment>,
    pub provider_label_ids: Vec<String>,
}

#[derive(Debug, Clone)]
pub struct NewAttachment {
    pub provider_attachment_id: String,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: i64,
    pub sha256: Option<String>,
}

#[derive(Debug, Clone)]
pub struct AttachmentSource {
    pub provider_message_id: String,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: i64,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub(super) struct MessageText {
    pub(super) from: ParticipantData,
    pub(super) to: Vec<ParticipantData>,
    pub(super) cc: Vec<ParticipantData>,
    pub(super) subject: String,
    pub(super) snippet: String,
}

#[derive(Debug, Default, Serialize, Deserialize)]
pub(super) struct FileText {
    pub(super) filename: String,
    pub(super) content_type: String,
}

/// The id of one attachment row, the same every time its message is cached.
///
/// A message is cached again whenever its labels change (opening it marks it
/// read), and Gmail hands out a new attachment id on every read, so neither
/// that id nor a random one outlives a refresh. The apps keep these ids in
/// their thread cache and ask for the content by them later, so an id that
/// changes turns every download into a 404. `repeat` tells apart parts of
/// one message that share a name, type and size.
pub(super) fn attachment_row_id(
    message_id: Uuid,
    attachment: &NewAttachment,
    repeat: usize,
) -> Uuid {
    let mut hasher = Sha256::new();
    hasher.update(message_id.as_bytes());
    hasher.update((repeat as u64).to_be_bytes());
    for text in [&attachment.filename, &attachment.content_type] {
        // Length first, so two fields cannot run together into another pair.
        hasher.update((text.len() as u64).to_be_bytes());
        hasher.update(text.as_bytes());
    }
    hasher.update(attachment.size_bytes.to_be_bytes());
    let digest = hasher.finalize();

    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&digest[..16]);
    // Marked as a version 8 (custom) UUID, which is what a hash-derived id is.
    bytes[6] = (bytes[6] & 0x0f) | 0x80;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    Uuid::from_bytes(bytes)
}

/// How much of a message Gmail was asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Content {
    /// Everything: a message without files has none.
    Whole,
    /// The headers alone, which say nothing certain about body or files.
    Outline,
}

impl Store {
    pub async fn upsert_message(&self, message: NewMessage) -> Result<Uuid> {
        self.write_message(message, Content::Whole).await
    }

    /// Caches a message known only by its headers. What an earlier whole
    /// read stored is kept: the body, the files and that it has files.
    pub async fn upsert_message_outline(&self, message: NewMessage) -> Result<Uuid> {
        self.write_message(message, Content::Outline).await
    }

    async fn write_message(&self, message: NewMessage, content: Content) -> Result<Uuid> {
        let vault = self.vault(message.account_id).await?;
        let (body_sha256, body_ciphertext) = match message.body_json.as_deref() {
            Some(plaintext) => (
                Some(vault.hash(plaintext)),
                Some(vault.seal_body(plaintext)?),
            ),
            None => (None, None),
        };
        let text = vault.seal(
            sealed::MESSAGE,
            &MessageText {
                from: message.from.clone(),
                to: message.to.clone(),
                cc: message.cc.clone(),
                subject: message.subject.clone(),
                snippet: message.snippet.clone(),
            },
        )?;

        let thread_id = self
            .upsert_thread(
                &vault,
                message.account_id,
                &message.provider_thread_id,
                &message.subject,
                &message.snippet,
                slice::from_ref(&message.from),
                message.received_at,
                message.provider_label_ids.iter().any(|id| id == "STARRED"),
            )
            .await?;

        let row = sqlx::query(
            r#"
            INSERT INTO messages (
                id, account_id, thread_id, provider_message_id,
                sealed, body_ciphertext, body_sha256,
                received_at, unread, has_attachments
            )
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10)
            ON CONFLICT (account_id, provider_message_id) DO UPDATE SET
                thread_id = $3,
                sealed = $5,
                body_ciphertext = COALESCE($6, messages.body_ciphertext),
                body_sha256 = COALESCE($7, messages.body_sha256),
                received_at = $8,
                unread = $9,
                has_attachments = CASE WHEN $11 THEN $10 ELSE messages.has_attachments OR $10 END,
                updated_at = now()
            RETURNING id
            "#,
        )
        .bind(Uuid::new_v4())
        .bind(message.account_id)
        .bind(thread_id)
        .bind(&message.provider_message_id)
        .bind(text)
        .bind(&body_ciphertext)
        .bind(&body_sha256)
        .bind(message.received_at)
        .bind(message.unread)
        .bind(message.has_attachments)
        .bind(content == Content::Whole)
        .fetch_one(&self.pool)
        .await?;
        let message_id: Uuid = row.get("id");

        if content == Content::Whole {
            self.replace_attachments(&vault, message_id, &message.attachments)
                .await?;
        }

        // One message only adds labels: a thread is in the inbox when any of
        // its messages is. Whole-thread refreshes replace the set.
        self.add_thread_labels(thread_id, &message.provider_label_ids)
            .await?;
        self.recompute_thread(thread_id).await?;
        Ok(message_id)
    }

    async fn replace_attachments(
        &self,
        vault: &Vault,
        message_id: Uuid,
        attachments: &[NewAttachment],
    ) -> Result<()> {
        sqlx::query("DELETE FROM attachments WHERE message_id = $1")
            .bind(message_id)
            .execute(&self.pool)
            .await?;
        let mut repeats: HashMap<(&str, &str, i64), usize> = HashMap::new();
        for attachment in attachments {
            let repeat = repeats
                .entry((
                    attachment.filename.as_str(),
                    attachment.content_type.as_str(),
                    attachment.size_bytes,
                ))
                .or_insert(0);
            let attachment_id = attachment_row_id(message_id, attachment, *repeat);
            *repeat += 1;
            sqlx::query(
                r#"
                INSERT INTO attachments (
                    id, message_id, sealed, size_bytes,
                    sha256, alg, envelope_version
                )
                VALUES ($1, $2, $3, $4, $5, 'AES-256-GCM', 1)
                "#,
            )
            .bind(attachment_id)
            .bind(message_id)
            .bind(vault.seal(
                sealed::ATTACHMENT,
                &FileText {
                    filename: attachment.filename.clone(),
                    content_type: attachment.content_type.clone(),
                },
            )?)
            .bind(attachment.size_bytes)
            .bind(&attachment.sha256)
            .execute(&self.pool)
            .await?;
        }
        Ok(())
    }

    pub async fn delete_message_by_provider_id(
        &self,
        account_id: Uuid,
        provider_message_id: &str,
    ) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            DELETE FROM messages
            WHERE account_id = $1 AND provider_message_id = $2
            RETURNING thread_id
            "#,
        )
        .bind(account_id)
        .bind(provider_message_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("thread_id")))
    }

    pub(super) async fn messages_for_thread(
        &self,
        account_id: Uuid,
        thread_id: Uuid,
    ) -> Result<Vec<Message>> {
        let vault = self.vault(account_id).await?;
        let rows = sqlx::query(
            r#"
            SELECT id, thread_id, provider_message_id, sealed,
                   body_ciphertext, body_sha256, body_alg,
                   body_envelope_version, received_at, unread, has_attachments
            FROM messages
            WHERE account_id = $1 AND thread_id = $2
            ORDER BY received_at ASC
            "#,
        )
        .bind(account_id)
        .bind(thread_id)
        .fetch_all(&self.pool)
        .await?;

        let mut messages = Vec::with_capacity(rows.len());
        for row in rows {
            let message_id: Uuid = row.get("id");
            let attachments = self.attachments_for_message(&vault, message_id).await?;
            let text: MessageText = vault.open(sealed::MESSAGE, row.get("sealed"))?;
            let body_ciphertext: Option<Vec<u8>> = row.get("body_ciphertext");
            let (body_text, body_html) = match body_ciphertext {
                Some(ciphertext) => {
                    let plaintext = vault.open_body(&ciphertext)?;
                    let value: serde_json::Value = serde_json::from_slice(&plaintext)?;
                    (
                        value
                            .get("text")
                            .and_then(|value| value.as_str())
                            .map(str::to_string),
                        value
                            .get("html")
                            .and_then(|value| value.as_str())
                            .map(str::to_string),
                    )
                }
                None => (None, None),
            };
            messages.push(Message {
                id: ID::from(message_id.to_string()),
                thread_id: ID::from(thread_id.to_string()),
                from: text.from.into(),
                to: text.to.into_iter().map(Into::into).collect(),
                cc: text.cc.into_iter().map(Into::into).collect(),
                subject: text.subject,
                snippet: text.snippet,
                body_text,
                body_html,
                body_sha256: row.get("body_sha256"),
                received_at: row.get("received_at"),
                unread: row.get("unread"),
                has_attachments: row.get("has_attachments"),
                attachments,
            });
        }
        Ok(messages)
    }

    /// What is needed to fetch an attachment from the provider, only when
    /// it belongs to this account.
    /// Gmail's id for one of the account's messages; nothing for another
    /// account's.
    pub async fn provider_message_id_of(
        &self,
        account_id: Uuid,
        message_id: Uuid,
    ) -> Result<Option<String>> {
        let row = sqlx::query(
            "SELECT provider_message_id FROM messages WHERE id = $1 AND account_id = $2",
        )
        .bind(message_id)
        .bind(account_id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("provider_message_id")))
    }

    pub async fn attachment_source(
        &self,
        account_id: Uuid,
        attachment_id: Uuid,
    ) -> Result<Option<AttachmentSource>> {
        let row = sqlx::query(
            r#"
            SELECT m.provider_message_id, a.sealed, a.size_bytes
            FROM attachments a
            JOIN messages m ON m.id = a.message_id
            WHERE a.id = $1 AND m.account_id = $2
            "#,
        )
        .bind(attachment_id)
        .bind(account_id)
        .fetch_optional(&self.pool)
        .await?;
        let Some(row) = row else {
            return Ok(None);
        };
        let text: FileText = self
            .vault(account_id)
            .await?
            .open(sealed::ATTACHMENT, row.get("sealed"))?;
        Ok(Some(AttachmentSource {
            provider_message_id: row.get("provider_message_id"),
            filename: text.filename,
            content_type: text.content_type,
            size_bytes: row.get("size_bytes"),
        }))
    }

    /// A message's attachments, by file name.
    pub(super) async fn attachments_for_message(
        &self,
        vault: &Vault,
        message_id: Uuid,
    ) -> Result<Vec<Attachment>> {
        let rows = sqlx::query(
            r#"
            SELECT id, sealed, size_bytes, sha256, alg, envelope_version
            FROM attachments WHERE message_id = $1
            "#,
        )
        .bind(message_id)
        .fetch_all(&self.pool)
        .await?;
        let mut attachments = Vec::with_capacity(rows.len());
        for row in &rows {
            let text: FileText = vault.open(sealed::ATTACHMENT, row.get("sealed"))?;
            attachments.push(Attachment {
                id: ID::from(row.get::<Uuid, _>("id").to_string()),
                filename: text.filename,
                content_type: text.content_type,
                size_bytes: row.get("size_bytes"),
                sha256: row.get("sha256"),
            });
        }
        attachments.sort_by(|a, b| {
            (a.filename.as_str(), a.id.as_str()).cmp(&(b.filename.as_str(), b.id.as_str()))
        });
        Ok(attachments)
    }
}

#[cfg(test)]
mod tests;
