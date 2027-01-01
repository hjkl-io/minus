//! App sign-in: PKCE-bound start, one-time code redemption.
//!
//! Opt in with `TEST_DATABASE_URL`, same as `queue_integration`.

use std::sync::{Arc, LazyLock};

use minus_sync::app::build_app;
use minus_sync::backend::Backend;
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::gmail::GmailClient;
use minus_sync::services::Store;
use reqwest::{StatusCode, redirect::Policy};
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::net::TcpListener;
use tokio::sync::Notify;
use tokio::sync::{Mutex, MutexGuard};

/// RFC 7636 appendix B.
const VERIFIER: &str = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
const CHALLENGE: &str = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM";

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

struct Harness {
    backend: Arc<Backend>,
    pool: sqlx::PgPool,
    account_id: uuid::Uuid,
    base: String,
    http: reqwest::Client,
    _guard: MutexGuard<'static, ()>,
}

async fn harness() -> Option<Harness> {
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

    let store = Store::new(
        pool.clone(),
        EnvelopeCrypto::from_key([5u8; 32], "kek-test"),
    );
    let account_id = store
        .upsert_account("me@example.com", "me@example.com")
        .await
        .expect("account")
        .id;
    let gmail_config = GmailConfig {
        client_id: "test-client".to_string(),
        client_secret: None,
        redirect_uri: "http://localhost/oauth/google/callback".to_string(),
        pubsub_topic: None,
        pubsub_verification_token: None,
    };
    let backend = Arc::new(Backend {
        store: Arc::new(store),
        gmail: Some(Arc::new(GmailClient::new(&gmail_config))),
        provider: None,
        bus: EventBus::new(8),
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
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });

    let app = build_app(
        Some(pool.clone()),
        EventBus::new(8),
        0,
        Some(backend.clone()),
    );
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let base = format!("http://{}", listener.local_addr().expect("address"));
    tokio::spawn(async move { axum::serve(listener, app).await });

    Some(Harness {
        backend,
        pool,
        account_id,
        base,
        http: reqwest::Client::builder()
            .redirect(Policy::none())
            .build()
            .expect("client"),
        _guard: guard,
    })
}

impl Harness {
    async fn code(&self) -> String {
        self.backend
            .store
            .create_auth_code(self.account_id, CHALLENGE)
            .await
            .expect("code")
    }

    async fn redeem(&self, code: &str, verifier: &str) -> reqwest::Response {
        self.http
            .post(format!("{}/oauth/app/token", self.base))
            .json(&json!({ "code": code, "verifier": verifier }))
            .send()
            .await
            .expect("redeem")
    }
}

#[tokio::test]
async fn start_requires_a_challenge_and_binds_it_to_the_state() {
    let Some(h) = harness().await else { return };
    for query in ["", "?challenge=short", "?challenge=%2E"] {
        let response = h
            .http
            .get(format!("{}/oauth/google/start{query}", h.base))
            .send()
            .await
            .expect("start");
        assert_eq!(response.status(), StatusCode::BAD_REQUEST, "{query:?}");
    }

    let response = h
        .http
        .get(format!(
            "{}/oauth/google/start?challenge={CHALLENGE}",
            h.base
        ))
        .send()
        .await
        .expect("start");
    assert_eq!(response.status(), StatusCode::TEMPORARY_REDIRECT);
    let location = url::Url::parse(response.headers()["location"].to_str().expect("header"))
        .expect("location");
    let state = location
        .query_pairs()
        .find(|(name, _)| name == "state")
        .expect("state")
        .1
        .to_string();
    assert_eq!(
        h.backend
            .store
            .crypto()
            .verify_state(&state, 600)
            .as_deref(),
        Some(CHALLENGE)
    );
}

#[tokio::test]
async fn code_redeems_once_for_a_working_session() {
    let Some(h) = harness().await else { return };
    let code = h.code().await;

    let response = h.redeem(&code, VERIFIER).await;
    assert_eq!(response.status(), StatusCode::OK);
    let body: Value = response.json().await.expect("json");
    let session = body["sessionToken"].as_str().expect("session");
    assert_ne!(session, code);
    assert_eq!(
        h.backend
            .store
            .lookup_session(session)
            .await
            .expect("lookup"),
        Some(h.account_id)
    );

    let replay = h.redeem(&code, VERIFIER).await;
    assert_eq!(replay.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn wrong_verifier_fails_and_burns_the_code() {
    let Some(h) = harness().await else { return };
    let code = h.code().await;
    let stolen = h
        .redeem(&code, "another-app-does-not-know-the-verifier")
        .await;
    assert_eq!(stolen.status(), StatusCode::UNAUTHORIZED);
    let retry = h.redeem(&code, VERIFIER).await;
    assert_eq!(retry.status(), StatusCode::UNAUTHORIZED);
}

#[tokio::test]
async fn expired_code_is_rejected() {
    let Some(h) = harness().await else { return };
    let code = h.code().await;
    sqlx::query("UPDATE auth_codes SET expires_at = now() - interval '1 second'")
        .execute(&h.pool)
        .await
        .expect("expire");
    let response = h.redeem(&code, VERIFIER).await;
    assert_eq!(response.status(), StatusCode::UNAUTHORIZED);
}
