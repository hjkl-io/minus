//! Cross-replica subscription fan-out over Postgres `LISTEN/NOTIFY`.
//!
//! Opt in with `TEST_DATABASE_URL`. No tables are touched; the test only needs
//! two independent buses pointed at the same database, as two replicas would be.

use std::sync::LazyLock;
use std::time::Duration;

use async_graphql::ID;
use chrono::Utc;
use minus_sync::events::{Event, EventBus};
use minus_sync::graphql::types::{
    ListPatch, OutboundQueueRow, OutboundQueueState, QueueStateEvent, ThreadSummary,
};
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::sync::Mutex;
use tokio::time;

static LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

fn summary(id: &str) -> ThreadSummary {
    ThreadSummary {
        id: ID::from(id),
        subject: "cross-replica patch".to_string(),
        snippet: "snippet".to_string(),
        participants: Vec::new(),
        last_message_at: Utc::now(),
        unread: false,
        starred: false,
        labels: Vec::new(),
        message_count: 1,
        has_attachments: false,
        snoozed_until: None,
    }
}

#[tokio::test]
async fn list_patches_reach_a_subscriber_on_another_replica() {
    let Some(url) = env::var("TEST_DATABASE_URL").ok() else {
        return;
    };
    let _guard = LOCK.lock().await;
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&url)
        .await
        .expect("connect TEST_DATABASE_URL");

    let publisher = EventBus::with_pool(64, pool.clone());
    let subscriber_replica = EventBus::with_pool(64, pool);
    publisher.start_listener().await.expect("publisher listen");
    subscriber_replica
        .start_listener()
        .await
        .expect("subscriber listen");

    let mut local = publisher.subscribe();
    let mut remote = subscriber_replica.subscribe();
    let account_id = ID::from(uuid::Uuid::new_v4().to_string());

    publisher.publish(Event::ListPatch(ListPatch {
        account_id: account_id.clone(),
        cursor: "cursor-1".to_string(),
        reset_required: false,
        upserts: vec![summary("thread-1")],
        deleted_thread_ids: Vec::new(),
    }));

    let local_event = time::timeout(Duration::from_secs(2), local.recv())
        .await
        .expect("local delivery timed out")
        .expect("local bus open");
    let remote_event = time::timeout(Duration::from_secs(5), remote.recv())
        .await
        .expect("remote delivery timed out")
        .expect("remote bus open");

    for event in [local_event, remote_event] {
        match event {
            Event::ListPatch(patch) => {
                assert_eq!(patch.account_id, account_id);
                assert_eq!(patch.upserts[0].subject, "cross-replica patch");
            }
            other => panic!("unexpected event: {other:?}"),
        }
    }
}

#[tokio::test]
async fn queue_state_events_reach_another_replica() {
    let Some(url) = env::var("TEST_DATABASE_URL").ok() else {
        return;
    };
    let _guard = LOCK.lock().await;
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&url)
        .await
        .expect("connect TEST_DATABASE_URL");

    let publisher = EventBus::with_pool(64, pool.clone());
    let subscriber_replica = EventBus::with_pool(64, pool);
    publisher.start_listener().await.expect("publisher listen");
    subscriber_replica
        .start_listener()
        .await
        .expect("subscriber listen");

    let mut remote = subscriber_replica.subscribe();
    let queue_id = ID::from(uuid::Uuid::new_v4().to_string());
    let account_id = ID::from(uuid::Uuid::new_v4().to_string());
    let now = Utc::now();

    publisher.publish(Event::QueueState(Box::new(QueueStateEvent {
        queue_id: queue_id.clone(),
        account_id: account_id.clone(),
        previous_state: Some(OutboundQueueState::Queued),
        state: OutboundQueueState::Sent,
        row: OutboundQueueRow {
            id: queue_id.clone(),
            account_id: account_id.clone(),
            state: OutboundQueueState::Sent,
            idempotency_key: "send-1".to_string(),
            client_idempotency_key: None,
            to: vec!["friend@example.com".to_string()],
            cc: Vec::new(),
            bcc: Vec::new(),
            subject: "hello".to_string(),
            body_sha256: None,
            in_reply_to_message_id: None,
            send_and_archive: false,
            scheduled_at: None,
            hold_until: None,
            retract_until: None,
            attempts: 1,
            lease_owner: None,
            lease_expires_at: None,
            provider_message_id: Some("gmail-1".to_string()),
            last_error: None,
            needs_attention: false,
            created_at: now,
            updated_at: now,
            audit: Vec::new(),
        },
        occurred_at: now,
    })));

    let event = time::timeout(Duration::from_secs(5), remote.recv())
        .await
        .expect("remote delivery timed out")
        .expect("remote bus open");
    match event {
        Event::QueueState(event) => {
            assert_eq!(event.queue_id, queue_id);
            assert_eq!(event.state, OutboundQueueState::Sent);
            assert_eq!(event.row.provider_message_id.as_deref(), Some("gmail-1"));
        }
        other => panic!("unexpected event: {other:?}"),
    }
}
