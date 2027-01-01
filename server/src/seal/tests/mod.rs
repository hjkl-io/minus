use super::*;

/// What the device does, with a key pair made here to stand for it.
fn open(device: agreement::EphemeralPrivateKey, sealed: &str) -> Result<Vec<u8>> {
    let envelope = URL_SAFE_NO_PAD.decode(sealed)?;
    assert_eq!(envelope[0], VERSION);
    let ephemeral = &envelope[1..1 + KEY_BYTES];
    let nonce: [u8; NONCE_BYTES] =
        envelope[1 + KEY_BYTES..1 + KEY_BYTES + NONCE_BYTES].try_into()?;
    let public = device.compute_public_key().expect("public key");
    let peer = agreement::UnparsedPublicKey::new(&agreement::X25519, ephemeral);
    let key = agreement::agree_ephemeral(device, &peer, |shared| {
        alert_key(shared, ephemeral, public.as_ref())
    })
    .map_err(|_| anyhow!("agreement failed"))??;
    let mut text = envelope[1 + KEY_BYTES + NONCE_BYTES..].to_vec();
    let opened = key
        .open_in_place(
            aead::Nonce::assume_unique_for_key(nonce),
            aead::Aad::empty(),
            &mut text,
        )
        .map_err(|_| anyhow!("the alert did not open"))?;
    Ok(opened.to_vec())
}

fn device() -> (agreement::EphemeralPrivateKey, [u8; KEY_BYTES]) {
    let private =
        agreement::EphemeralPrivateKey::generate(&agreement::X25519, &SystemRandom::new())
            .expect("device key");
    let public: [u8; KEY_BYTES] = private
        .compute_public_key()
        .expect("public key")
        .as_ref()
        .try_into()
        .expect("32 bytes");
    (private, public)
}

#[test]
fn the_device_reads_what_was_sealed_for_it() {
    let (private, public) = device();
    let sealed = seal(&public, "Launch review: Tuesday 10:00 ✓".as_bytes()).expect("sealed");
    assert_eq!(
        open(private, &sealed).expect("opened"),
        "Launch review: Tuesday 10:00 ✓".as_bytes()
    );
}

#[test]
fn another_device_cannot_read_it_and_no_two_alerts_look_alike() {
    let (_, public) = device();
    let (other, _) = device();
    let first = seal(&public, b"the same words").expect("sealed");
    let second = seal(&public, b"the same words").expect("sealed");
    assert_ne!(first, second);
    assert!(!first.contains("the same words"));
    assert!(open(other, &first).is_err());
}

#[test]
fn a_changed_alert_does_not_open() {
    let (private, public) = device();
    let sealed = seal(&public, b"pay 10").expect("sealed");
    let mut envelope = URL_SAFE_NO_PAD.decode(&sealed).expect("base64");
    let last = envelope.len() - 20;
    envelope[last] ^= 1;
    assert!(open(private, &URL_SAFE_NO_PAD.encode(envelope)).is_err());
}

#[test]
fn only_a_32_byte_key_is_a_device_key() {
    let (_, public) = device();
    assert_eq!(device_key(&URL_SAFE_NO_PAD.encode(public)), Some(public));
    assert_eq!(device_key("not a key"), None);
    assert_eq!(device_key(&URL_SAFE_NO_PAD.encode([7u8; 31])), None);
    assert_eq!(device_key(""), None);
}

/// Prints an alert sealed for a key the Swift tests hold the private
/// half of, to renew the vector there:
/// `cargo test --lib seal::tests::print_a_vector -- --ignored --nocapture`
#[test]
#[ignore]
fn print_a_vector() {
    // The public half of the private key 0x01, 0x02 … 0x20.
    let public = device_key("B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9_AsrhtHHw").expect("key");
    println!(
        "{}",
        seal(&public, br#"{"title":"Maya Chen","body":"Launch review"}"#).expect("sealed")
    );
}
