//! Triage against a local Gmail HTTP mock: the mutation must change Gmail
//! first, then the cache, and a due snooze must come back to the inbox.
//! Opt in with `TEST_DATABASE_URL`.

use std::sync::{Arc, Mutex};

use axum::extract::{Path, State};
use axum::routing::post;
use axum::{Json, Router};
use chrono::{Duration, Utc};
use minus_sync::backend::{AuthAccount, Backend};
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::gmail::GmailClient;
use minus_sync::graphql::build_schema_with_backend;
use minus_sync::services::{Account, NewMessage, ParticipantData, Store, StoredLabel};
use minus_sync::sync::SyncService;
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::net::TcpListener;
use tokio::sync::Notify;
use uuid::Uuid;

type Calls = Arc<Mutex<Vec<(String, Value)>>>;

async fn spawn_gmail_mock(calls: Calls) -> String {
    let app = Router::new()
        .route(
            "/gmail/v1/users/me/threads/{id}/{verb}",
            post(
                |State(calls): State<Calls>,
                 Path((id, verb)): Path<(String, String)>,
                 Json(body): Json<Value>| async move {
                    calls
                        .lock()
                        .expect("calls")
                        .push((format!("{verb} {id}"), body));
                    Json(json!({ "id": id }))
                },
            ),
        )
        .with_state(calls);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock");
    let address = listener.local_addr().expect("mock address");
    tokio::spawn(async move {
        axum::serve(listener, app).await.expect("mock server");
    });
    format!("http://{address}")
}

async fn seed_account(store: &Store, email: &str, provider_thread: &str) -> (Account, Uuid) {
    let account = store.upsert_account(email, email).await.expect("account");
    store
        .save_tokens(
            &account,
            None,
            Some("test-access-token"),
            Some(Utc::now() + Duration::hours(1)),
            &[],
        )
        .await
        .expect("tokens");
    for id in ["INBOX", "UNREAD", "STARRED", "TRASH"] {
        store
            .upsert_label(
                account.id,
                &StoredLabel {
                    id: Uuid::new_v4(),
                    provider_label_id: Some(id.to_string()),
                    name: id.to_string(),
                    kind: "system".to_string(),
                    color: None,
                    unread_count: 0,
                },
            )
            .await
            .expect("label");
    }
    store
        .upsert_message(NewMessage {
            account_id: account.id,
            provider_message_id: format!("{provider_thread}-m1"),
            provider_thread_id: provider_thread.to_string(),
            from: ParticipantData {
                name: Some("Friend".to_string()),
                email: "friend@example.com".to_string(),
            },
            to: Vec::new(),
            cc: Vec::new(),
            subject: "Lunch".to_string(),
            snippet: "Lunch snippet".to_string(),
            body_json: None,
            received_at: Utc::now() - Duration::days(3),
            unread: true,
            has_attachments: false,
            attachments: Vec::new(),
            provider_label_ids: vec!["INBOX".to_string(), "UNREAD".to_string()],
        })
        .await
        .expect("message");
    let thread_id = store
        .thread_uuid_by_provider(account.id, provider_thread)
        .await
        .expect("thread lookup")
        .expect("thread");
    (account, thread_id)
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn triage_changes_gmail_and_the_cache_and_a_due_snooze_returns() {
    let Some(url) = env::var("TEST_DATABASE_URL").ok() else {
        return;
    };
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&url)
        .await
        .expect("connect TEST_DATABASE_URL");
    sqlx::migrate!("./migrations")
        .run(&pool)
        .await
        .expect("migrations");
    sqlx::query(
        r#"
        TRUNCATE accounts, auth_sessions, encryption_key_versions, labels,
                 threads, thread_labels, messages, attachments,
                 outbound_queue, outbound_dispatch_attempts, outbound_queue_audit,
                 sync_cursors
        CASCADE
        "#,
    )
    .execute(&pool)
    .await
    .expect("truncate");

    let store = Store::new(
        pool.clone(),
        EnvelopeCrypto::from_key([11u8; 32], "kek-test"),
    );
    let (account, thread_id) = seed_account(&store, "noor@example.com", "t1").await;
    let (_other, other_thread) = seed_account(&store, "other@example.com", "t9").await;

    let gmail_config = GmailConfig {
        client_id: "test-client".to_string(),
        client_secret: None,
        redirect_uri: "http://localhost/oauth/google/callback".to_string(),
        pubsub_topic: None,
        pubsub_verification_token: None,
    };
    let calls: Calls = Arc::new(Mutex::new(Vec::new()));
    let api_base = spawn_gmail_mock(calls.clone()).await;
    let gmail = Arc::new(GmailClient::new(&gmail_config).with_api_base(api_base));
    let bus = EventBus::new(64);
    let backend = Arc::new(Backend {
        store: Arc::new(store),
        gmail: Some(gmail),
        provider: None,
        bus: bus.clone(),
        config: Arc::new(Config {
            port: 0,
            database_url: Some(url),
            json_logs: false,
            run_migrations: false,
            grace_hold_seconds: 0,
            master_key: None,
            master_key_id: "kek-test".to_string(),
            gmail: Some(gmail_config),
            push_relay_url: None,
            gmail_poll_seconds: 60,
            app_redirect_uri: None,
            client_address_header: None,
            public_base_url: None,
            run_workers: false,
            sync_initial_message_limit: 10,
        }),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    let schema = build_schema_with_backend(bus, 0, Some(backend.clone()));

    let triage = |thread: Uuid, rest: String| {
        let schema = schema.clone();
        async move {
            schema
                .execute(
                    async_graphql::Request::new(format!(
                        r#"mutation {{ triage(input: {{ threadIds: ["{thread}"], idempotencyKey: "k", {rest} }}) {{ threadIds }} }}"#
                    ))
                    .data(AuthAccount(account.id)),
                )
                .await
        }
    };
    let summary = || {
        let schema = schema.clone();
        async move {
            let response = schema
                .execute(
                    async_graphql::Request::new(
                        "{ mailboxDelta { upserts { id unread starred lastMessageAt snoozedUntil labels { name } } } }",
                    )
                    .data(AuthAccount(account.id)),
                )
                .await;
            assert!(response.errors.is_empty(), "{:?}", response.errors);
            let json = response.data.into_json().expect("json");
            let upserts = json["mailboxDelta"]["upserts"]
                .as_array()
                .expect("upserts")
                .clone();
            assert_eq!(upserts.len(), 1, "only the account's own thread is visible");
            upserts[0].clone()
        }
    };
    let labels = |summary: &Value| -> Vec<String> {
        let mut names: Vec<String> = summary["labels"]
            .as_array()
            .expect("labels")
            .iter()
            .map(|label| label["name"].as_str().expect("name").to_string())
            .collect();
        names.sort();
        names
    };

    let before = summary().await;
    assert_eq!(labels(&before), ["INBOX", "UNREAD"]);

    // Another account's thread is not found, and Gmail is not called.
    let response = triage(other_thread, "action: ARCHIVE".to_string()).await;
    assert_eq!(response.errors.len(), 1);
    assert!(response.errors[0].message.contains("thread not found"));
    assert!(calls.lock().expect("calls").is_empty());

    let response = triage(thread_id, "action: MARK_READ".to_string()).await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let response = triage(thread_id, "action: STAR".to_string()).await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let starred = summary().await;
    assert_eq!(starred["unread"], false);
    assert_eq!(starred["starred"], true);
    assert_eq!(labels(&starred), ["INBOX", "STARRED"]);

    // Snooze needs a future time.
    let response = triage(thread_id, "action: SNOOZE".to_string()).await;
    assert_eq!(response.errors.len(), 1);
    let until = (Utc::now() + Duration::hours(2)).to_rfc3339();
    let response = triage(
        thread_id,
        format!(r#"action: SNOOZE, snoozeUntil: "{until}""#),
    )
    .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    assert!(starred["snoozedUntil"].is_null(), "not snoozed before");
    let snoozed = summary().await;
    assert_eq!(labels(&snoozed), ["STARRED"]);
    // The phone lists snoozed threads from this.
    assert!(snoozed["snoozedUntil"].is_string(), "{snoozed}");

    {
        let calls = calls.lock().expect("calls");
        let seen: Vec<(&str, &Value)> = calls
            .iter()
            .map(|(call, body)| (call.as_str(), body))
            .collect();
        assert_eq!(seen.len(), 3);
        assert_eq!(seen[0].0, "modify t1");
        assert_eq!(seen[0].1["removeLabelIds"], json!(["UNREAD"]));
        assert_eq!(seen[1].1["addLabelIds"], json!(["STARRED"]));
        assert_eq!(seen[2].1["removeLabelIds"], json!(["INBOX"]));
    }

    // Not due yet: nothing wakes.
    let sync = SyncService::new(backend.clone());
    assert_eq!(sync.wake_snoozed().await.expect("wake"), 0);

    sqlx::query("UPDATE threads SET snoozed_until = now() - interval '1 minute' WHERE id = $1")
        .bind(thread_id)
        .execute(&pool)
        .await
        .expect("make due");
    assert_eq!(sync.wake_snoozed().await.expect("wake"), 1);
    assert_eq!(sync.wake_snoozed().await.expect("wake"), 0);

    let woken = summary().await;
    assert_eq!(labels(&woken), ["INBOX", "STARRED", "UNREAD"]);
    assert_eq!(woken["unread"], true);
    assert!(
        woken["lastMessageAt"].as_str().expect("date")
            > before["lastMessageAt"].as_str().expect("date"),
        "a woken thread moves to the top of the list"
    );
    {
        let calls = calls.lock().expect("calls");
        let last = calls.last().expect("wake call");
        assert_eq!(last.0, "modify t1");
        assert_eq!(last.1["addLabelIds"], json!(["INBOX", "UNREAD"]));
    }

    let response = triage(thread_id, "action: TRASH".to_string()).await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    assert_eq!(
        calls.lock().expect("calls").last().expect("call").0,
        "trash t1"
    );
    assert_eq!(labels(&summary().await), ["STARRED", "TRASH", "UNREAD"]);
}
