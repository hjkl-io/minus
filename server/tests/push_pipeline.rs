//! APNs pipeline acceptance: Gmail webhook -> delta -> silent + visible push
//! -> delivery telemetry. Opt in with `TEST_DATABASE_URL`.

use std::collections::HashSet;
use std::sync::{Arc, LazyLock, Mutex};

use async_trait::async_trait;
use axum::extract::Path;
use axum::routing::{get, post};
use axum::{Json, Router};
use chrono::{Duration, Utc};
use minus_sync::backend::Backend;
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::gmail::{GmailClient, b64url_encode};
use minus_sync::graphql::build_schema_with_backend;
use minus_sync::graphql::types::{DevicePlatform, PushEnvironment};
use minus_sync::push::{
    NewMailNotice, NotificationService, PushKind, PushMessage, PushReceipt, PushSending,
    takes_sealed_alerts,
};
use minus_sync::services::{DeviceKeys, PushDevice, Store};
use minus_sync::sync::SyncService;
use serde_json::{Value, json};
use sqlx::PgPool;
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::net::TcpListener;
use tokio::sync::Notify;
use tokio::sync::{Mutex as AsyncMutex, MutexGuard};

#[derive(Clone, Debug)]
struct SentPush {
    token: String,
    message: PushMessage,
}

#[derive(Clone, Default)]
struct FakePusher {
    sent: Arc<Mutex<Vec<SentPush>>>,
    gone: Arc<Mutex<HashSet<String>>>,
}

impl FakePusher {
    fn sent(&self) -> Vec<SentPush> {
        self.sent.lock().expect("sent lock").clone()
    }

    fn mark_gone(&self, token: &str) {
        self.gone
            .lock()
            .expect("gone lock")
            .insert(token.to_string());
    }
}

#[async_trait]
impl PushSending for FakePusher {
    async fn send(
        &self,
        device: &PushDevice,
        message: &PushMessage,
    ) -> anyhow::Result<PushReceipt> {
        self.sent.lock().expect("sent lock").push(SentPush {
            token: device.token.clone(),
            message: message.clone(),
        });
        if self.gone.lock().expect("gone lock").contains(&device.token) {
            return Ok(PushReceipt::unregistered("Unregistered"));
        }
        Ok(PushReceipt::accepted())
    }
}

fn message_json(id: &str, thread: &str, subject: &str, body: &str) -> Value {
    json!({
        "id": id,
        "threadId": thread,
        "labelIds": ["INBOX", "UNREAD"],
        "snippet": format!("{subject} snippet"),
        "internalDate": "1760000000000",
        "payload": {
            "mimeType": "text/plain",
            "headers": [
                { "name": "From", "value": "Friend <friend@example.com>" },
                { "name": "To", "value": "Noor <noor@example.com>" },
                { "name": "Subject", "value": subject },
                { "name": "Date", "value": "Mon, 03 Nov 2026 12:00:00 +0000" }
            ],
            "body": { "data": b64url_encode(body.as_bytes()) }
        }
    })
}

async fn spawn_gmail_mock() -> String {
    let app = Router::new()
        .route(
            "/gmail/v1/users/me/profile",
            get(|| async {
                Json(json!({
                    "emailAddress": "noor@example.com",
                    "historyId": "100"
                }))
            }),
        )
        .route(
            "/gmail/v1/users/me/history",
            get(|| async {
                Json(json!({
                    "historyId": "102",
                    "history": [{
                        "messagesAdded": [{ "message": { "id": "m2", "threadId": "t2" } }]
                    }]
                }))
            }),
        )
        .route(
            "/gmail/v1/users/me/messages/{id}",
            get(|Path(id): Path<String>| async move {
                Json(message_json(&id, "t2", "Push delivery", "push body"))
            }),
        )
        .route(
            "/gmail/v1/users/me/watch",
            post(|| async { Json(json!({})) }),
        );

    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock");
    let address = listener.local_addr().expect("mock address");
    tokio::spawn(async move {
        axum::serve(listener, app).await.expect("mock server");
    });
    format!("http://{address}")
}

static DB_LOCK: LazyLock<AsyncMutex<()>> = LazyLock::new(|| AsyncMutex::new(()));

async fn test_pool() -> Option<(PgPool, MutexGuard<'static, ()>)> {
    let url = env::var("TEST_DATABASE_URL").ok()?;
    let guard = DB_LOCK.lock().await;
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
                 sync_cursors, push_devices, push_deliveries
        CASCADE
        "#,
    )
    .execute(&pool)
    .await
    .expect("truncate");
    Some((pool, guard))
}

fn test_store(pool: &PgPool) -> Store {
    Store::new(
        pool.clone(),
        EnvelopeCrypto::from_key([13u8; 32], "kek-test"),
    )
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn webhook_delta_sends_a_silent_push_and_a_visible_alert() {
    let Some((pool, _guard)) = test_pool().await else {
        return;
    };
    let store = Arc::new(test_store(&pool));
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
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
    store
        .set_history_cursor(account.id, "100")
        .await
        .expect("cursor");
    let device = store
        .upsert_push_device(
            account.id,
            &"a".repeat(64),
            DevicePlatform::Macos,
            PushEnvironment::Sandbox,
            "",
        )
        .await
        .expect("device");

    let pusher = FakePusher::default();
    let notifier = NotificationService::new(store.clone(), Arc::new(pusher.clone()));

    let gmail_config = GmailConfig {
        client_id: "test-client".to_string(),
        client_secret: None,
        redirect_uri: "http://localhost/oauth/google/callback".to_string(),
        pubsub_topic: Some("projects/test/topics/gmail".to_string()),
        pubsub_verification_token: Some("test-token".to_string()),
    };
    let api_base = spawn_gmail_mock().await;
    let gmail = Arc::new(GmailClient::new(&gmail_config).with_api_base(api_base));
    let backend = Arc::new(Backend {
        store: store.clone(),
        gmail: Some(gmail),
        provider: None,
        bus: EventBus::new(32),
        config: Arc::new(Config {
            port: 0,
            database_url: None,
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
        notifier: Some(notifier),
        queue_notify: Arc::new(Notify::new()),
    });

    let received_at = Utc::now();
    SyncService::new(backend)
        .handle_push_at("noor@example.com", "102", received_at)
        .await
        .expect("push");

    let sent = pusher.sent();
    assert_eq!(sent.len(), 2, "one silent push and one visible alert");
    let silent = sent
        .iter()
        .find(|push| push.message.kind == PushKind::Silent)
        .expect("silent push");
    assert_eq!(silent.message.cursor, "102");
    assert!(silent.message.alert.is_none());

    let alert = sent
        .iter()
        .find(|push| push.message.kind == PushKind::Alert)
        .expect("alert push");
    assert_eq!(alert.token, device.token);
    let text = alert.message.alert.as_ref().expect("alert text");
    assert_eq!(text.title, "Push delivery");
    assert_eq!(text.body, "Push delivery snippet");
    assert!(!text.thread_id.is_empty(), "alerts collapse per thread");
    assert_eq!(alert.message.cursor, "102");
    assert_eq!(alert.message.event_at, received_at);
    assert!(
        alert.message.badge.is_some(),
        "alerts carry the unread count for the app icon"
    );

    let stats = store
        .push_delivery_stats(account.id, 3600)
        .await
        .expect("stats");
    assert_eq!(stats.total, 1, "only visible alerts count for the budget");
    assert_eq!(stats.accepted, 1);
    assert_eq!(stats.failed, 0);
    assert!(stats.p95_milliseconds.is_some());
}

#[tokio::test]
async fn delivery_stats_cover_failures_and_unregistered_devices_are_dropped() {
    let Some((pool, _guard)) = test_pool().await else {
        return;
    };
    let store = Arc::new(test_store(&pool));
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let live = store
        .upsert_push_device(
            account.id,
            &"b".repeat(64),
            DevicePlatform::Macos,
            PushEnvironment::Sandbox,
            "com.example.minus.mac",
        )
        .await
        .expect("live device");
    let gone = store
        .upsert_push_device(
            account.id,
            &"c".repeat(64),
            DevicePlatform::Ios,
            PushEnvironment::Production,
            "com.example.minus.ios",
        )
        .await
        .expect("gone device");

    // Re-registering the same token refreshes the row instead of duplicating it.
    store
        .upsert_push_device(
            account.id,
            &live.token,
            DevicePlatform::Macos,
            PushEnvironment::Sandbox,
            "com.example.minus.mac",
        )
        .await
        .expect("re-register");
    assert_eq!(
        store.push_devices(account.id).await.expect("devices").len(),
        2
    );

    let pusher = FakePusher::default();
    pusher.mark_gone(&gone.token);
    let notifier = NotificationService::new(store.clone(), Arc::new(pusher.clone()));
    let notice = NewMailNotice {
        message_id: "m9".to_string(),
        thread_id: "t9".to_string(),
        subject: "Hello".to_string(),
        from: "Ada".to_string(),
        from_email: "ada@example.com".to_string(),
        snippet: "World".to_string(),
    };
    notifier
        .deliver(&account, "200", Utc::now(), &[notice])
        .await
        .expect("deliver");

    let devices = store.push_devices(account.id).await.expect("devices");
    assert_eq!(devices.len(), 1, "the 410 device is removed");
    assert_eq!(devices[0].token, live.token);

    let stats = store
        .push_delivery_stats(account.id, 3600)
        .await
        .expect("stats");
    assert_eq!(stats.total, 2, "one alert per device");
    assert_eq!(stats.accepted, 1);
    assert_eq!(stats.unregistered, 1);
    assert_eq!(stats.failed, 0);
}

#[tokio::test]
async fn a_device_keeps_its_relay_key_and_only_the_alert_key_it_last_gave() {
    let Some((pool, _guard)) = test_pool().await else {
        return;
    };
    let store = test_store(&pool);
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let token = "d".repeat(64);
    let alert_key = b64url_encode(&[5u8; 32]);

    let both = store
        .upsert_push_device_with_relay(
            account.id,
            &token,
            DevicePlatform::Ios,
            PushEnvironment::Production,
            "email.minus.app",
            DeviceKeys {
                relay: Some("relay-key"),
                alert: Some(&alert_key),
            },
        )
        .await
        .expect("device");
    assert_eq!(both.alert_key.as_deref(), Some(alert_key.as_str()));
    assert!(takes_sealed_alerts(&both));

    // An older build of the app registers again on the same device: it
    // cannot open a sealed alert, so the key it did not give is gone.
    let older = store
        .upsert_push_device_with_relay(
            account.id,
            &token,
            DevicePlatform::Ios,
            PushEnvironment::Production,
            "email.minus.app",
            DeviceKeys::default(),
        )
        .await
        .expect("device");
    assert_eq!(older.id, both.id);
    assert_eq!(older.relay_key.as_deref(), Some("relay-key"));
    assert_eq!(older.alert_key, None);
    assert!(!takes_sealed_alerts(&older));

    let listed = store.push_devices(account.id).await.expect("devices");
    assert_eq!(listed.len(), 1);
    assert_eq!(listed[0].alert_key, None);
}

#[tokio::test]
async fn no_registered_devices_means_no_push_and_no_telemetry() {
    let Some((pool, _guard)) = test_pool().await else {
        return;
    };
    let store = Arc::new(test_store(&pool));
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let pusher = FakePusher::default();
    let notifier = NotificationService::new(store.clone(), Arc::new(pusher.clone()));
    notifier
        .deliver(&account, "1", Utc::now(), &[])
        .await
        .expect("deliver");
    assert!(pusher.sent().is_empty());
    let stats = store
        .push_delivery_stats(account.id, 3600)
        .await
        .expect("stats");
    assert_eq!(stats.total, 0);
    assert!(stats.p95_milliseconds.is_none());
}

#[tokio::test]
async fn stub_schema_exposes_device_registration_and_telemetry() {
    let schema = build_schema_with_backend(EventBus::new(8), 0, None);
    let response = schema
        .execute(async_graphql::Request::new(
            r#"
            mutation {
                registerDevice(input: {
                    token: "ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789ABCDEF0123456789"
                    platform: MACOS
                    environment: PRODUCTION
                    bundleId: "com.example.minus"
                }) {
                    platform
                    environment
                    topic
                }
            }
            "#,
        ))
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("json");
    assert_eq!(json["registerDevice"]["platform"], "MACOS");
    assert_eq!(json["registerDevice"]["environment"], "PRODUCTION");
    assert_eq!(json["registerDevice"]["topic"], "com.example.minus");

    let response = schema
        .execute(async_graphql::Request::new(
            "query { pushDeliveryStats(windowSeconds: 900) { windowSeconds total } }",
        ))
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("json");
    assert_eq!(json["pushDeliveryStats"]["windowSeconds"], 900);
    assert_eq!(json["pushDeliveryStats"]["total"], 0);
}

#[tokio::test]
async fn rejects_a_malformed_device_token() {
    let schema = build_schema_with_backend(EventBus::new(8), 0, None);
    let response = schema
        .execute(async_graphql::Request::new(
            r#"mutation { registerDevice(input: { token: "not-a-token", platform: IOS }) { id } }"#,
        ))
        .await;
    assert_eq!(response.errors.len(), 1);
    assert!(
        response.errors[0]
            .message
            .contains("32-200 hexadecimal characters")
    );
}
