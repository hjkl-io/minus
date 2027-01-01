//! What a message carries beside its text: attachments, inline images, unsubscribe headers.

use anyhow::{Result, anyhow};
use serde_json::Value;
use uuid::Uuid;

use crate::gmail;
use crate::gmail::{AttachmentPart, attachment_part, b64url_decode_bytes, inline_image_part};

use super::SyncService;

pub struct AttachmentFile {
    pub filename: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

impl SyncService {
    /// An attachment's content, read from Gmail when asked for. Nothing is
    /// kept on the server. `None` when the account has no such attachment.
    pub async fn attachment(
        &self,
        account_id: Uuid,
        attachment_id: Uuid,
    ) -> Result<Option<AttachmentFile>> {
        let store = &self.backend.store;
        let Some(source) = store.attachment_source(account_id, attachment_id).await? else {
            return Ok(None);
        };
        let account = store
            .account_by_id(account_id)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, &account)
            .await
            .map_err(|error| anyhow!(error))?;
        let message = gmail
            .message_get(&token, &source.provider_message_id, "full", None)
            .await
            .map_err(|error| anyhow!(error))?;
        let bytes = match attachment_part(&message, &source.filename, source.size_bytes) {
            Some(AttachmentPart::Inline(bytes)) => bytes,
            Some(AttachmentPart::Remote(id)) => {
                let value = gmail
                    .attachment_get(&token, &source.provider_message_id, &id)
                    .await
                    .map_err(|error| anyhow!(error))?;
                value
                    .get("data")
                    .and_then(Value::as_str)
                    .and_then(b64url_decode_bytes)
                    .ok_or_else(|| anyhow!("Gmail returned an attachment without content"))?
            }
            None => return Err(anyhow!("the message no longer has this attachment")),
        };
        Ok(Some(AttachmentFile {
            filename: source.filename,
            content_type: source.content_type,
            bytes,
        }))
    }

    /// A message's `List-Unsubscribe` and `List-Unsubscribe-Post` headers,
    /// either of which it may not have. `None` when the message is not
    /// this account's.
    pub async fn unsubscribe_headers(
        &self,
        account_id: Uuid,
        message_id: Uuid,
    ) -> Result<Option<(Option<String>, Option<String>)>> {
        let store = &self.backend.store;
        let Some(provider_message_id) =
            store.provider_message_id_of(account_id, message_id).await?
        else {
            return Ok(None);
        };
        let account = store
            .account_by_id(account_id)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, &account)
            .await
            .map_err(|error| anyhow!(error))?;
        let message = gmail
            .message_get(
                &token,
                &provider_message_id,
                "metadata",
                Some(vec!["List-Unsubscribe", "List-Unsubscribe-Post"]),
            )
            .await
            .map_err(|error| anyhow!(error))?;
        Ok(Some((
            gmail::header_value(&message, "List-Unsubscribe"),
            gmail::header_value(&message, "List-Unsubscribe-Post"),
        )))
    }

    /// An image a message shows in place, by the id its HTML uses for it.
    pub async fn inline_image(
        &self,
        account_id: Uuid,
        message_id: Uuid,
        content_id: &str,
    ) -> Result<Option<AttachmentFile>> {
        let store = &self.backend.store;
        let Some(provider_message_id) =
            store.provider_message_id_of(account_id, message_id).await?
        else {
            return Ok(None);
        };
        let account = store
            .account_by_id(account_id)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let gmail = self.backend.gmail()?;
        let token = gmail
            .access_token(store, &account)
            .await
            .map_err(|error| anyhow!(error))?;
        let message = gmail
            .message_get(&token, &provider_message_id, "full", None)
            .await
            .map_err(|error| anyhow!(error))?;
        let Some((content_type, part)) = inline_image_part(&message, content_id) else {
            return Ok(None);
        };
        let bytes = match part {
            AttachmentPart::Inline(bytes) => bytes,
            AttachmentPart::Remote(id) => {
                let value = gmail
                    .attachment_get(&token, &provider_message_id, &id)
                    .await
                    .map_err(|error| anyhow!(error))?;
                value
                    .get("data")
                    .and_then(Value::as_str)
                    .and_then(b64url_decode_bytes)
                    .ok_or_else(|| anyhow!("Gmail returned an image without content"))?
            }
        };
        Ok(Some(AttachmentFile {
            filename: String::new(),
            content_type,
            bytes,
        }))
    }
}
