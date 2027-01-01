use minus_sync::backend::Backend;
use minus_sync::events::EventBus;
use minus_sync::graphql::{build_schema, build_schema_with_grace};
use sqlx::postgres::PgPoolOptions;
use std::sync::Arc;
use tokio::sync::Notify;
use tokio::time;

#[test]
fn schema_matches_frozen_contract() {
    let schema = build_schema(EventBus::new(8));
    let frozen = include_str!("../../schema/schema.graphql");

    assert_eq!(
        schema.sdl(),
        frozen,
        "server schema and schema/schema.graphql drifted; run `cargo run --bin export-schema`"
    );
}

#[test]
fn contract_exposes_required_surface() {
    let schema = build_schema(EventBus::new(8));
    let sdl = schema.sdl();

    for required in [
        "mailboxDelta",
        "thread(",
        "search(",
        "triage(",
        "sendMessage(",
        "scheduleSend(",
        "cancelScheduledSend(",
        "retractSend(",
        "listPatches",
        "threadUpdates",
        "queueState",
        "enum OutboundQueueState",
        "HELD",
        "QUEUED",
        "SCHEDULED",
        "SENT",
        "CANCELLED",
        "FAILED",
        "idempotencyKey",
        "audit",
    ] {
        assert!(sdl.contains(required), "contract is missing {required:?}");
    }
}

#[tokio::test]
async fn query_stubs_resolve() {
    let schema = build_schema(EventBus::new(8));

    let response = schema
        .execute(r#"{ mailboxDelta { nextCursor resetRequired upserts { id } } }"#)
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
}

#[tokio::test]
async fn send_and_schedule_stubs_resolve() {
    let schema = build_schema(EventBus::new(8));

    let response = schema
        .execute(
            r#"
        mutation {
          sendMessage(input: {
            accountId: "stub-account"
            to: ["noor@example.com"]
            cc: []
            bcc: []
            subject: "hello"
            body: { text: "hello body" }
            sendAndArchive: false
            idempotencyKey: "send-1"
          }) {
            deduplicated
            row { id state idempotencyKey retractUntil bodySha256 audit { toState } }
          }
        }
        "#,
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("data is json");
    assert_eq!(
        json["sendMessage"]["row"]["bodySha256"]
            .as_str()
            .expect("hash is a string")
            .len(),
        64
    );

    let response = schema
        .execute(
            r#"
        mutation {
          scheduleSend(input: {
            accountId: "stub-account"
            to: ["noor@example.com"]
            cc: []
            bcc: []
            subject: "later"
            body: { text: "later body" }
            scheduledAt: "2030-01-01T09:00:00Z"
            sendAndArchive: true
            idempotencyKey: "schedule-1"
          }) {
            row { id state scheduledAt }
          }
        }
        "#,
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
}

#[tokio::test]
async fn default_send_has_no_server_hold() {
    let schema = build_schema(EventBus::new(8));

    let response = schema
        .execute(
            r#"
        mutation {
          sendMessage(input: {
            accountId: "stub-account"
            to: ["noor@example.com"]
            cc: []
            bcc: []
            subject: "no hold"
            body: { text: "immediate" }
            sendAndArchive: false
            idempotencyKey: "send-no-hold"
          }) { row { state holdUntil retractUntil } }
        }
        "#,
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("data is json");
    assert_eq!(json["sendMessage"]["row"]["state"], "QUEUED");
    assert!(json["sendMessage"]["row"]["holdUntil"].is_null());
    assert!(json["sendMessage"]["row"]["retractUntil"].is_null());
}

#[tokio::test]
async fn configured_grace_hold_starts_held() {
    let schema = build_schema_with_grace(EventBus::new(8), 5);

    let response = schema
        .execute(
            r#"
        mutation {
          sendMessage(input: {
            accountId: "stub-account"
            to: ["noor@example.com"]
            cc: []
            bcc: []
            subject: "grace"
            body: { text: "deferred" }
            sendAndArchive: false
            idempotencyKey: "send-grace"
          }) { row { state holdUntil retractUntil } }
        }
        "#,
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("data is json");
    assert_eq!(json["sendMessage"]["row"]["state"], "HELD");
    assert!(!json["sendMessage"]["row"]["holdUntil"].is_null());
    assert!(!json["sendMessage"]["row"]["retractUntil"].is_null());
}

#[tokio::test]
async fn queue_state_subscription_receives_send_events() {
    use futures::StreamExt;
    use std::time::Duration;

    let schema = build_schema(EventBus::new(32));
    let mut stream = Box::pin(schema.execute_stream(async_graphql::Request::new(
        r#"subscription { queueState(accountId: "stub-account") { state row { state } } }"#,
    )));

    let mutation = async {
        time::sleep(Duration::from_millis(100)).await;
        schema
            .execute(async_graphql::Request::new(
                r#"
                mutation {
                  sendMessage(input: {
                    accountId: "stub-account"
                    to: ["noor@example.com"]
                    cc: []
                    bcc: []
                    subject: "event"
                    body: { text: "event body" }
                    sendAndArchive: false
                    idempotencyKey: "send-event-1"
                  }) { row { state } }
                }
                "#,
            ))
            .await
    };

    let (event, mutation_response) = tokio::join!(
        time::timeout(Duration::from_secs(3), stream.next()),
        mutation
    );

    assert!(
        mutation_response.errors.is_empty(),
        "{:?}",
        mutation_response.errors
    );
    let event = event
        .expect("subscription timed out")
        .expect("stream ended");
    assert!(event.errors.is_empty(), "{:?}", event.errors);
    let json = event.data.into_json().expect("data is json");
    assert_eq!(json["queueState"]["state"], "QUEUED");
    assert_eq!(json["queueState"]["row"]["state"], "QUEUED");
}

fn backend_without_db(bus: EventBus) -> Arc<Backend> {
    use minus_sync::config::Config;
    use minus_sync::crypto::EnvelopeCrypto;
    use minus_sync::services::Store;

    let pool = PgPoolOptions::new()
        .connect_lazy("postgres://postgres@127.0.0.1:1/unused")
        .expect("lazy pool");
    Arc::new(Backend {
        store: Arc::new(Store::new(
            pool,
            EnvelopeCrypto::from_key([9u8; 32], "kek-test"),
        )),
        gmail: None,
        provider: None,
        bus,
        config: Arc::new(Config {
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
        }),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    })
}

#[tokio::test]
async fn subscriptions_are_scoped_to_the_authenticated_account() {
    use async_graphql::ID;
    use futures::StreamExt;
    use minus_sync::backend::AuthAccount;
    use minus_sync::events::Event;
    use minus_sync::graphql::build_schema_with_backend;
    use minus_sync::graphql::types::ListPatch;
    use std::time::Duration;

    let bus = EventBus::new(32);
    let backend = backend_without_db(bus.clone());
    let schema = build_schema_with_backend(bus.clone(), 0, Some(backend));
    let account = uuid::Uuid::new_v4();
    let other = uuid::Uuid::new_v4();
    let mut stream = Box::pin(
        schema.execute_stream(
            async_graphql::Request::new("subscription { listPatches { cursor upserts { id } } }")
                .data(AuthAccount(account)),
        ),
    );

    let publish = {
        let bus = bus.clone();
        async move {
            time::sleep(Duration::from_millis(100)).await;
            let patch = |account: uuid::Uuid| {
                Event::ListPatch(ListPatch {
                    account_id: ID::from(account.to_string()),
                    cursor: "1".to_string(),
                    reset_required: false,
                    upserts: Vec::new(),
                    deleted_thread_ids: Vec::new(),
                })
            };
            bus.publish(patch(other));
            bus.publish(patch(account));
        }
    };

    let (event, ()) = tokio::join!(
        async {
            time::timeout(Duration::from_secs(2), stream.next())
                .await
                .expect("subscription timed out")
                .expect("stream ended")
        },
        publish
    );
    assert!(event.errors.is_empty(), "{:?}", event.errors);
    assert_eq!(
        event.data.into_json().expect("json")["listPatches"]["cursor"],
        "1"
    );
    assert!(
        time::timeout(Duration::from_millis(200), stream.next())
            .await
            .is_err(),
        "patch for another account must not be delivered"
    );
}

#[tokio::test]
async fn subscriptions_require_auth_when_a_backend_is_configured() {
    use futures::StreamExt;
    use minus_sync::events::Event;
    use minus_sync::graphql::build_schema_with_backend;
    use minus_sync::graphql::types::ListPatch;
    use std::time::Duration;

    let bus = EventBus::new(8);
    let backend = backend_without_db(bus.clone());
    let schema = build_schema_with_backend(bus.clone(), 0, Some(backend));
    let mut stream = Box::pin(schema.execute_stream(async_graphql::Request::new(
        "subscription { listPatches { cursor } }",
    )));
    let publish = async {
        time::sleep(Duration::from_millis(100)).await;
        bus.publish(Event::ListPatch(ListPatch {
            account_id: async_graphql::ID::from("anything"),
            cursor: "1".to_string(),
            reset_required: false,
            upserts: Vec::new(),
            deleted_thread_ids: Vec::new(),
        }));
    };
    let (delivered, ()) = tokio::join!(
        async { time::timeout(Duration::from_millis(400), stream.next()).await },
        publish
    );
    match delivered {
        Err(_) | Ok(None) => {}
        Ok(Some(response)) => panic!(
            "unauthenticated subscription received a patch: {:?}",
            response.data
        ),
    }
}
