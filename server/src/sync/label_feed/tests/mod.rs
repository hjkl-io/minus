use std::env;
use std::sync::Arc;

use chrono::Utc;
use serde_json::json;
use sqlx::postgres::PgPoolOptions;
use tokio::sync::Notify;
use uuid::Uuid;

use super::{LabelChange, ReadAgain};
use crate::backend::Backend;
use crate::config::Config;
use crate::crypto::EnvelopeCrypto;
use crate::events::EventBus;
use crate::services::{Account, NewMessage, ParticipantData, Store};
use crate::sync::SyncService;

/// A service over the test database with no Gmail behind it: what these
/// tests take in must need no call to Gmail.
async fn service() -> Option<(SyncService, Account)> {
    let url = env::var("TEST_DATABASE_URL").ok()?;
    let pool = PgPoolOptions::new()
        .max_connections(2)
        .connect(&url)
        .await
        .expect("connect");
    sqlx::migrate!("./migrations")
        .run(&pool)
        .await
        .expect("migrations");
    let store = Store::new(pool, EnvelopeCrypto::from_key([4u8; 32], "kek-test"));
    // An account of its own, so nothing has to be emptied first.
    let address = format!("{}@example.com", Uuid::new_v4());
    let account = store
        .upsert_account(&address, &address)
        .await
        .expect("account");
    let config = Config {
        port: 0,
        database_url: None,
        json_logs: false,
        run_migrations: false,
        grace_hold_seconds: 0,
        master_key: None,
        master_key_id: "kek-test".to_string(),
        gmail: None,
        push_relay_url: None,
        gmail_poll_seconds: 60,
        app_redirect_uri: None,
        client_address_header: None,
        public_base_url: None,
        run_workers: false,
        sync_initial_message_limit: 10,
    };
    let backend = Arc::new(Backend {
        store: Arc::new(store),
        gmail: None,
        provider: None,
        bus: EventBus::new(32),
        config: Arc::new(config),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    Some((SyncService::new(backend), account))
}

fn unread_message(account: &Account, id: &str) -> NewMessage {
    NewMessage {
        account_id: account.id,
        provider_message_id: id.to_string(),
        provider_thread_id: "t1".to_string(),
        from: ParticipantData {
            name: None,
            email: "marlow@lighthouse.example".to_string(),
        },
        to: Vec::new(),
        cc: Vec::new(),
        subject: "Tidewater manifest".to_string(),
        snippet: String::new(),
        body_json: None,
        received_at: Utc::now(),
        unread: true,
        has_attachments: false,
        attachments: Vec::new(),
        provider_label_ids: vec!["UNREAD".to_string()],
    }
}

async fn thread_is_unread(service: &SyncService, thread: Uuid) -> bool {
    sqlx::query_scalar("SELECT unread FROM threads WHERE id = $1")
        .bind(thread)
        .fetch_one(service.backend.store.pool())
        .await
        .expect("thread")
}

#[tokio::test]
async fn a_thread_is_read_once_each_of_its_messages_is() {
    let Some((service, account)) = service().await else {
        return;
    };
    let store = &service.backend.store;
    for id in ["m1", "m2"] {
        store
            .upsert_message(unread_message(&account, id))
            .await
            .expect("message");
    }
    let mut read_again = ReadAgain::default();
    let read =
        |id: &str| json!({ "message": { "id": id, "threadId": "t1" }, "labelIds": ["UNREAD"] });

    let thread = service
        .take_in_label_change(
            &account,
            "",
            &read("m1"),
            LabelChange::Removed,
            &mut read_again,
        )
        .await
        .expect("first change")
        .expect("the thread is cached");
    assert!(thread_is_unread(&service, thread).await);

    service
        .take_in_label_change(
            &account,
            "",
            &read("m2"),
            LabelChange::Removed,
            &mut read_again,
        )
        .await
        .expect("second change");
    assert!(!thread_is_unread(&service, thread).await);

    service
        .take_in_label_change(
            &account,
            "",
            &read("m2"),
            LabelChange::Added,
            &mut read_again,
        )
        .await
        .expect("marked unread again");
    assert!(thread_is_unread(&service, thread).await);
}

#[tokio::test]
async fn a_label_taken_off_mail_the_cache_never_held_changes_nothing() {
    let Some((service, account)) = service().await else {
        return;
    };
    let entry = json!({ "message": { "id": "m9", "threadId": "t9" }, "labelIds": ["INBOX"] });
    let touched = service
        .take_in_label_change(
            &account,
            "",
            &entry,
            LabelChange::Removed,
            &mut ReadAgain::default(),
        )
        .await
        .expect("change");
    assert_eq!(touched, None);
}
