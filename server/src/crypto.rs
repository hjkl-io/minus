//! Envelope encryption for cached bodies and provider tokens.
//!
//! Design: `docs/at-rest-encryption.md`. Each account has a random 256-bit DEK
//! wrapped by the deployment master KEK. Payloads are sealed with the account
//! DEK using AES-256-GCM. The wire format is:
//!
//! ```text
//! "MNS1" | envelope_version (1) | nonce (12) | ciphertext + tag
//! ```
//!
//! Plaintext never reaches Postgres or logs.

use std::sync::Arc;

use base64::Engine as _;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
use ring::hmac;
use ring::rand::{SecureRandom, SystemRandom};
use std::fmt;
use thiserror::Error;

pub const MAGIC: &[u8; 4] = b"MNS1";
pub const ENVELOPE_VERSION: u8 = 1;
pub const NONCE_LEN: usize = 12;
pub const DEK_LEN: usize = 32;
pub const HEADER_LEN: usize = MAGIC.len() + 1 + NONCE_LEN;

/// What sealing adds to a plaintext: the envelope header and the GCM tag.
pub const SEAL_OVERHEAD: usize = HEADER_LEN + 16;

const DEK_AAD: &[u8] = b"minus.dek.v1";
const INDEX_KEY_LABEL: &[u8] = b"minus.index.v1";

#[derive(Debug, Error)]
pub enum CryptoError {
    #[error("MASTER_ENCRYPTION_KEY is not valid base64")]
    InvalidBase64,
    #[error("MASTER_ENCRYPTION_KEY must decode to exactly 32 bytes")]
    InvalidKeyLength,
    #[error("ciphertext is truncated or has an unknown envelope")]
    MalformedCiphertext,
    #[error("ciphertext authentication failed")]
    AuthenticationFailed,
    #[error("cryptographic randomness is unavailable")]
    RandomnessUnavailable,
    #[error("the master key is not configured")]
    KeyNotConfigured,
}

/// A deployment master key plus the version label recorded with wrapped DEKs.
#[derive(Clone)]
pub struct EnvelopeCrypto {
    key: Arc<LessSafeKey>,
    key_id: String,
    state_key: Arc<hmac::Key>,
    index_key: Arc<hmac::Key>,
}

impl fmt::Debug for EnvelopeCrypto {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("EnvelopeCrypto")
            .field("key_id", &self.key_id)
            .finish_non_exhaustive()
    }
}

impl EnvelopeCrypto {
    /// Parse `MASTER_ENCRYPTION_KEY` (base64, 32 bytes) and its version label.
    pub fn from_base64(value: &str, key_id: impl Into<String>) -> Result<Self, CryptoError> {
        let raw = STANDARD
            .decode(value.trim())
            .or_else(|_| URL_SAFE_NO_PAD.decode(value.trim()))
            .map_err(|_| CryptoError::InvalidBase64)?;
        let key: [u8; DEK_LEN] = raw.try_into().map_err(|_| CryptoError::InvalidKeyLength)?;
        Ok(Self::from_key(key, key_id))
    }

    pub fn from_key(key: [u8; DEK_LEN], key_id: impl Into<String>) -> Self {
        let unbound =
            UnboundKey::new(&AES_256_GCM, &key).expect("AES-256-GCM accepts 32-byte keys");
        let state_key = hmac::Key::new(hmac::HMAC_SHA256, &key);
        // A key of its own for the address index, so an index value says
        // nothing about a signed state and the other way round.
        let index_key = hmac::Key::new(
            hmac::HMAC_SHA256,
            hmac::sign(&state_key, INDEX_KEY_LABEL).as_ref(),
        );
        Self {
            key: Arc::new(LessSafeKey::new(unbound)),
            key_id: key_id.into(),
            state_key: Arc::new(state_key),
            index_key: Arc::new(index_key),
        }
    }

    pub fn key_id(&self) -> &str {
        &self.key_id
    }

    /// Generate a fresh account data key and wrap it with the master KEK.
    pub fn create_account_dek(&self) -> Result<([u8; DEK_LEN], Vec<u8>), CryptoError> {
        let mut dek = [0u8; DEK_LEN];
        SystemRandom::new()
            .fill(&mut dek)
            .map_err(|_| CryptoError::RandomnessUnavailable)?;
        let wrapped = self.seal_raw(&dek, DEK_AAD)?;
        Ok((dek, wrapped))
    }

    pub fn wrap_dek(&self, dek: &[u8; DEK_LEN]) -> Result<Vec<u8>, CryptoError> {
        self.seal_raw(dek, DEK_AAD)
    }

    pub fn unwrap_dek(&self, wrapped: &[u8]) -> Result<[u8; DEK_LEN], CryptoError> {
        let plaintext = Self::open_with_key(&self.key, wrapped, DEK_AAD)?;
        plaintext
            .as_slice()
            .try_into()
            .map_err(|_| CryptoError::MalformedCiphertext)
    }

    pub fn seal_body(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.seal_with(dek, plaintext, body_aad(account_id).as_bytes())
    }

    pub fn open_body(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        ciphertext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.open_with(dek, ciphertext, body_aad(account_id).as_bytes())
    }

    pub fn seal_token(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.seal_with(dek, plaintext, token_aad(account_id).as_bytes())
    }

    pub fn open_token(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        ciphertext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.open_with(dek, ciphertext, token_aad(account_id).as_bytes())
    }

    /// Seals what a row says about mail: a subject, the people, a file's
    /// name. `kind` names the column, so one row's words never open as
    /// another's.
    pub fn seal_text(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        kind: &str,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.seal_with(dek, plaintext, text_aad(kind, account_id).as_bytes())
    }

    pub fn open_text(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        kind: &str,
        ciphertext: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        self.open_with(dek, ciphertext, text_aad(kind, account_id).as_bytes())
    }

    /// The key an account's content hashes are made with. Without it a
    /// stored hash cannot be compared with the hash of a guessed text.
    pub fn hash_key(&self, dek: &[u8; DEK_LEN], account_id: &str) -> hmac::Key {
        let from_dek = hmac::Key::new(hmac::HMAC_SHA256, dek);
        let label = format!("minus.hash.v1:{account_id}");
        hmac::Key::new(
            hmac::HMAC_SHA256,
            hmac::sign(&from_dek, label.as_bytes()).as_ref(),
        )
    }

    /// What an account is found by: a keyed hash of its address, the same
    /// whatever the address's case. The address itself is stored sealed.
    pub fn address_index(&self, address: &str) -> String {
        let address = address.trim().to_lowercase();
        hex(hmac::sign(&self.index_key, address.as_bytes()).as_ref())
    }

    /// Seals a file in the buffer it arrived in, so a large one is never
    /// held twice; a buffer with `SEAL_OVERHEAD` to spare is not moved. The
    /// envelope is the one bodies use, under associated data of its own.
    pub fn seal_attachment(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        mut content: Vec<u8>,
    ) -> Result<Vec<u8>, CryptoError> {
        let key = UnboundKey::new(&AES_256_GCM, dek).map_err(|_| CryptoError::InvalidKeyLength)?;
        let key = LessSafeKey::new(key);
        let mut nonce_bytes = [0u8; NONCE_LEN];
        SystemRandom::new()
            .fill(&mut nonce_bytes)
            .map_err(|_| CryptoError::RandomnessUnavailable)?;
        let nonce = Nonce::assume_unique_for_key(nonce_bytes);

        let aad = attachment_aad(account_id);
        let tag = key
            .seal_in_place_separate_tag(nonce, Aad::from(aad.as_bytes()), &mut content)
            .map_err(|_| CryptoError::AuthenticationFailed)?;

        let length = content.len();
        content.reserve_exact(SEAL_OVERHEAD);
        content.resize(length + HEADER_LEN, 0);
        content.copy_within(..length, HEADER_LEN);
        content[..MAGIC.len()].copy_from_slice(MAGIC);
        content[MAGIC.len()] = ENVELOPE_VERSION;
        content[MAGIC.len() + 1..HEADER_LEN].copy_from_slice(&nonce_bytes);
        content.extend_from_slice(tag.as_ref());
        Ok(content)
    }

    /// Opens a sealed file in its own buffer.
    pub fn open_attachment(
        &self,
        dek: &[u8; DEK_LEN],
        account_id: &str,
        mut sealed: Vec<u8>,
    ) -> Result<Vec<u8>, CryptoError> {
        if sealed.len() < SEAL_OVERHEAD
            || &sealed[..MAGIC.len()] != MAGIC
            || sealed[MAGIC.len()] != ENVELOPE_VERSION
        {
            return Err(CryptoError::MalformedCiphertext);
        }
        let nonce_bytes: [u8; NONCE_LEN] = sealed[MAGIC.len() + 1..HEADER_LEN]
            .try_into()
            .map_err(|_| CryptoError::MalformedCiphertext)?;
        let nonce = Nonce::assume_unique_for_key(nonce_bytes);
        let key = UnboundKey::new(&AES_256_GCM, dek).map_err(|_| CryptoError::InvalidKeyLength)?;
        let key = LessSafeKey::new(key);

        let aad = attachment_aad(account_id);
        let length = key
            .open_within(nonce, Aad::from(aad.as_bytes()), &mut sealed, HEADER_LEN..)
            .map_err(|_| CryptoError::AuthenticationFailed)?
            .len();
        sealed.truncate(length);
        Ok(sealed)
    }

    /// Sign a short-lived OAuth state value (CSRF protection).
    pub fn sign_state(&self, nonce: &str, issued_at_unix: i64) -> String {
        let message = format!("{nonce}:{issued_at_unix}");
        let tag = hmac::sign(&self.state_key, message.as_bytes());
        let payload = format!(
            "{nonce}.{issued_at_unix}.{}",
            URL_SAFE_NO_PAD.encode(tag.as_ref())
        );
        URL_SAFE_NO_PAD.encode(payload)
    }

    /// Verify a state value and return the nonce. `max_age_seconds` bounds replay.
    pub fn verify_state(&self, state: &str, max_age_seconds: i64) -> Option<String> {
        let decoded = URL_SAFE_NO_PAD.decode(state).ok()?;
        let decoded = String::from_utf8(decoded).ok()?;
        let mut parts = decoded.split('.');
        let nonce = parts.next()?.to_string();
        let issued_at: i64 = parts.next()?.parse().ok()?;
        let tag = URL_SAFE_NO_PAD.decode(parts.next()?).ok()?;
        if parts.next().is_some() {
            return None;
        }
        let now = chrono::Utc::now().timestamp();
        if issued_at > now + 60 || now - issued_at > max_age_seconds {
            return None;
        }
        let message = format!("{nonce}:{issued_at}");
        hmac::verify(&self.state_key, message.as_bytes(), &tag).ok()?;
        Some(nonce)
    }

    fn seal_raw(&self, plaintext: &[u8], aad: &[u8]) -> Result<Vec<u8>, CryptoError> {
        let mut nonce_bytes = [0u8; NONCE_LEN];
        SystemRandom::new()
            .fill(&mut nonce_bytes)
            .map_err(|_| CryptoError::RandomnessUnavailable)?;
        let nonce = Nonce::assume_unique_for_key(nonce_bytes);

        let mut sealed = plaintext.to_vec();
        self.key
            .seal_in_place_append_tag(nonce, Aad::from(aad), &mut sealed)
            .map_err(|_| CryptoError::AuthenticationFailed)?;

        let mut output = Vec::with_capacity(HEADER_LEN + sealed.len());
        output.extend_from_slice(MAGIC);
        output.push(ENVELOPE_VERSION);
        output.extend_from_slice(&nonce_bytes);
        output.extend_from_slice(&sealed);
        Ok(output)
    }

    fn seal_with(
        &self,
        dek: &[u8; DEK_LEN],
        plaintext: &[u8],
        aad: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        let key = UnboundKey::new(&AES_256_GCM, dek).map_err(|_| CryptoError::InvalidKeyLength)?;
        let key = LessSafeKey::new(key);
        let mut nonce_bytes = [0u8; NONCE_LEN];
        SystemRandom::new()
            .fill(&mut nonce_bytes)
            .map_err(|_| CryptoError::RandomnessUnavailable)?;
        let nonce = Nonce::assume_unique_for_key(nonce_bytes);

        let mut sealed = plaintext.to_vec();
        key.seal_in_place_append_tag(nonce, Aad::from(aad), &mut sealed)
            .map_err(|_| CryptoError::AuthenticationFailed)?;

        let mut output = Vec::with_capacity(HEADER_LEN + sealed.len());
        output.extend_from_slice(MAGIC);
        output.push(ENVELOPE_VERSION);
        output.extend_from_slice(&nonce_bytes);
        output.extend_from_slice(&sealed);
        Ok(output)
    }

    fn open_with(
        &self,
        dek: &[u8; DEK_LEN],
        ciphertext: &[u8],
        aad: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        let key = UnboundKey::new(&AES_256_GCM, dek).map_err(|_| CryptoError::InvalidKeyLength)?;
        let key = LessSafeKey::new(key);
        Self::open_with_key(&key, ciphertext, aad)
    }

    fn open_with_key(
        key: &LessSafeKey,
        ciphertext: &[u8],
        aad: &[u8],
    ) -> Result<Vec<u8>, CryptoError> {
        if ciphertext.len() < HEADER_LEN + 16 {
            return Err(CryptoError::MalformedCiphertext);
        }
        if &ciphertext[..MAGIC.len()] != MAGIC {
            return Err(CryptoError::MalformedCiphertext);
        }
        if ciphertext[MAGIC.len()] != ENVELOPE_VERSION {
            return Err(CryptoError::MalformedCiphertext);
        }
        let nonce_bytes: [u8; NONCE_LEN] = ciphertext[MAGIC.len() + 1..HEADER_LEN]
            .try_into()
            .map_err(|_| CryptoError::MalformedCiphertext)?;
        let nonce = Nonce::assume_unique_for_key(nonce_bytes);
        let mut buffer = ciphertext[HEADER_LEN..].to_vec();
        let plaintext = key
            .open_in_place(nonce, Aad::from(aad), &mut buffer)
            .map_err(|_| CryptoError::AuthenticationFailed)?;
        Ok(plaintext.to_vec())
    }
}

fn body_aad(account_id: &str) -> String {
    format!("minus.body.v1:{account_id}")
}

fn token_aad(account_id: &str) -> String {
    format!("minus.token.v1:{account_id}")
}

fn attachment_aad(account_id: &str) -> String {
    format!("minus.attachment.v1:{account_id}")
}

fn text_aad(kind: &str, account_id: &str) -> String {
    format!("minus.text.v1:{kind}:{account_id}")
}

/// A keyed hash of `bytes`, as lowercase hex.
pub fn keyed_hash(key: &hmac::Key, bytes: &[u8]) -> String {
    hex(hmac::sign(key, bytes).as_ref())
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|byte| format!("{byte:02x}")).collect()
}

#[cfg(test)]
mod tests;
