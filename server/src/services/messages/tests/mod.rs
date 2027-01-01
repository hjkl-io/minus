use super::*;

fn attachment(provider_id: &str, filename: &str, size_bytes: i64) -> NewAttachment {
    NewAttachment {
        provider_attachment_id: provider_id.to_string(),
        filename: filename.to_string(),
        content_type: "application/pdf".to_string(),
        size_bytes,
        sha256: None,
    }
}

#[test]
fn attachment_id_survives_a_new_gmail_attachment_id() {
    let message = Uuid::from_u128(1);
    let first = attachment_row_id(message, &attachment("gmail-read-1", "invoice.pdf", 2048), 0);
    let again = attachment_row_id(message, &attachment("gmail-read-2", "invoice.pdf", 2048), 0);
    assert_eq!(first, again);
    assert_eq!(first.get_version_num(), 8);
}

#[test]
fn attachment_id_tells_files_and_messages_apart() {
    let message = Uuid::from_u128(1);
    let invoice = attachment("a", "invoice.pdf", 2048);
    let id = attachment_row_id(message, &invoice, 0);

    assert_ne!(id, attachment_row_id(Uuid::from_u128(2), &invoice, 0));
    assert_ne!(
        id,
        attachment_row_id(message, &attachment("a", "receipt.pdf", 2048), 0)
    );
    assert_ne!(
        id,
        attachment_row_id(message, &attachment("a", "invoice.pdf", 4096), 0)
    );
    // The same file attached twice to one message is still two rows.
    assert_ne!(id, attachment_row_id(message, &invoice, 1));
}
