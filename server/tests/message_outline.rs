//! A message cached by its headers alone, before and after the whole of it.

use std::env;
use std::sync::LazyLock;

use chrono::Utc;
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::graphql::types::Message;
use minus_sync::services::{Account, NewAttachment, NewMessage, ParticipantData, Store};
use sqlx::postgres::PgPoolOptions;
use tokio::sync::{Mutex, MutexGuard};

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

async fn store() -> Option<(Store, MutexGuard<'static, ()>)> {
    let url = env::var("TEST_DATABASE_URL").ok()?;
    let guard = DB_LOCK.lock().await;
    let pool = PgPoolOptions::new()
        .max_connections(2)
        .connect(&url)
        .await
        .expect("connect");
    sqlx::migrate!("./migrations")
        .run(&pool)
        .await
        .expect("migrations");
    sqlx::query("TRUNCATE accounts CASCADE")
        .execute(&pool)
        .await
        .expect("truncate");
    let crypto = EnvelopeCrypto::from_key([8u8; 32], "kek-test");
    Some((Store::new(pool, crypto), guard))
}

fn headers_of(account: &Account, subject: &str, carries_files: bool) -> NewMessage {
    NewMessage {
        account_id: account.id,
        provider_message_id: "m1".to_string(),
        provider_thread_id: "t1".to_string(),
        from: ParticipantData {
            name: Some("Marlow Finch".to_string()),
            email: "marlow@lighthouse.example".to_string(),
        },
        to: Vec::new(),
        cc: Vec::new(),
        subject: subject.to_string(),
        snippet: "The barnacle count is in".to_string(),
        body_json: None,
        received_at: Utc::now(),
        unread: true,
        has_attachments: carries_files,
        attachments: Vec::new(),
        provider_label_ids: vec!["INBOX".to_string()],
    }
}

async fn only_message(store: &Store, account: &Account) -> Message {
    let thread_id = store
        .thread_uuid_by_provider(account.id, "t1")
        .await
        .expect("thread lookup")
        .expect("thread");
    let mut thread = store
        .thread_full(account.id, thread_id)
        .await
        .expect("thread read")
        .expect("thread");
    assert_eq!(thread.messages.len(), 1);
    thread.messages.remove(0)
}

#[tokio::test]
async fn an_outline_has_no_body_and_takes_the_hint_about_files() {
    let Some((store, _guard)) = store().await else {
        return;
    };
    let account = store
        .upsert_account("rowan@harbour.example", "rowan@harbour.example")
        .await
        .expect("account");
    store
        .upsert_message_outline(headers_of(&account, "Tidewater manifest", true))
        .await
        .expect("outline");

    let message = only_message(&store, &account).await;
    assert_eq!(message.subject, "Tidewater manifest");
    assert_eq!(message.body_text, None);
    assert!(message.has_attachments);
    assert!(message.attachments.is_empty());
}

#[tokio::test]
async fn an_outline_keeps_the_body_and_files_a_whole_read_stored() {
    let Some((store, _guard)) = store().await else {
        return;
    };
    let account = store
        .upsert_account("rowan@harbour.example", "rowan@harbour.example")
        .await
        .expect("account");
    let mut whole = headers_of(&account, "Tidewater manifest", true);
    whole.body_json = Some(br#"{"text":"Forty crates of kelp","html":null}"#.to_vec());
    whole.attachments = vec![NewAttachment {
        provider_attachment_id: "a1".to_string(),
        filename: "Chartroom.pdf".to_string(),
        content_type: "application/pdf".to_string(),
        size_bytes: 20,
        sha256: None,
    }];
    store.upsert_message(whole).await.expect("whole message");

    // A later index sees the headers again, and its hint says no files.
    store
        .upsert_message_outline(headers_of(&account, "Tidewater manifest, revised", false))
        .await
        .expect("outline");

    let message = only_message(&store, &account).await;
    assert_eq!(message.subject, "Tidewater manifest, revised");
    assert_eq!(message.body_text.as_deref(), Some("Forty crates of kelp"));
    assert!(message.has_attachments);
    assert_eq!(message.attachments.len(), 1);
    assert_eq!(message.attachments[0].filename, "Chartroom.pdf");
}
