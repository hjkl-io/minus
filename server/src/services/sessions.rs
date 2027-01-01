//! App sessions and the single-use codes a sign-in ends with.

use anyhow::{Result, anyhow};
use sha2::{Digest, Sha256};
use sqlx::Row;
use uuid::Uuid;

use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ring::rand::SecureRandom;
use ring::rand::SystemRandom;

use super::Store;

pub(super) fn random_token() -> Result<String> {
    let mut bytes = [0u8; 32];
    SecureRandom::fill(&SystemRandom::new(), &mut bytes)
        .map_err(|_| anyhow!("token randomness unavailable"))?;
    Ok(base64::Engine::encode(&URL_SAFE_NO_PAD, bytes))
}

/// RFC 7636 S256: base64url(SHA-256(verifier)) without padding.
pub(super) fn pkce_challenge(verifier: &str) -> String {
    base64::Engine::encode(&URL_SAFE_NO_PAD, Sha256::digest(verifier.as_bytes()))
}

pub fn sha256_hex(bytes: &[u8]) -> String {
    let digest = Sha256::digest(bytes);
    digest.iter().map(|byte| format!("{byte:02x}")).collect()
}

impl Store {
    /// Issue a single-use sign-in code bound to the app's PKCE challenge.
    pub async fn create_auth_code(&self, account_id: Uuid, challenge: &str) -> Result<String> {
        let code = random_token()?;
        sqlx::query("DELETE FROM auth_codes WHERE expires_at <= now()")
            .execute(&self.pool)
            .await?;
        sqlx::query(
            r#"
            INSERT INTO auth_codes (code_sha256, account_id, challenge, expires_at)
            VALUES ($1, $2, $3, now() + interval '2 minutes')
            "#,
        )
        .bind(sha256_hex(code.as_bytes()))
        .bind(account_id)
        .bind(challenge)
        .execute(&self.pool)
        .await?;
        Ok(code)
    }

    /// Consume a sign-in code. The row is deleted before the verifier is
    /// checked, so a wrong guess also burns the code.
    pub async fn redeem_auth_code(&self, code: &str, verifier: &str) -> Result<Option<Uuid>> {
        let row = sqlx::query(
            r#"
            DELETE FROM auth_codes
            WHERE code_sha256 = $1
            RETURNING account_id, challenge, expires_at > now() AS live
            "#,
        )
        .bind(sha256_hex(code.as_bytes()))
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.and_then(|row| {
            let matches = row.get::<String, _>("challenge") == pkce_challenge(verifier);
            (row.get::<bool, _>("live") && matches).then(|| row.get("account_id"))
        }))
    }

    pub async fn create_session(&self, account_id: Uuid) -> Result<String> {
        let token = random_token()?;
        let hash = sha256_hex(token.as_bytes());
        sqlx::query(
            r#"
            INSERT INTO auth_sessions (account_id, token_sha256, expires_at)
            VALUES ($1, $2, now() + interval '30 days')
            "#,
        )
        .bind(account_id)
        .bind(hash)
        .execute(&self.pool)
        .await?;
        Ok(token)
    }

    pub async fn lookup_session(&self, token: &str) -> Result<Option<Uuid>> {
        let hash = sha256_hex(token.as_bytes());
        let row = sqlx::query(
            r#"
            UPDATE auth_sessions
            SET last_used_at = now()
            WHERE token_sha256 = $1 AND revoked_at IS NULL AND expires_at > now()
            RETURNING account_id
            "#,
        )
        .bind(hash)
        .fetch_optional(&self.pool)
        .await?;
        Ok(row.map(|row| row.get("account_id")))
    }
}
