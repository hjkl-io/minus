//! An alert only one device can read.
//!
//! A server that has no key of the app publisher's reaches a device through
//! the relay. The relay must not learn what a message says, so the text of
//! an alert is sealed here for the device it is going to: the device made a
//! key pair, kept the private half in its Keychain and gave this server the
//! public half when it registered.
//!
//! The form, which `AlertSeal.swift` in the app opens:
//!
//! ```text
//! base64url( 0x01 || ephemeral public key (32) || nonce (12) || ciphertext || tag (16) )
//! ```
//!
//! X25519 between a key made for this one alert and the device's key; the
//! shared secret through HKDF-SHA256 (salt: the ephemeral public key then
//! the device's, info: `minus alert v1`) gives the AES-256-GCM key.

use anyhow::{Result, anyhow, bail};
use base64::Engine as _;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use ring::rand::{SecureRandom, SystemRandom};
use ring::{aead, agreement, hkdf};

pub const VERSION: u8 = 1;
pub const KEY_BYTES: usize = 32;
const NONCE_BYTES: usize = 12;
const INFO: &[u8] = b"minus alert v1";

/// The device's public key as it was registered, or nothing when what was
/// given is not one.
pub fn device_key(text: &str) -> Option<[u8; KEY_BYTES]> {
    let bytes = URL_SAFE_NO_PAD.decode(text.trim()).ok()?;
    bytes.try_into().ok()
}

/// Seals `plaintext` for the holder of the private half of `device`.
pub fn seal(device: &[u8; KEY_BYTES], plaintext: &[u8]) -> Result<String> {
    let rng = SystemRandom::new();
    let ephemeral = agreement::EphemeralPrivateKey::generate(&agreement::X25519, &rng)
        .map_err(|_| anyhow!("could not make a key for the alert"))?;
    seal_with(ephemeral, device, plaintext, &rng)
}

fn seal_with(
    ephemeral: agreement::EphemeralPrivateKey,
    device: &[u8; KEY_BYTES],
    plaintext: &[u8],
    rng: &dyn SecureRandom,
) -> Result<String> {
    let public = ephemeral
        .compute_public_key()
        .map_err(|_| anyhow!("could not make a key for the alert"))?;
    let peer = agreement::UnparsedPublicKey::new(&agreement::X25519, device);
    let key = agreement::agree_ephemeral(ephemeral, &peer, |shared| {
        alert_key(shared, public.as_ref(), device)
    })
    .map_err(|_| anyhow!("the device's key is not one an alert can be sealed for"))??;

    let mut nonce = [0u8; NONCE_BYTES];
    rng.fill(&mut nonce)
        .map_err(|_| anyhow!("could not make a nonce for the alert"))?;
    let mut sealed = plaintext.to_vec();
    key.seal_in_place_append_tag(
        aead::Nonce::assume_unique_for_key(nonce),
        aead::Aad::empty(),
        &mut sealed,
    )
    .map_err(|_| anyhow!("could not seal the alert"))?;

    let mut envelope = Vec::with_capacity(1 + KEY_BYTES + NONCE_BYTES + sealed.len());
    envelope.push(VERSION);
    envelope.extend_from_slice(public.as_ref());
    envelope.extend_from_slice(&nonce);
    envelope.extend_from_slice(&sealed);
    Ok(URL_SAFE_NO_PAD.encode(envelope))
}

/// The key both ends arrive at from what X25519 gave them.
fn alert_key(shared: &[u8], ephemeral: &[u8], device: &[u8]) -> Result<aead::LessSafeKey> {
    if ephemeral.len() != KEY_BYTES {
        bail!("an X25519 public key is {KEY_BYTES} bytes");
    }
    let mut salt = Vec::with_capacity(KEY_BYTES * 2);
    salt.extend_from_slice(ephemeral);
    salt.extend_from_slice(device);
    let extracted = hkdf::Salt::new(hkdf::HKDF_SHA256, &salt).extract(shared);
    let okm = extracted
        .expand(&[INFO], &aead::AES_256_GCM)
        .map_err(|_| anyhow!("could not derive the alert's key"))?;
    Ok(aead::LessSafeKey::new(aead::UnboundKey::from(okm)))
}

#[cfg(test)]
mod tests;
