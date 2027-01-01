use super::*;

fn crypto() -> EnvelopeCrypto {
    EnvelopeCrypto::from_key([7u8; DEK_LEN], "kek-test")
}

#[test]
fn base64_key_parses_and_rejects_bad_input() {
    let encoded = STANDARD.encode([9u8; DEK_LEN]);
    let parsed = EnvelopeCrypto::from_base64(&encoded, "kek-1").expect("valid key");
    assert_eq!(parsed.key_id(), "kek-1");
    assert!(matches!(
        EnvelopeCrypto::from_base64("not-base64!!", "kek-1"),
        Err(CryptoError::InvalidBase64)
    ));
    assert!(matches!(
        EnvelopeCrypto::from_base64(&STANDARD.encode([1u8; 16]), "kek-1"),
        Err(CryptoError::InvalidKeyLength)
    ));
}

#[test]
fn dek_wrap_round_trips() {
    let crypto = crypto();
    let (dek, wrapped) = crypto.create_account_dek().expect("generate dek");
    assert_eq!(crypto.unwrap_dek(&wrapped).expect("unwrap"), dek);
}

#[test]
fn body_round_trips_and_is_account_bound() {
    let crypto = crypto();
    let (dek, _) = crypto.create_account_dek().expect("generate dek");
    let ciphertext = crypto
        .seal_body(&dek, "account-a", b"top secret")
        .expect("seal");
    assert_ne!(&ciphertext[HEADER_LEN..], b"top secret");
    assert_eq!(
        crypto
            .open_body(&dek, "account-a", &ciphertext)
            .expect("open"),
        b"top secret"
    );
    assert!(matches!(
        crypto.open_body(&dek, "account-b", &ciphertext),
        Err(CryptoError::AuthenticationFailed)
    ));
}

#[test]
fn attachment_round_trips_in_the_body_envelope_and_is_account_bound() {
    let crypto = crypto();
    let (dek, _) = crypto.create_account_dek().expect("generate dek");
    let content = b"%PDF-1.7 quarterly figures".to_vec();
    let sealed = crypto
        .seal_attachment(&dek, "account-a", content.clone())
        .expect("seal");
    assert_eq!(sealed.len(), content.len() + SEAL_OVERHEAD);
    assert_eq!(&sealed[..MAGIC.len()], MAGIC);
    assert_eq!(sealed[MAGIC.len()], ENVELOPE_VERSION);
    assert!(
        !sealed
            .windows(content.len())
            .any(|window| window == content)
    );
    assert_eq!(
        crypto
            .open_attachment(&dek, "account-a", sealed.clone())
            .expect("open"),
        content
    );
    assert!(matches!(
        crypto.open_attachment(&dek, "account-b", sealed.clone()),
        Err(CryptoError::AuthenticationFailed)
    ));
    // A file is not a body: neither opens as the other.
    assert!(matches!(
        crypto.open_body(&dek, "account-a", &sealed),
        Err(CryptoError::AuthenticationFailed)
    ));
    let mut tampered = sealed;
    tampered[HEADER_LEN] ^= 0xff;
    assert!(matches!(
        crypto.open_attachment(&dek, "account-a", tampered),
        Err(CryptoError::AuthenticationFailed)
    ));
    assert!(matches!(
        crypto.open_attachment(&dek, "account-a", b"MNS1".to_vec()),
        Err(CryptoError::MalformedCiphertext)
    ));

    let empty = crypto
        .seal_attachment(&dek, "account-a", Vec::new())
        .expect("seal empty");
    assert_eq!(
        crypto
            .open_attachment(&dek, "account-a", empty)
            .expect("open empty"),
        Vec::<u8>::new()
    );
}

#[test]
fn text_is_bound_to_its_account_and_its_column() {
    let crypto = crypto();
    let (dek, _) = crypto.create_account_dek().expect("generate dek");
    let sealed = crypto
        .seal_text(&dek, "account-a", "threads.sealed", b"Lunch on Friday")
        .expect("seal");
    assert!(!sealed.windows(5).any(|window| window == b"Lunch"));
    assert_eq!(
        crypto
            .open_text(&dek, "account-a", "threads.sealed", &sealed)
            .expect("open"),
        b"Lunch on Friday"
    );
    assert!(matches!(
        crypto.open_text(&dek, "account-b", "threads.sealed", &sealed),
        Err(CryptoError::AuthenticationFailed)
    ));
    assert!(matches!(
        crypto.open_text(&dek, "account-a", "messages.sealed", &sealed),
        Err(CryptoError::AuthenticationFailed)
    ));
    assert!(matches!(
        crypto.open_body(&dek, "account-a", &sealed),
        Err(CryptoError::AuthenticationFailed)
    ));
}

#[test]
fn a_content_hash_needs_the_account_key() {
    let crypto = crypto();
    let (first, _) = crypto.create_account_dek().expect("generate dek");
    let (second, _) = crypto.create_account_dek().expect("generate dek");
    let hash = keyed_hash(&crypto.hash_key(&first, "account-a"), b"hello");
    assert_eq!(hash.len(), 64);
    assert_eq!(
        hash,
        keyed_hash(&crypto.hash_key(&first, "account-a"), b"hello")
    );
    assert_ne!(
        hash,
        keyed_hash(&crypto.hash_key(&second, "account-a"), b"hello")
    );
    assert_ne!(
        hash,
        keyed_hash(&crypto.hash_key(&first, "account-b"), b"hello")
    );
    // The plain SHA-256 of "hello".
    assert_ne!(
        hash,
        "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
    );
}

#[test]
fn an_address_index_ignores_case_and_needs_the_master_key() {
    let crypto = crypto();
    let index = crypto.address_index("Me@Example.com ");
    assert_eq!(index, crypto.address_index("me@example.com"));
    assert_ne!(index, crypto.address_index("you@example.com"));
    assert!(!index.contains("example"));
    let other = EnvelopeCrypto::from_key([8u8; DEK_LEN], "kek-other");
    assert_ne!(index, other.address_index("me@example.com"));
}

#[test]
fn tampering_is_rejected() {
    let crypto = crypto();
    let (dek, _) = crypto.create_account_dek().expect("generate dek");
    let mut ciphertext = crypto
        .seal_token(&dek, "account-a", b"refresh")
        .expect("seal");
    let last = ciphertext.len() - 1;
    ciphertext[last] ^= 0xff;
    assert!(matches!(
        crypto.open_token(&dek, "account-a", &ciphertext),
        Err(CryptoError::AuthenticationFailed)
    ));
}

#[test]
fn wrong_master_key_cannot_unwrap_dek() {
    let first = EnvelopeCrypto::from_key([1u8; DEK_LEN], "kek-1");
    let second = EnvelopeCrypto::from_key([2u8; DEK_LEN], "kek-2");
    let (_, wrapped) = first.create_account_dek().expect("generate dek");
    assert!(matches!(
        second.unwrap_dek(&wrapped),
        Err(CryptoError::AuthenticationFailed)
    ));
}

#[test]
fn oauth_state_round_trips_and_expires() {
    let crypto = crypto();
    let now = chrono::Utc::now().timestamp();
    let state = crypto.sign_state("nonce-123", now);
    assert_eq!(
        crypto.verify_state(&state, 600).as_deref(),
        Some("nonce-123")
    );
    let old = crypto.sign_state("nonce-123", now - 10);
    assert!(crypto.verify_state(&old, 1).is_none());
    assert!(crypto.verify_state(&format!("{state}x"), 600).is_none());
}
