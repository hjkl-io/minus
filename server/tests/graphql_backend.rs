//! GraphQL resolvers against the real Postgres store.
//!
//! Opt in with `TEST_DATABASE_URL`, same as `queue_integration`.

use std::sync::Arc;
use std::sync::LazyLock;

use chrono::{Duration, Utc};
use minus_sync::backend::{AuthAccount, Backend};
use minus_sync::config::Config;
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::graphql::build_schema_with_backend;
use minus_sync::services::{NewMessage, ParticipantData, SendAs, Store};
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::sync::Notify;
use tokio::sync::{Mutex, MutexGuard};

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

async fn backend() -> Option<(Arc<Backend>, uuid::Uuid, MutexGuard<'static, ()>)> {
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

    let store = Store::new(pool, EnvelopeCrypto::from_key([5u8; 32], "kek-test"));
    let account = store
        .upsert_account("noor@example.com", "noor@example.com")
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
    Some((backend, account.id, guard))
}

#[tokio::test]
async fn mutations_persist_queue_rows_and_deduplicate() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));
    let request = async_graphql::Request::new(
        r#"
        mutation {
          sendMessage(input: {
            accountId: "ignored"
            to: ["friend@example.com"]
            cc: []
            bcc: []
            subject: "persisted"
            body: { text: "encrypted body" }
            sendAndArchive: false
            idempotencyKey: "send-db-1"
          }) {
            deduplicated
            row { id state bodySha256 audit { toState } }
          }
        }
        "#,
    )
    .data(AuthAccount(account_id));
    let response = schema.execute(request).await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("json");
    assert_eq!(json["sendMessage"]["deduplicated"], false);
    assert_eq!(json["sendMessage"]["row"]["state"], "QUEUED");
    let row_id = json["sendMessage"]["row"]["id"]
        .as_str()
        .expect("row id")
        .to_string();

    let duplicate = schema
        .execute(
            async_graphql::Request::new(
                r#"
                mutation {
                  sendMessage(input: {
                    accountId: "ignored"
                    to: ["friend@example.com"]
                    cc: []
                    bcc: []
                    subject: "persisted"
                    body: { text: "encrypted body" }
                    sendAndArchive: false
                    idempotencyKey: "send-db-1"
                  }) { deduplicated row { id } }
                }
                "#,
            )
            .data(AuthAccount(account_id)),
        )
        .await;
    assert!(duplicate.errors.is_empty(), "{:?}", duplicate.errors);
    let duplicate = duplicate.data.into_json().expect("json");
    assert_eq!(duplicate["sendMessage"]["deduplicated"], true);
    assert_eq!(duplicate["sendMessage"]["row"]["id"], row_id);

    let queue = schema
        .execute(
            async_graphql::Request::new("{ outboundQueue { id state } }")
                .data(AuthAccount(account_id)),
        )
        .await;
    assert!(queue.errors.is_empty(), "{:?}", queue.errors);
    let queue = queue.data.into_json().expect("json");
    assert_eq!(queue["outboundQueue"].as_array().unwrap().len(), 1);
}

#[tokio::test]
async fn scheduled_send_can_be_cancelled_and_retract_requires_grace() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));
    let response = schema
        .execute(
            async_graphql::Request::new(
                r#"
                mutation {
                  scheduleSend(input: {
                    accountId: "ignored"
                    to: ["friend@example.com"]
                    cc: []
                    bcc: []
                    subject: "later"
                    body: { text: "later body" }
                    scheduledAt: "2030-01-01T09:00:00Z"
                    sendAndArchive: false
                    idempotencyKey: "schedule-db-1"
                  }) { row { id state scheduledAt } }
                }
                "#,
            )
            .data(AuthAccount(account_id)),
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("json");
    assert_eq!(json["scheduleSend"]["row"]["state"], "SCHEDULED");
    let row_id = json["scheduleSend"]["row"]["id"]
        .as_str()
        .unwrap()
        .to_string();

    let cancel = schema
        .execute(
            async_graphql::Request::new(format!(
                r#"mutation {{ cancelScheduledSend(id: "{row_id}", idempotencyKey: "cancel-1") {{ state }} }}"#
            ))
            .data(AuthAccount(account_id)),
        )
        .await;
    assert!(cancel.errors.is_empty(), "{:?}", cancel.errors);
    let cancel = cancel.data.into_json().expect("json");
    assert_eq!(cancel["cancelScheduledSend"]["state"], "CANCELLED");

    let sent = schema
        .execute(
            async_graphql::Request::new(
                r#"
                mutation {
                  sendMessage(input: {
                    accountId: "ignored"
                    to: ["friend@example.com"]
                    cc: []
                    bcc: []
                    subject: "immediate"
                    body: { text: "immediate" }
                    sendAndArchive: false
                    idempotencyKey: "send-retract-1"
                  }) { row { id } }
                }
                "#,
            )
            .data(AuthAccount(account_id)),
        )
        .await;
    assert!(sent.errors.is_empty(), "{:?}", sent.errors);
    let sent = sent.data.into_json().expect("json");
    let sent_id = sent["sendMessage"]["row"]["id"]
        .as_str()
        .unwrap()
        .to_string();
    let retract = schema
        .execute(
            async_graphql::Request::new(format!(
                r#"mutation {{ retractSend(id: "{sent_id}", idempotencyKey: "retract-1") {{ state }} }}"#
            ))
            .data(AuthAccount(account_id)),
        )
        .await;
    assert!(
        !retract.errors.is_empty(),
        "retract must fail without a grace hold"
    );
}

fn person(name: Option<&str>, email: &str) -> ParticipantData {
    ParticipantData {
        name: name.map(str::to_string),
        email: email.to_string(),
    }
}

/// One cached message in a thread of its own, `days_ago` days old.
fn mail(
    account_id: uuid::Uuid,
    id: &str,
    from: ParticipantData,
    to: Vec<ParticipantData>,
    cc: Vec<ParticipantData>,
    days_ago: i64,
) -> NewMessage {
    NewMessage {
        account_id,
        provider_message_id: id.to_string(),
        provider_thread_id: format!("thread-{id}"),
        from,
        to,
        cc,
        subject: "Hello".to_string(),
        snippet: "Hello".to_string(),
        body_json: None,
        received_at: Utc::now() - Duration::days(days_ago),
        unread: false,
        has_attachments: false,
        attachments: Vec::new(),
        provider_label_ids: Vec::new(),
    }
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn contacts_put_the_people_written_to_first() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let store = &backend.store;
    store
        .set_send_as(
            account_id,
            &[
                SendAs {
                    email: "noor@example.com".to_string(),
                    name: None,
                    is_default: true,
                    signature: None,
                },
                SendAs {
                    email: "hello@example.org".to_string(),
                    name: None,
                    is_default: false,
                    signature: None,
                },
            ],
        )
        .await
        .expect("send-as");
    let me = || person(None, "noor@example.com");

    let mut messages = vec![
        // Heard from often, never written to.
        mail(
            account_id,
            "news-1",
            person(Some("Newsletter"), "news@example.com"),
            vec![me()],
            Vec::new(),
            1,
        ),
        mail(
            account_id,
            "news-2",
            person(Some("Newsletter"), "news@example.com"),
            vec![me()],
            Vec::new(),
            3,
        ),
        mail(
            account_id,
            "news-3",
            person(None, "news@example.com"),
            vec![me()],
            Vec::new(),
            4,
        ),
        // Written to once, long ago, under another spelling; heard from since.
        mail(
            account_id,
            "to-ada",
            me(),
            vec![person(Some("Ada"), "ADA@Example.com")],
            vec![person(None, "bob@example.com")],
            10,
        ),
        mail(
            account_id,
            "from-ada",
            person(Some("Ada Lovelace"), "ada@example.com"),
            vec![me()],
            vec![person(Some("Grace"), "grace@example.com")],
            5,
        ),
        // Written to twice, once from an alias, which is also not a contact.
        mail(
            account_id,
            "to-bob",
            person(None, "Hello@Example.org"),
            vec![
                person(Some("Bob Builder"), "bob@example.com"),
                person(None, "noor@example.com"),
            ],
            Vec::new(),
            6,
        ),
        mail(
            account_id,
            "to-alias",
            me(),
            vec![person(Some("Me"), "hello@example.org")],
            Vec::new(),
            2,
        ),
        mail(
            account_id,
            "to-ghost",
            me(),
            vec![person(None, "ghost@example.com")],
            Vec::new(),
            2,
        ),
    ];
    let other = store
        .upsert_account("other@example.com", "other@example.com")
        .await
        .expect("other account");
    messages.push(mail(
        other.id,
        "to-stranger",
        person(None, "other@example.com"),
        vec![person(None, "stranger@example.com")],
        Vec::new(),
        1,
    ));
    for message in messages {
        store.upsert_message(message).await.expect("message");
    }
    store
        .soft_delete_thread(account_id, "thread-to-ghost")
        .await
        .expect("delete")
        .expect("thread");

    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));
    let contacts = schema
        .execute(
            async_graphql::Request::new("{ contacts { name email } }")
                .data(AuthAccount(account_id)),
        )
        .await;
    assert!(contacts.errors.is_empty(), "{:?}", contacts.errors);
    assert_eq!(
        contacts.data.into_json().expect("json")["contacts"],
        serde_json::json!([
            { "name": "Bob Builder", "email": "bob@example.com" },
            { "name": "Ada Lovelace", "email": "ada@example.com" },
            { "name": "Newsletter", "email": "news@example.com" }
        ])
    );

    let first = schema
        .execute(
            async_graphql::Request::new("{ contacts(limit: 1) { email } }")
                .data(AuthAccount(account_id)),
        )
        .await;
    assert!(first.errors.is_empty(), "{:?}", first.errors);
    assert_eq!(
        first.data.into_json().expect("json")["contacts"],
        serde_json::json!([{ "email": "bob@example.com" }])
    );
}

#[tokio::test]
async fn viewer_gives_the_picture_kept_at_sign_in() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));
    let asked = || async {
        let response = schema
            .execute(
                async_graphql::Request::new("{ viewer { pictureUrl } }")
                    .data(AuthAccount(account_id)),
            )
            .await;
        assert!(response.errors.is_empty(), "{:?}", response.errors);
        response.data.into_json().expect("json")["viewer"]["pictureUrl"].clone()
    };
    assert_eq!(asked().await, serde_json::Value::Null);

    let picture = "https://lh3.googleusercontent.com/a/abc=s96-c";
    backend
        .store
        .set_account_picture(account_id, Some(picture))
        .await
        .expect("keep picture");
    assert_eq!(asked().await, serde_json::json!(picture));

    backend
        .store
        .set_account_picture(account_id, None)
        .await
        .expect("forget picture");
    assert_eq!(asked().await, serde_json::Value::Null);
}

#[tokio::test]
async fn viewer_says_when_google_must_be_signed_in_again() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let store = backend.store.clone();
    let account = store
        .account_by_id(account_id)
        .await
        .expect("read account")
        .expect("account");
    let soon = Utc::now() + Duration::hours(1);
    store
        .save_tokens(&account, Some("refresh"), Some("access"), Some(soon), &[])
        .await
        .expect("tokens");
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));
    let asked = || async {
        let response = schema
            .execute(
                async_graphql::Request::new("{ viewer { needsReconnect } }")
                    .data(AuthAccount(account_id)),
            )
            .await;
        assert!(response.errors.is_empty(), "{:?}", response.errors);
        response.data.into_json().expect("json")["viewer"]["needsReconnect"]
            .as_bool()
            .expect("bool")
    };
    assert!(!asked().await, "a working sign-in needs nothing");

    store.mark_reconnect_needed(account_id).await.expect("mark");
    assert!(asked().await, "a refused sign-in is reported");

    // Tokens saved without a refresh token are not a new sign-in.
    store
        .save_tokens(&account, None, Some("access"), Some(soon), &[])
        .await
        .expect("tokens");
    assert!(asked().await, "still refused");

    store
        .save_tokens(&account, Some("fresh"), Some("access"), Some(soon), &[])
        .await
        .expect("tokens");
    assert!(!asked().await, "a new sign-in clears it");

    store.mark_reconnect_needed(account_id).await.expect("mark");
    store
        .save_access_token(&account, "access", soon)
        .await
        .expect("access token");
    assert!(!asked().await, "a refresh that worked clears it");
}

#[tokio::test]
async fn deleting_an_account_erases_what_is_kept_for_it_and_nobody_elses() {
    let Some((backend, account_id, _guard)) = backend().await else {
        return;
    };
    let store = backend.store.clone();
    let other = store
        .upsert_account("other@example.com", "other@example.com")
        .await
        .expect("other account");
    for (owner, thread) in [(account_id, "mine"), (other.id, "theirs")] {
        store
            .upsert_message(mail(
                owner,
                thread,
                person(None, "sender@example.com"),
                vec![person(None, "noor@example.com")],
                Vec::new(),
                1,
            ))
            .await
            .expect("message");
    }
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend.clone()));

    let deleted = schema
        .execute(
            async_graphql::Request::new("mutation { deleteAccount }").data(AuthAccount(account_id)),
        )
        .await;
    assert!(deleted.errors.is_empty(), "{:?}", deleted.errors);
    assert_eq!(
        deleted.data.into_json().expect("json")["deleteAccount"],
        true
    );

    let left: Vec<(String, i64)> = sqlx::query_as(
        r#"
        SELECT 'accounts', count(*) FROM accounts
        UNION ALL SELECT 'threads', count(*) FROM threads
        UNION ALL SELECT 'messages', count(*) FROM messages
        ORDER BY 1
        "#,
    )
    .fetch_all(store.pool())
    .await
    .expect("counts");
    // The other account's one of each, and nothing of the deleted one.
    for (table, rows) in &left {
        assert_eq!(*rows, 1, "{table}");
    }
    assert!(
        store
            .account_by_id(account_id)
            .await
            .expect("lookup")
            .is_none()
    );
    assert!(
        store
            .account_by_id(other.id)
            .await
            .expect("lookup")
            .is_some()
    );
}

#[tokio::test]
async fn anonymous_requests_are_rejected_when_a_backend_is_configured() {
    let Some((backend, _account_id, _guard)) = backend().await else {
        return;
    };
    let schema = build_schema_with_backend(EventBus::new(32), 0, Some(backend));
    let response = schema
        .execute(async_graphql::Request::new("{ viewer { email } }"))
        .await;
    assert!(!response.errors.is_empty());
}
