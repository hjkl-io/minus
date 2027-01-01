//! Postgres-backed integration tests.
//!
//! They run only when `TEST_DATABASE_URL` is set, so the default `cargo test`
//! stays hermetic. CI can opt in with a disposable database:
//!
//! ```sh
//! TEST_DATABASE_URL=postgres://postgres@localhost/minus_test cargo test --test queue_integration
//! ```

use std::sync::Arc;
use std::sync::LazyLock;

use chrono::{Duration, Utc};
use minus_sync::backend::Backend;
use minus_sync::config::Config;
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::graphql::types::OutboundQueueState;
use minus_sync::provider::DispatchError;
use minus_sync::provider::MailProvider;
use minus_sync::queue::QueueWorker;
use minus_sync::services::Account;
use minus_sync::services::{
    NewAttachment, NewMessage, NewQueueRow, ParticipantData, Store, StoredLabel,
};
use sqlx::PgPool;
use sqlx::postgres::PgPoolOptions;
use std::env;
use std::sync::atomic::AtomicBool;
use std::sync::atomic::AtomicUsize;
use std::sync::atomic::Ordering;
use std::time;
use tokio::sync::Notify;
use tokio::sync::{Mutex, MutexGuard};
use tokio::time as tokio_time;
use uuid::Uuid;

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

async fn test_store() -> Option<(Store, MutexGuard<'static, ()>)> {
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
        .expect("run migrations");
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
    .expect("truncate test tables");
    Some((
        Store::new(pool, EnvelopeCrypto::from_key([3u8; 32], "kek-test")),
        guard,
    ))
}

async fn pool_of(store: &Store) -> PgPool {
    store.pool().clone()
}

fn queued_row(account_id: Uuid, key: &str, body: &[u8]) -> NewQueueRow {
    NewQueueRow {
        from: None,
        account_id,
        state: OutboundQueueState::Queued,
        idempotency_key: key.to_string(),
        client_idempotency_key: None,
        to: vec!["noor@example.com".to_string()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "hello".to_string(),
        body_json: Some(body.to_vec()),
        in_reply_to_message_id: None,
        send_and_archive: false,
        scheduled_at: None,
        hold_until: None,
        retract_until: None,
        next_attempt_at: Utc::now() - Duration::seconds(1),
        attachment_upload_ids: Vec::new(),
        forward_attachment_ids: Vec::new(),
    }
}

#[tokio::test]
async fn body_is_encrypted_at_rest_and_queue_is_idempotent() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let plaintext = br#"{"text":"top secret body","html":null}"#;

    let (row, deduplicated) = store
        .enqueue(queued_row(account.id, "send-1", plaintext))
        .await
        .expect("enqueue");
    assert!(!deduplicated);
    assert_eq!(row.state, OutboundQueueState::Queued);

    let raw: (Vec<u8>, String) =
        sqlx::query_as("SELECT body_ciphertext, body_sha256 FROM outbound_queue WHERE id = $1")
            .bind(Uuid::parse_str(row.id.as_str()).expect("uuid"))
            .fetch_one(&pool_of(&store).await)
            .await
            .expect("ciphertext row");
    assert!(raw.0.starts_with(b"MNS1"));
    assert!(
        !raw.0
            .windows(plaintext.len())
            .any(|window| window == plaintext)
    );
    assert_eq!(raw.1.len(), 64);

    let record = store
        .claim_due("worker-1", 60, 10)
        .await
        .expect("claim")
        .into_iter()
        .next()
        .expect("one due row");
    assert_eq!(record.id, Uuid::parse_str(row.id.as_str()).expect("uuid"));
    assert_eq!(record.lease_owner.as_deref(), Some("worker-1"));
    assert!(
        store
            .claim_due("worker-2", 60, 10)
            .await
            .expect("claim")
            .is_empty(),
        "a leased row must not be claimed by a second worker"
    );

    let body = store
        .queue_body(&record, &account)
        .await
        .expect("decrypt")
        .expect("body");
    assert_eq!(body.0, "top secret body");

    let (again, deduplicated) = store
        .enqueue(queued_row(account.id, "send-1", plaintext))
        .await
        .expect("enqueue duplicate");
    assert!(deduplicated);
    assert_eq!(again.id, row.id);

    let sent = store
        .mark_sent(account.id, record.id, "gmail-message-1", Some("send-1"))
        .await
        .expect("mark sent")
        .expect("sent row");
    assert_eq!(sent.state, OutboundQueueState::Sent);
    assert_eq!(sent.provider_message_id.as_deref(), Some("gmail-message-1"));
    assert!(sent.audit.len() >= 2);
}

#[tokio::test]
async fn scheduled_rows_survive_a_new_connection_and_only_fire_when_due() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let future = Utc::now() + Duration::hours(1);
    let mut row = queued_row(account.id, "scheduled-1", b"{\"text\":\"later\"}");
    row.state = OutboundQueueState::Scheduled;
    row.scheduled_at = Some(future);
    row.next_attempt_at = future;
    let (scheduled, _) = store.enqueue(row).await.expect("schedule");
    assert_eq!(scheduled.state, OutboundQueueState::Scheduled);
    assert!(
        store
            .claim_due("worker-1", 60, 10)
            .await
            .unwrap()
            .is_empty()
    );

    // Simulate a process restart: a fresh pool/store still sees the durable row.
    let pool = pool_of(&store).await;
    let restarted = Store::new(
        pool.clone(),
        EnvelopeCrypto::from_key([3u8; 32], "kek-test"),
    );
    assert!(
        restarted
            .claim_due("worker-2", 60, 10)
            .await
            .unwrap()
            .is_empty()
    );

    sqlx::query(
        "UPDATE outbound_queue SET next_attempt_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(Uuid::parse_str(scheduled.id.as_str()).expect("uuid"))
    .execute(&pool)
    .await
    .expect("make due");
    let claimed = restarted.claim_due("worker-2", 60, 10).await.unwrap();
    assert_eq!(claimed.len(), 1);
    assert_eq!(claimed[0].state, "scheduled");
}

#[tokio::test]
async fn grace_hold_moves_to_queued_only_after_the_deadline() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let deadline = Utc::now() + Duration::seconds(5);
    let mut row = queued_row(account.id, "held-1", b"{\"text\":\"hold\"}");
    row.state = OutboundQueueState::Held;
    row.hold_until = Some(deadline);
    row.retract_until = Some(deadline);
    row.next_attempt_at = deadline;
    let (held, _) = store.enqueue(row).await.expect("enqueue held");
    assert_eq!(held.state, OutboundQueueState::Held);
    assert!(
        store
            .claim_due("worker-1", 60, 10)
            .await
            .unwrap()
            .is_empty()
    );

    sqlx::query(
        "UPDATE outbound_queue SET next_attempt_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(Uuid::parse_str(held.id.as_str()).expect("uuid"))
    .execute(&pool_of(&store).await)
    .await
    .expect("make due");
    let claimed = store.claim_due("worker-1", 60, 10).await.unwrap();
    assert_eq!(claimed.len(), 1);
    let queued = store
        .transition(
            account.id,
            claimed[0].id,
            &[OutboundQueueState::Held],
            OutboundQueueState::Queued,
            "scheduler",
            None,
            None,
        )
        .await
        .expect("transition")
        .expect("held row");
    assert_eq!(queued.state, OutboundQueueState::Queued);
    let persisted = queued.hold_until.expect("hold deadline persisted");
    assert!((persisted - deadline).num_milliseconds().abs() < 1000);
}

#[tokio::test]
async fn expired_lease_is_reclaimable() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let (row, _) = store
        .enqueue(queued_row(account.id, "lease-1", b"{\"text\":\"lease\"}"))
        .await
        .expect("enqueue");
    let first = store.claim_due("worker-1", 60, 10).await.unwrap();
    assert_eq!(first.len(), 1);
    sqlx::query(
        "UPDATE outbound_queue SET lease_expires_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(Uuid::parse_str(row.id.as_str()).expect("uuid"))
    .execute(&pool_of(&store).await)
    .await
    .expect("expire lease");
    assert_eq!(store.sweep_expired_leases().await.unwrap(), 1);
    let second = store.claim_due("worker-2", 60, 10).await.unwrap();
    assert_eq!(second.len(), 1);
    assert_eq!(second[0].lease_owner.as_deref(), Some("worker-2"));
}

#[tokio::test]
async fn cached_messages_are_encrypted_and_deltas_include_tombstones() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    store
        .upsert_label(
            account.id,
            &StoredLabel {
                id: Uuid::new_v4(),
                provider_label_id: Some("INBOX".to_string()),
                name: "INBOX".to_string(),
                kind: "system".to_string(),
                color: None,
                unread_count: 0,
            },
        )
        .await
        .expect("label");

    let message_id = store
        .upsert_message(NewMessage {
            account_id: account.id,
            provider_message_id: "gmail-1".to_string(),
            provider_thread_id: "thread-1".to_string(),
            from: ParticipantData {
                name: Some("Noor".to_string()),
                email: "noor@example.com".to_string(),
            },
            to: vec![ParticipantData {
                name: None,
                email: "friend@example.com".to_string(),
            }],
            cc: Vec::new(),
            subject: "Secret subject".to_string(),
            snippet: "plaintext snippet".to_string(),
            body_json: Some(b"{\"text\":\"cached secret body\",\"html\":null}".to_vec()),
            received_at: Utc::now(),
            unread: true,
            has_attachments: false,
            attachments: Vec::<NewAttachment>::new(),
            provider_label_ids: vec!["INBOX".to_string(), "UNREAD".to_string()],
        })
        .await
        .expect("cache message");

    let raw: (Vec<u8>,) = sqlx::query_as("SELECT body_ciphertext FROM messages WHERE id = $1")
        .bind(message_id)
        .fetch_one(&pool_of(&store).await)
        .await
        .expect("ciphertext");
    assert!(raw.0.starts_with(b"MNS1"));
    assert!(
        !raw.0
            .windows(17)
            .any(|window| window == b"cached secret body")
    );

    let snapshot = store.mailbox_delta(account.id, None).await.expect("delta");
    assert_eq!(snapshot.upserts.len(), 1);
    assert_eq!(snapshot.upserts[0].subject, "Secret subject");

    let thread_id = Uuid::parse_str(snapshot.upserts[0].id.as_str()).expect("thread uuid");
    let thread = store
        .thread_full(account.id, thread_id)
        .await
        .expect("thread")
        .expect("thread exists");
    assert_eq!(thread.messages.len(), 1);
    assert_eq!(
        thread.messages[0].body_text.as_deref(),
        Some("cached secret body")
    );
    assert!(thread.messages[0].body_sha256.is_some());

    let cursor = snapshot.next_cursor;
    store
        .soft_delete_thread(account.id, "thread-1")
        .await
        .expect("soft delete");
    let delta = store
        .mailbox_delta(account.id, Some(&cursor))
        .await
        .expect("delta after delete");
    assert_eq!(delta.deleted_thread_ids.len(), 1);
    assert!(delta.upserts.is_empty());
}

#[tokio::test]
async fn sessions_store_only_a_hash() {
    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let token = store.create_session(account.id).await.expect("session");
    assert_eq!(
        store.lookup_session(&token).await.expect("lookup"),
        Some(account.id)
    );
    let stored: (String,) =
        sqlx::query_as("SELECT token_sha256 FROM auth_sessions WHERE account_id = $1")
            .bind(account.id)
            .fetch_one(&pool_of(&store).await)
            .await
            .expect("stored token");
    assert_ne!(stored.0, token);
    assert_eq!(stored.0.len(), 64);
    assert!(
        store
            .lookup_session("not-a-token")
            .await
            .expect("lookup")
            .is_none()
    );
}

#[derive(Default)]
struct FakeProvider {
    sent: Mutex<Vec<String>>,
    fail_retryable: AtomicUsize,
    fail_token: AtomicUsize,
    fail_permanent: AtomicBool,
}

#[async_trait::async_trait]
impl MailProvider for FakeProvider {
    async fn access_token(
        &self,
        _store: &Store,
        _account: &Account,
    ) -> Result<String, DispatchError> {
        let remaining = self.fail_token.load(Ordering::SeqCst);
        if remaining > 0 {
            self.fail_token.store(remaining - 1, Ordering::SeqCst);
            return Err(DispatchError::retryable(
                "token refresh temporarily unavailable",
            ));
        }
        Ok("fake-access-token".to_string())
    }

    async fn find_sent(
        &self,
        _access_token: &str,
        _rfc822_message_id: &str,
    ) -> Result<Option<String>, DispatchError> {
        Ok(None)
    }

    async fn send_raw(&self, _access_token: &str, raw: &str) -> Result<String, DispatchError> {
        if self.fail_permanent.load(Ordering::SeqCst) {
            return Err(DispatchError::permanent("recipient rejected"));
        }
        let remaining = self.fail_retryable.load(Ordering::SeqCst);
        if remaining > 0 {
            self.fail_retryable.store(remaining - 1, Ordering::SeqCst);
            return Err(DispatchError::retryable("temporary provider failure"));
        }
        self.sent.lock().await.push(raw.to_string());
        Ok("gmail-provider-id".to_string())
    }

    async fn send_mime(&self, access_token: &str, mime: Vec<u8>) -> Result<String, DispatchError> {
        self.send_raw(access_token, &String::from_utf8_lossy(&mime))
            .await
    }

    async fn archive(
        &self,
        _access_token: &str,
        _provider_message_id: &str,
    ) -> Result<(), DispatchError> {
        Ok(())
    }
}

fn test_config() -> Config {
    Config {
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
    }
}

fn test_backend(store: Store, provider: Arc<FakeProvider>) -> Arc<Backend> {
    Arc::new(Backend {
        store: Arc::new(store),
        gmail: None,
        provider: Some(provider),
        bus: EventBus::new(16),
        config: Arc::new(test_config()),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    })
}

#[tokio::test]
async fn worker_dispatches_due_rows_and_retries_transient_failures() {
    use std::sync::atomic::Ordering;

    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let provider = Arc::new(FakeProvider::default());
    let backend = test_backend(store, provider.clone());
    let worker = QueueWorker::new(backend.clone(), "worker-test");

    // Scheduled row is not due until its instant.
    let scheduled_at = Utc::now() + Duration::milliseconds(400);
    let mut row = queued_row(account.id, "scheduled-worker", b"{\"text\":\"later\"}");
    row.state = OutboundQueueState::Scheduled;
    row.scheduled_at = Some(scheduled_at);
    row.next_attempt_at = scheduled_at;
    let (scheduled, _) = backend.store.enqueue(row).await.expect("schedule");
    worker.run_once().await.expect("empty sweep");
    let still = backend
        .store
        .queue_record(account.id, Uuid::parse_str(scheduled.id.as_str()).unwrap())
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(still.state, OutboundQueueState::Scheduled);

    tokio_time::sleep(time::Duration::from_millis(500)).await;
    worker.run_once().await.expect("dispatch");
    let sent = backend
        .store
        .queue_record(account.id, Uuid::parse_str(scheduled.id.as_str()).unwrap())
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(sent.state, OutboundQueueState::Sent);
    assert_eq!(
        sent.provider_message_id.as_deref(),
        Some("gmail-provider-id")
    );
    assert_eq!(sent.attempts, 1);
    assert_eq!(provider.sent.lock().await.len(), 1);

    // Transient failure leaves the row queued for a later retry.
    provider.fail_retryable.store(1, Ordering::SeqCst);
    let (row, _) = backend
        .store
        .enqueue(queued_row(
            account.id,
            "retry-worker",
            b"{\"text\":\"retry\"}",
        ))
        .await
        .expect("enqueue");
    let row_id = Uuid::parse_str(row.id.as_str()).unwrap();
    worker.run_once().await.expect("retry sweep");
    let retried = backend
        .store
        .queue_record(account.id, row_id)
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(retried.state, OutboundQueueState::Queued);
    assert_eq!(retried.attempts, 1);
    assert!(retried.last_error.is_some());

    sqlx::query(
        "UPDATE outbound_queue SET next_attempt_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(row_id)
    .execute(&pool_of(&backend.store).await)
    .await
    .expect("make retry due");
    worker.run_once().await.expect("retry dispatch");
    let recovered = backend
        .store
        .queue_record(account.id, row_id)
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(recovered.state, OutboundQueueState::Sent);
    assert_eq!(recovered.attempts, 2);

    // Permanent failure becomes a visible needs-attention terminal.
    provider.fail_permanent.store(true, Ordering::SeqCst);
    let (row, _) = backend
        .store
        .enqueue(queued_row(
            account.id,
            "permanent-worker",
            b"{\"text\":\"bad\"}",
        ))
        .await
        .expect("enqueue");
    let row_id = Uuid::parse_str(row.id.as_str()).unwrap();
    worker.run_once().await.expect("permanent sweep");
    let failed = backend
        .store
        .queue_record(account.id, row_id)
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(failed.state, OutboundQueueState::Failed);
    assert!(failed.needs_attention);
}

#[tokio::test]
async fn transient_token_refresh_failure_retries_instead_of_failing() {
    use std::sync::atomic::Ordering;

    let Some((store, _guard)) = test_store().await else {
        return;
    };
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
        .await
        .expect("account");
    let provider = Arc::new(FakeProvider::default());
    let backend = test_backend(store, provider.clone());
    let worker = QueueWorker::new(backend.clone(), "worker-test");

    provider.fail_token.store(1, Ordering::SeqCst);
    let (row, _) = backend
        .store
        .enqueue(queued_row(
            account.id,
            "token-retry",
            b"{\"text\":\"survive token refresh\"}",
        ))
        .await
        .expect("enqueue");
    let row_id = Uuid::parse_str(row.id.as_str()).unwrap();

    worker.run_once().await.expect("first sweep");
    let retried = backend
        .store
        .queue_record(account.id, row_id)
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(retried.state, OutboundQueueState::Queued);
    assert_eq!(retried.attempts, 1);
    assert!(!retried.needs_attention);

    sqlx::query(
        "UPDATE outbound_queue SET next_attempt_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(row_id)
    .execute(&pool_of(&backend.store).await)
    .await
    .expect("make retry due");
    worker.run_once().await.expect("second sweep");
    let recovered = backend
        .store
        .queue_record(account.id, row_id)
        .await
        .expect("row")
        .expect("row exists");
    assert_eq!(recovered.state, OutboundQueueState::Sent);
    assert_eq!(recovered.attempts, 2);
}
