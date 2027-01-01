//! Accounts: finding one by its address, its send-as addresses and its picture.

use anyhow::{Context, Result, anyhow};
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use sqlx::postgres::PgRow;

use super::Store;
use super::sealing::{Vault, sealed};

#[derive(Debug, Clone)]
pub struct Account {
    pub id: Uuid,
    pub email: String,
    pub provider_account_id: String,
    pub dek_wrapped: Option<Vec<u8>>,
    pub dek_key_id: Option<String>,
    pub dek_version: i32,
}

/// One address the account may send from.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct SendAs {
    pub email: String,
    pub name: Option<String>,
    pub is_default: bool,
    /// The address's Gmail signature as plain text. Rows stored before
    /// signatures were read have none.
    #[serde(default)]
    pub signature: Option<String>,
}

impl Store {
    /// The account for an address, made when there is none.
    /// `provider_account_id` is what the provider knows the account by,
    /// which for Gmail is the address; only a keyed hash of it is stored.
    pub async fn upsert_account(&self, email: &str, provider_account_id: &str) -> Result<Account> {
        if let Some(existing) = self.account_by_provider_id(provider_account_id).await? {
            if existing.email != email {
                let sealed = self
                    .vault_of(&existing)?
                    .seal(sealed::ACCOUNT_EMAIL, email)?;
                sqlx::query(
                    "UPDATE accounts SET email_sealed = $2, updated_at = now() WHERE id = $1",
                )
                .bind(existing.id)
                .bind(sealed)
                .execute(&self.pool)
                .await?;
            }
            return self
                .account_by_id(existing.id)
                .await?
                .ok_or_else(|| anyhow!("account disappeared after update"));
        }

        let (dek, wrapped) = self.crypto.create_account_dek()?;
        let id = Uuid::new_v4();
        let email_sealed = Vault::new(&self.crypto, dek, id).seal(sealed::ACCOUNT_EMAIL, email)?;
        sqlx::query(
            r#"
            INSERT INTO accounts
                (id, provider, provider_account_id, email_sealed,
                 dek_wrapped, dek_key_id, dek_version)
            VALUES ($1, 'gmail', $2, $3, $4, $5, 1)
            "#,
        )
        .bind(id)
        .bind(self.crypto.address_index(provider_account_id))
        .bind(email_sealed)
        .bind(&wrapped)
        .bind(self.crypto.key_id())
        .execute(&self.pool)
        .await
        .context("insert account")?;

        // Verify the wrap immediately: a misconfigured key must fail at signup,
        // not on the first cached body.
        let round_trip = self.crypto.unwrap_dek(&wrapped)?;
        debug_assert_eq!(round_trip, dek);

        self.account_by_id(id)
            .await?
            .ok_or_else(|| anyhow!("account missing after insert"))
    }

    pub async fn account_by_id(&self, id: Uuid) -> Result<Option<Account>> {
        let row = sqlx::query(
            r#"
            SELECT id, email_sealed, provider_account_id, dek_wrapped, dek_key_id, dek_version
            FROM accounts WHERE id = $1
            "#,
        )
        .bind(id)
        .fetch_optional(&self.pool)
        .await?;
        row.map(|row| self.account_from_row(&row)).transpose()
    }

    pub async fn account_by_provider_id(
        &self,
        provider_account_id: &str,
    ) -> Result<Option<Account>> {
        let row = sqlx::query(
            r#"
            SELECT id, email_sealed, provider_account_id, dek_wrapped, dek_key_id, dek_version
            FROM accounts WHERE provider = 'gmail' AND provider_account_id = $1
            "#,
        )
        .bind(self.crypto.address_index(provider_account_id))
        .fetch_optional(&self.pool)
        .await?;
        row.map(|row| self.account_from_row(&row)).transpose()
    }

    /// The account with this address, whatever its case.
    pub async fn account_by_email(&self, email: &str) -> Result<Option<Account>> {
        self.account_by_provider_id(email).await
    }

    pub(super) fn account_from_row(&self, row: &PgRow) -> Result<Account> {
        let mut account = Account {
            id: row.get("id"),
            email: String::new(),
            provider_account_id: row.get("provider_account_id"),
            dek_wrapped: row.get("dek_wrapped"),
            dek_key_id: row.get("dek_key_id"),
            dek_version: row.get("dek_version"),
        };
        if let Some(sealed) = row.get::<Option<Vec<u8>>, _>("email_sealed") {
            account.email = self
                .vault_of(&account)?
                .open(sealed::ACCOUNT_EMAIL, Some(sealed))?;
        }
        Ok(account)
    }

    /// Every Gmail account, oldest first.
    pub async fn gmail_accounts(&self) -> Result<Vec<Account>> {
        let rows = sqlx::query(
            r#"
            SELECT id, email_sealed, provider_account_id, dek_wrapped, dek_key_id, dek_version
            FROM accounts
            WHERE provider = 'gmail'
            ORDER BY created_at, id
            "#,
        )
        .fetch_all(&self.pool)
        .await?;
        rows.iter().map(|row| self.account_from_row(row)).collect()
    }

    /// Erases an account and everything kept for it: its mail, labels,
    /// sign-in, sessions, devices and queued messages go with the row.
    pub async fn delete_account(&self, account_id: Uuid) -> Result<()> {
        sqlx::query("DELETE FROM accounts WHERE id = $1")
            .bind(account_id)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn accounts_due_for_watch(
        &self,
        rearm_before: DateTime<Utc>,
    ) -> Result<Vec<Account>> {
        let rows = sqlx::query(
            r#"
            SELECT a.id, a.email_sealed, a.provider_account_id, a.dek_wrapped, a.dek_key_id,
                   a.dek_version
            FROM accounts a
            LEFT JOIN sync_cursors s ON s.account_id = a.id
            WHERE a.provider = 'gmail'
              AND (s.watch_expires_at IS NULL OR s.watch_expires_at < $1)
            ORDER BY s.watch_expires_at NULLS FIRST
            "#,
        )
        .bind(rearm_before)
        .fetch_all(&self.pool)
        .await?;
        rows.iter().map(|row| self.account_from_row(row)).collect()
    }

    /// Replaces the account's send-as addresses.
    pub async fn set_send_as(&self, account_id: Uuid, addresses: &[SendAs]) -> Result<()> {
        let sealed = self
            .vault(account_id)
            .await?
            .seal(sealed::ACCOUNT_SEND_AS, addresses)?;
        sqlx::query("UPDATE accounts SET send_as_sealed = $2 WHERE id = $1")
            .bind(account_id)
            .bind(sealed)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn send_as(&self, account_id: Uuid) -> Result<Vec<SendAs>> {
        let row = sqlx::query("SELECT send_as_sealed, dek_wrapped FROM accounts WHERE id = $1")
            .bind(account_id)
            .fetch_optional(&self.pool)
            .await?;
        let Some(row) = row else {
            return Ok(Vec::new());
        };
        let Some(sealed) = row.get::<Option<Vec<u8>>, _>("send_as_sealed") else {
            return Ok(Vec::new());
        };
        self.vault(account_id)
            .await?
            .open(sealed::ACCOUNT_SEND_AS, Some(sealed))
    }

    /// Keeps where the account's picture is, or forgets it.
    pub async fn set_account_picture(&self, account_id: Uuid, picture: Option<&str>) -> Result<()> {
        let sealed = match picture {
            Some(picture) => Some(
                self.vault(account_id)
                    .await?
                    .seal(sealed::ACCOUNT_PICTURE, picture)?,
            ),
            None => None,
        };
        sqlx::query("UPDATE accounts SET picture_sealed = $2, updated_at = now() WHERE id = $1")
            .bind(account_id)
            .bind(sealed)
            .execute(&self.pool)
            .await?;
        Ok(())
    }

    pub async fn account_picture(&self, account_id: Uuid) -> Result<Option<String>> {
        let row = sqlx::query("SELECT picture_sealed FROM accounts WHERE id = $1")
            .bind(account_id)
            .fetch_optional(&self.pool)
            .await?;
        let Some(sealed) = row.and_then(|row| row.get::<Option<Vec<u8>>, _>("picture_sealed"))
        else {
            return Ok(None);
        };
        let picture: String = self
            .vault(account_id)
            .await?
            .open(sealed::ACCOUNT_PICTURE, Some(sealed))?;
        Ok(Some(picture))
    }

    pub async fn viewer(&self, account_id: Uuid) -> Result<Option<(String, String)>> {
        let Some(account) = self.account_by_id(account_id).await? else {
            return Ok(None);
        };
        let history_id = self
            .sync_cursor(account_id)
            .await?
            .and_then(|cursor| cursor.history_id)
            .unwrap_or_else(|| "0".to_string());
        Ok(Some((account.email, history_id)))
    }
}
