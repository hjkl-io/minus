//! Sealing what the rows say with an account's key.

use std::collections::HashMap;

use anyhow::{Result, anyhow};
use serde::Serialize;
use sqlx::Row;
use uuid::Uuid;

use crate::crypto::{DEK_LEN, EnvelopeCrypto, keyed_hash};
use ring::hmac::Key;
use serde::de::DeserializeOwned;
use std::collections::hash_map::Entry;

use super::Store;
use super::accounts::Account;

/// The sealed columns. Each name is bound into what the column holds, so
/// one column's content never opens as another's.
pub(super) mod sealed {
    pub const ACCOUNT_EMAIL: &str = "accounts.email";
    pub const ACCOUNT_SEND_AS: &str = "accounts.send_as";
    pub const ACCOUNT_PICTURE: &str = "accounts.picture";
    pub const THREAD: &str = "threads.sealed";
    pub const THREAD_PEOPLE: &str = "threads.people";
    pub const MESSAGE: &str = "messages.sealed";
    pub const LABEL: &str = "labels.sealed";
    pub const ATTACHMENT: &str = "attachments.sealed";
    pub const UPLOAD: &str = "outbound_attachment_uploads.sealed";
    pub const QUEUE: &str = "outbound_queue.sealed";
}

/// One account's key: seals and opens what its rows say, and makes its
/// content hashes.
pub(super) struct Vault {
    pub(super) crypto: EnvelopeCrypto,
    pub(super) dek: [u8; DEK_LEN],
    pub(super) account: String,
    pub(super) hash_key: Key,
}

impl Vault {
    pub(super) fn new(crypto: &EnvelopeCrypto, dek: [u8; DEK_LEN], account_id: Uuid) -> Self {
        let account = account_id.to_string();
        Self {
            hash_key: crypto.hash_key(&dek, &account),
            crypto: crypto.clone(),
            dek,
            account,
        }
    }

    pub(super) fn seal<T: Serialize + ?Sized>(&self, kind: &str, value: &T) -> Result<Vec<u8>> {
        let plain = serde_json::to_vec(value)?;
        Ok(self
            .crypto
            .seal_text(&self.dek, &self.account, kind, &plain)?)
    }

    /// A column that holds nothing opens as nothing: an empty subject, no
    /// people.
    pub(super) fn open<T: DeserializeOwned + Default>(
        &self,
        kind: &str,
        sealed: Option<Vec<u8>>,
    ) -> Result<T> {
        let Some(sealed) = sealed else {
            return Ok(T::default());
        };
        let plain = self
            .crypto
            .open_text(&self.dek, &self.account, kind, &sealed)?;
        Ok(serde_json::from_slice(&plain)?)
    }

    pub(super) fn seal_body(&self, plaintext: &[u8]) -> Result<Vec<u8>> {
        Ok(self.crypto.seal_body(&self.dek, &self.account, plaintext)?)
    }

    pub(super) fn open_body(&self, ciphertext: &[u8]) -> Result<Vec<u8>> {
        Ok(self
            .crypto
            .open_body(&self.dek, &self.account, ciphertext)?)
    }

    /// The hash kept beside sealed content. It is keyed, so a row cannot
    /// be used to test a guess at what the content is.
    pub(super) fn hash(&self, bytes: &[u8]) -> String {
        keyed_hash(&self.hash_key, bytes)
    }
}

impl Store {
    pub(super) fn vault_of(&self, account: &Account) -> Result<Vault> {
        let wrapped = account
            .dek_wrapped
            .as_deref()
            .ok_or_else(|| anyhow!("account {} has no wrapped DEK", account.id))?;
        Ok(Vault::new(
            &self.crypto,
            self.crypto.unwrap_dek(wrapped)?,
            account.id,
        ))
    }

    pub(super) async fn vault(&self, account_id: Uuid) -> Result<Vault> {
        let row = sqlx::query("SELECT dek_wrapped FROM accounts WHERE id = $1")
            .bind(account_id)
            .fetch_optional(&self.pool)
            .await?
            .ok_or_else(|| anyhow!("unknown account {account_id}"))?;
        let wrapped: Option<Vec<u8>> = row.get("dek_wrapped");
        let wrapped = wrapped.ok_or_else(|| anyhow!("account {account_id} has no wrapped DEK"))?;
        Ok(Vault::new(
            &self.crypto,
            self.crypto.unwrap_dek(&wrapped)?,
            account_id,
        ))
    }

    pub(super) async fn vault_in<'a>(
        &self,
        vaults: &'a mut HashMap<Uuid, Vault>,
        account_id: Uuid,
    ) -> Result<&'a Vault> {
        if let Entry::Vacant(entry) = vaults.entry(account_id) {
            entry.insert(self.vault(account_id).await?);
        }
        Ok(&vaults[&account_id])
    }
}
