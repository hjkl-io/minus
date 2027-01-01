//! An account's Google tokens, sealed with its key.

use anyhow::{Context, Result, anyhow};
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::crypto::DEK_LEN;

use super::Store;
use super::accounts::Account;

#[derive(Debug, Clone)]
pub struct OAuthRecord {
    pub refresh_token_ciphertext: Vec<u8>,
    pub access_token_ciphertext: Option<Vec<u8>>,
    pub access_token_expires_at: Option<DateTime<Utc>>,
    pub scopes: Vec<String>,
}

impl Store {
    pub async fn account_dek(&self, account: &Account) -> Result<[u8; DEK_LEN]> {
        let wrapped = account
            .dek_wrapped
            .as_deref()
            .ok_or_else(|| anyhow!("account {} has no wrapped DEK", account.id))?;
        let dek = self.crypto.unwrap_dek(wrapped)?;
        Ok(dek)
    }

    pub async fn save_tokens(
        &self,
        account: &Account,
        refresh_token: Option<&str>,
        access_token: Option<&str>,
        access_token_expires_at: Option<DateTime<Utc>>,
        scopes: &[String],
    ) -> Result<()> {
        let dek = self.account_dek(account).await?;
        let account_key = account.id.to_string();
        let refresh_ciphertext = match refresh_token {
            Some(value) => Some(
                self.crypto
                    .seal_token(&dek, &account_key, value.as_bytes())?,
            ),
            None => None,
        };
        let access_ciphertext = match access_token {
            Some(value) => Some(
                self.crypto
                    .seal_token(&dek, &account_key, value.as_bytes())?,
            ),
            None => None,
        };

        sqlx::query(
            r#"
            INSERT INTO oauth_credentials
                (account_id, refresh_token_ciphertext, access_token_ciphertext,
                 access_token_expires_at, scopes)
            VALUES ($1, COALESCE($2, ''::bytea), $3, $4, $5)
            ON CONFLICT (account_id) DO UPDATE SET
                refresh_token_ciphertext = COALESCE($2, oauth_credentials.refresh_token_ciphertext),
                access_token_ciphertext = COALESCE($3, oauth_credentials.access_token_ciphertext),
                access_token_expires_at = COALESCE($4, oauth_credentials.access_token_expires_at),
                scopes = CASE WHEN cardinality($5) > 0 THEN $5 ELSE oauth_credentials.scopes END,
                reconnect_needed_at = CASE WHEN $2 IS NULL
                    THEN oauth_credentials.reconnect_needed_at END,
                updated_at = now()
            "#,
        )
        .bind(account.id)
        .bind(refresh_ciphertext)
        .bind(access_ciphertext)
        .bind(access_token_expires_at)
        .bind(scopes)
        .execute(&self.pool)
        .await
        .context("save oauth credentials")?;
        Ok(())
    }

    pub async fn save_access_token(
        &self,
        account: &Account,
        access_token: &str,
        expires_at: DateTime<Utc>,
    ) -> Result<()> {
        let dek = self.account_dek(account).await?;
        let ciphertext =
            self.crypto
                .seal_token(&dek, &account.id.to_string(), access_token.as_bytes())?;
        sqlx::query(
            r#"
            UPDATE oauth_credentials
            SET access_token_ciphertext = $2, access_token_expires_at = $3,
                reconnect_needed_at = NULL, updated_at = now()
            WHERE account_id = $1
            "#,
        )
        .bind(account.id)
        .bind(ciphertext)
        .bind(expires_at)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Google refused the stored sign-in. Keeps the first time it happened.
    pub async fn mark_reconnect_needed(&self, account_id: Uuid) -> Result<()> {
        sqlx::query(
            r#"
            UPDATE oauth_credentials
            SET reconnect_needed_at = COALESCE(reconnect_needed_at, now())
            WHERE account_id = $1
            "#,
        )
        .bind(account_id)
        .execute(&self.pool)
        .await
        .context("mark reconnect needed")?;
        Ok(())
    }

    /// True while the account must sign in with Google again.
    pub async fn needs_reconnect(&self, account_id: Uuid) -> Result<bool> {
        let row = sqlx::query(
            "SELECT reconnect_needed_at IS NOT NULL AS needed FROM oauth_credentials WHERE account_id = $1",
        )
        .bind(account_id)
        .fetch_optional(&self.pool)
        .await
        .context("read reconnect state")?;
        Ok(row.map(|row| row.get("needed")).unwrap_or(false))
    }

    pub async fn oauth_record(&self, account: &Account) -> Result<Option<OAuthRecord>> {
        let row = sqlx::query(
            r#"
            SELECT refresh_token_ciphertext, access_token_ciphertext,
                   access_token_expires_at, scopes
            FROM oauth_credentials WHERE account_id = $1
            "#,
        )
        .bind(account.id)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| OAuthRecord {
            refresh_token_ciphertext: row.get("refresh_token_ciphertext"),
            access_token_ciphertext: row.get("access_token_ciphertext"),
            access_token_expires_at: row.get("access_token_expires_at"),
            scopes: row.get("scopes"),
        }))
    }

    pub async fn decrypt_refresh_token(&self, account: &Account) -> Result<Option<String>> {
        let Some(record) = self.oauth_record(account).await? else {
            return Ok(None);
        };
        if record.refresh_token_ciphertext.is_empty() {
            return Ok(None);
        }
        let dek = self.account_dek(account).await?;
        let plaintext = self.crypto.open_token(
            &dek,
            &account.id.to_string(),
            &record.refresh_token_ciphertext,
        )?;
        Ok(Some(String::from_utf8(plaintext)?))
    }

    pub async fn decrypt_access_token(
        &self,
        account: &Account,
    ) -> Result<Option<(String, Option<DateTime<Utc>>)>> {
        let Some(record) = self.oauth_record(account).await? else {
            return Ok(None);
        };
        let Some(ciphertext) = record.access_token_ciphertext else {
            return Ok(None);
        };
        let dek = self.account_dek(account).await?;
        let plaintext = self
            .crypto
            .open_token(&dek, &account.id.to_string(), &ciphertext)?;
        Ok(Some((
            String::from_utf8(plaintext)?,
            record.access_token_expires_at,
        )))
    }
}
