//! End-to-end mailbox pipeline against a local Gmail HTTP mock.
//!
//! Pub/Sub push (`history.list`) → message fetch → encrypted Postgres cache →
//! GraphQL `listPatches` subscription. Opt in with `TEST_DATABASE_URL`.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use axum::body::Bytes;
use axum::extract::Path;
use axum::extract::Query;
use axum::http::Method;
use axum::http::StatusCode;
use axum::http::Uri;
use axum::response::Response;
use axum::routing::{get, post};
use axum::{Json, Router};
use chrono::{Duration, Utc};
use futures::StreamExt;
use minus_sync::backend::{AuthAccount, Backend};
use minus_sync::calendar_write::NOT_ALLOWED;
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::gmail::CALENDAR_EVENTS_SCOPE;
use minus_sync::gmail::CALENDAR_SCOPE;
use minus_sync::gmail::{GmailClient, b64url_encode};
use minus_sync::graphql::build_schema_with_backend;
use minus_sync::services::Store;
use minus_sync::sync::SyncService;
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;
use std::collections::HashMap;
use std::env;
use std::sync::Mutex;
use std::sync::atomic::AtomicU64;
use tokio::net::TcpListener;
use tokio::sync::Notify;
use tokio::time;

/// Where the mock says the mailbox stands.
static PROFILE_HISTORY: AtomicU64 = AtomicU64::new(100);

/// What the mock was asked to change in the calendar: method, address, body.
static CALENDAR_WRITES: Mutex<Vec<(String, String, Value)>> = Mutex::new(Vec::new());

/// Stands in for Google's event endpoints. A new event comes back as sent,
/// with an id; an existing one is an invitation the account has not answered.
async fn calendar_event_mock(method: Method, uri: Uri, body: Bytes) -> Response {
    use axum::response::IntoResponse;

    let sent: Value = serde_json::from_slice(&body).unwrap_or(Value::Null);
    CALENDAR_WRITES.lock().expect("writes").push((
        method.to_string(),
        uri.to_string(),
        sent.clone(),
    ));
    let mut invitation = json!({
        "id": "invite1",
        "summary": "Planning",
        "start": { "dateTime": "2026-12-22T14:00:00Z", "timeZone": "Europe/Lisbon" },
        "end": { "dateTime": "2026-12-22T15:00:00Z", "timeZone": "Europe/Lisbon" },
        "organizer": { "email": "friend@example.com" },
        "attendees": [
            { "email": "friend@example.com", "organizer": true, "responseStatus": "accepted" },
            { "email": "noor@example.com", "self": true, "responseStatus": "needsAction" }
        ]
    });
    match method.as_str() {
        "POST" => {
            let mut created = sent;
            created["id"] = json!("new1");
            Json(created).into_response()
        }
        "PATCH" => {
            if let Some(attendees) = sent.get("attendees") {
                invitation["attendees"] = attendees.clone();
            }
            Json(invitation).into_response()
        }
        "DELETE" => StatusCode::NO_CONTENT.into_response(),
        _ => Json(invitation).into_response(),
    }
}

/// How often the mock was asked for the whole of thread `t2`.
static T2_THREAD_READS: AtomicUsize = AtomicUsize::new(0);

/// A message with one attachment Gmail serves by id and one it inlines.
fn message_with_attachments(id: &str, body: &str) -> Value {
    let mut message = message_json(id, "t7", "Old invoice", body);
    message["payload"] = json!({
        "mimeType": "multipart/mixed",
        "headers": message["payload"]["headers"].clone(),
        "parts": [
            { "mimeType": "text/plain", "filename": "",
              "body": { "data": b64url_encode(body.as_bytes()) } },
            { "mimeType": "application/pdf", "filename": "report.pdf",
              "body": { "attachmentId": "fresh-id", "size": 11 } },
            { "mimeType": "text/plain", "filename": "note.txt",
              "body": { "data": b64url_encode(b"inline note"), "size": 11 } }
        ]
    });
    message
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

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
async fn spawn_gmail_mock() -> String {
    let app =
        Router::new()
            .route(
                "/gmail/v1/users/me/profile",
                get(|| async {
                    Json(json!({
                        "emailAddress": "noor@example.com",
                        "historyId": PROFILE_HISTORY.load(Ordering::SeqCst).to_string()
                    }))
                }),
            )
            .route(
                "/gmail/v1/users/me/settings/sendAs",
                get(|| async {
                    Json(json!({
                        "sendAs": [
                            {
                                "sendAsEmail": "noor@example.com",
                                "displayName": "",
                                "signature": "<div dir=\"ltr\"><div>Noor Example</div><div>Example &amp; Co<br></div></div>",
                                "isDefault": true,
                                "isPrimary": true
                            },
                            {
                                "sendAsEmail": "hello@example.org",
                                "displayName": "Noor \"N\" Example",
                                "signature": "<div><br></div>",
                                "isDefault": false,
                                "verificationStatus": "accepted"
                            },
                            {
                                "sendAsEmail": "pending@example.org",
                                "isDefault": false,
                                "verificationStatus": "pending"
                            }
                        ]
                    }))
                }),
            )
            .route(
                "/gmail/v1/users/me/labels",
                get(|| async {
                    Json(json!({
                        "labels": [
                            { "id": "INBOX", "name": "INBOX", "type": "system" }
                        ]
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
                get(
                    |Path(id): Path<String>| async move {
                        if id == "m7" {
                            return Json(message_with_attachments(&id, "invoice body one"));
                        }
                        if id == "m8" {
                            return Json(message_json(&id, "t7", "Old invoice", "invoice body two"));
                        }
                        Json(message_json(
                            &id,
                            "t2",
                            "Pipeline delivery",
                            "secret pipeline body",
                        ))
                    },
                ),
            )
            .route(
                "/gmail/v1/users/me/messages/{id}/attachments/{attachment}",
                get(
                    |Path((_, attachment)): Path<(
                        String,
                        String,
                    )>| async move {
                        // Gmail hands out a new id on each read; only the
                        // latest one works.
                        if attachment == "fresh-id" {
                            Json(json!({ "data": b64url_encode(b"%PDF report") }))
                        } else {
                            Json(json!({}))
                        }
                    },
                ),
            )
            .route(
                "/gmail/v1/users/me/messages",
                get(
                    |Query(params): Query<
                        HashMap<String, String>,
                    >| async move {
                        // Only the search this test sends finds anything.
                        if params.get("q").map(String::as_str) == Some("old invoice") {
                            Json(json!({ "messages": [
                            { "id": "m7", "threadId": "t7" },
                            { "id": "m8", "threadId": "t7" }
                        ] }))
                        } else {
                            Json(json!({}))
                        }
                    },
                ),
            )
            .route(
                "/gmail/v1/users/me/threads/{id}",
                get(
                    |Path(id): Path<String>| async move {
                        if id == "t2" {
                            // The message the push delivered, and a reply the
                            // account sent that no push or index mentioned.
                            T2_THREAD_READS.fetch_add(1, Ordering::SeqCst);
                            let received = message_json(
                                "m2",
                                "t2",
                                "Pipeline delivery",
                                "secret pipeline body",
                            );
                            let mut reply =
                                message_json("m3", "t2", "Re: Pipeline delivery", "my reply");
                            reply["labelIds"] = json!(["SENT"]);
                            reply["internalDate"] = json!("1760000060000");
                            reply["payload"]["headers"][0]["value"] =
                                json!("Noor <noor@example.com>");
                            return Json(json!({ "id": id, "messages": [received, reply] }));
                        }
                        let mut first = message_with_attachments("m7", "invoice body one");
                        first["labelIds"] = json!(["CATEGORY_UPDATES"]);
                        let mut second = message_json("m8", &id, "Old invoice", "invoice body two");
                        second["labelIds"] = json!(["CATEGORY_UPDATES"]);
                        Json(json!({ "id": id, "messages": [first, second] }))
                    },
                ),
            )
            .route(
                "/gmail/v1/users/me/watch",
                post(|| async { Json(json!({})) }),
            )
            .route(
                "/calendar/v3/users/me/calendarList",
                get(|| async {
                    Json(json!({ "items": [
                        { "id": "noor@example.com", "summary": "noor@example.com",
                          "primary": true, "selected": true, "backgroundColor": "#9fe1e7" },
                        { "id": "unticked", "summary": "Not shown" }
                    ] }))
                }),
            )
            .route(
                "/calendar/v3/calendars/{id}/events",
                get(
                    |Path(id): Path<String>,
                     Query(params): Query<
                        HashMap<String, String>,
                    >| async move {
                        // Only the ticked calendar is asked, for the range
                        // the query named, with repeats expanded.
                        if id != "noor@example.com"
                            || params.get("timeMin").map(String::as_str)
                                != Some("2026-12-21T00:00:00Z")
                            || params.get("singleEvents").map(String::as_str) != Some("true")
                        {
                            return Json(json!({ "items": [] }));
                        }
                        Json(json!({ "items": [
                            { "id": "standup", "summary": "Standup",
                              "start": { "dateTime": "2026-12-21T09:30:00Z" },
                              "end": { "dateTime": "2026-12-21T09:45:00Z" } },
                            { "id": "offsite", "summary": "Offsite",
                              "start": { "date": "2026-12-21" },
                              "end": { "date": "2026-12-23" } }
                        ] }))
                    },
                )
                .post(calendar_event_mock),
            )
            .route(
                "/calendar/v3/calendars/{id}/events/{event}",
                get(calendar_event_mock)
                    .patch(calendar_event_mock)
                    .delete(calendar_event_mock),
            );

    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock");
    let address = listener.local_addr().expect("mock address");
    tokio::spawn(async move {
        axum::serve(listener, app).await.expect("mock server");
    });
    format!("http://{address}")
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn pubsub_push_updates_the_encrypted_cache_and_publishes_a_live_patch() {
    use std::time::Duration as StdDuration;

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

    let gmail_config = GmailConfig {
        client_id: "test-client".to_string(),
        client_secret: None,
        redirect_uri: "http://localhost/oauth/google/callback".to_string(),
        pubsub_topic: Some("projects/test/topics/gmail".to_string()),
        pubsub_verification_token: Some("test-token".to_string()),
    };
    let api_base = spawn_gmail_mock().await;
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
    let mut stream = Box::pin(
        schema.execute_stream(
            async_graphql::Request::new("subscription { listPatches { upserts { subject } } }")
                .data(AuthAccount(account.id)),
        ),
    );

    let push = {
        let backend = backend.clone();
        async move {
            time::sleep(StdDuration::from_millis(100)).await;
            SyncService::new(backend)
                .handle_push("noor@example.com", "102")
                .await
                .expect("push");
        }
    };
    let (event, ()) = tokio::join!(
        async {
            time::timeout(StdDuration::from_secs(5), stream.next())
                .await
                .expect("subscription timed out")
                .expect("stream ended")
        },
        push
    );
    assert!(event.errors.is_empty(), "{:?}", event.errors);
    let json = event.data.into_json().expect("json");
    assert_eq!(
        json["listPatches"]["upserts"][0]["subject"],
        "Pipeline delivery"
    );

    let cached: (String, Vec<u8>) = sqlx::query_as(
        "SELECT provider_message_id, body_ciphertext FROM messages WHERE account_id = $1",
    )
    .bind(account.id)
    .fetch_one(&pool)
    .await
    .expect("cached message");
    assert_eq!(cached.0, "m2");
    assert!(cached.1.starts_with(b"MNS1"));
    assert!(
        !cached
            .1
            .windows(b"secret pipeline body".len())
            .any(|window| window == b"secret pipeline body")
    );

    // The push cached one message of the conversation. Opening the thread
    // asks Gmail for all of it, once, so the account's own reply is there.
    let (pipeline_thread,): (uuid::Uuid,) = sqlx::query_as(
        "SELECT id FROM threads WHERE account_id = $1 AND provider_thread_id = 't2'",
    )
    .bind(account.id)
    .fetch_one(&pool)
    .await
    .expect("thread");
    for _ in 0..2 {
        let opened = schema
            .execute(
                async_graphql::Request::new(format!(
                    r#"{{ thread(id: "{pipeline_thread}") {{ messages {{ from {{ email }} }} }} }}"#
                ))
                .data(AuthAccount(account.id)),
            )
            .await;
        assert!(opened.errors.is_empty(), "{:?}", opened.errors);
        let opened = opened.data.into_json().expect("json");
        let senders: Vec<String> = opened["thread"]["messages"]
            .as_array()
            .expect("messages")
            .iter()
            .map(|message| {
                message["from"]["email"]
                    .as_str()
                    .unwrap_or_default()
                    .to_string()
            })
            .collect();
        assert_eq!(senders, ["friend@example.com", "noor@example.com"]);
    }
    assert_eq!(
        T2_THREAD_READS.load(Ordering::SeqCst),
        1,
        "Gmail is asked for the thread once"
    );

    // Search reaches mail that was never indexed, caches what matched, and
    // returns the thread once however many of its messages did. Opening it
    // reads the rest.
    let search = schema
        .execute(
            async_graphql::Request::new(
                r#"{ search(query: "old invoice") { totalEstimate threads { id subject messageCount } } }"#,
            )
            .data(AuthAccount(account.id)),
        )
        .await;
    assert!(search.errors.is_empty(), "{:?}", search.errors);
    let found = search.data.into_json().expect("json");
    assert_eq!(found["search"]["totalEstimate"], 1);
    assert_eq!(found["search"]["threads"][0]["subject"], "Old invoice");
    assert_eq!(found["search"]["threads"][0]["messageCount"], 2);
    let thread_id = found["search"]["threads"][0]["id"]
        .as_str()
        .expect("id")
        .to_string();
    let opened = schema
        .execute(
            async_graphql::Request::new(format!(
                r#"{{ thread(id: "{thread_id}") {{ messages {{ bodyText }} }} }}"#
            ))
            .data(AuthAccount(account.id)),
        )
        .await;
    assert!(opened.errors.is_empty(), "{:?}", opened.errors);
    let opened = opened.data.into_json().expect("json");
    assert_eq!(
        opened["thread"]["messages"]
            .as_array()
            .expect("messages")
            .len(),
        2
    );

    // A search Gmail has no match for returns nothing, not the cache.
    let nothing = schema
        .execute(
            async_graphql::Request::new(r#"{ search(query: "Pipeline") { totalEstimate } }"#)
                .data(AuthAccount(account.id)),
        )
        .await;
    assert!(nothing.errors.is_empty(), "{:?}", nothing.errors);
    assert_eq!(
        nothing.data.into_json().expect("json")["search"]["totalEstimate"],
        0
    );

    // Attachments are read from Gmail on request, by a fresh id, and only
    // for the account that owns them.
    let service = SyncService::new(backend.clone());
    // Their names are sealed in the table, so they are read the way the
    // apps read them: with the thread.
    let stored: Vec<(Vec<u8>,)> = sqlx::query_as(
        r#"
        SELECT a.sealed FROM attachments a
        JOIN messages m ON m.id = a.message_id
        WHERE m.provider_message_id = 'm7'
        "#,
    )
    .fetch_all(&pool)
    .await
    .expect("attachment rows");
    assert_eq!(stored.len(), 2);
    for (sealed,) in &stored {
        assert!(sealed.starts_with(b"MNS1"));
    }
    let (m7_thread,): (uuid::Uuid,) =
        sqlx::query_as("SELECT thread_id FROM messages WHERE provider_message_id = 'm7'")
            .fetch_one(&pool)
            .await
            .expect("m7 thread");
    let attachments: Vec<(uuid::Uuid, String)> = backend
        .store
        .thread_full(account.id, m7_thread)
        .await
        .expect("thread")
        .expect("found")
        .messages
        .into_iter()
        .flat_map(|message| message.attachments)
        .map(|attachment| {
            (
                uuid::Uuid::parse_str(attachment.id.as_str()).expect("uuid"),
                attachment.filename,
            )
        })
        .collect();
    assert_eq!(
        attachments
            .iter()
            .map(|row| row.1.as_str())
            .collect::<Vec<_>>(),
        vec!["note.txt", "report.pdf"]
    );
    let note = service
        .attachment(account.id, attachments[0].0)
        .await
        .expect("inline attachment")
        .expect("found");
    assert_eq!(note.bytes, b"inline note");
    let report = service
        .attachment(account.id, attachments[1].0)
        .await
        .expect("remote attachment")
        .expect("found");
    assert_eq!(report.bytes, b"%PDF report");
    assert_eq!(report.content_type, "application/pdf");
    assert!(
        service
            .attachment(uuid::Uuid::new_v4(), attachments[1].0)
            .await
            .expect("other account")
            .is_none(),
        "another account cannot read it"
    );

    // Send-as: only verified addresses are offered, and only those can be
    // named as a sender.
    SyncService::new(backend.clone())
        .refresh_send_as(&account, "test-access-token")
        .await
        .expect("send-as");
    let viewer = schema
        .execute(
            async_graphql::Request::new("{ viewer { sendAs { email name isDefault signature } } }")
                .data(AuthAccount(account.id)),
        )
        .await;
    assert!(viewer.errors.is_empty(), "{:?}", viewer.errors);
    assert_eq!(
        viewer.data.into_json().expect("json")["viewer"]["sendAs"],
        json!([
            {
                "email": "noor@example.com",
                "name": null,
                "isDefault": true,
                "signature": "Noor Example\nExample & Co"
            },
            {
                "email": "hello@example.org",
                "name": "Noor \"N\" Example",
                "isDefault": false,
                "signature": null
            }
        ])
    );
    let send = |from: &'static str, key: &'static str| {
        let query = format!(
            r#"mutation {{ sendMessage(input: {{
                accountId: "{}", to: ["ada@example.com"], cc: [], bcc: [],
                subject: "Hi", body: {{ text: "Hello" }}, sendAndArchive: false,
                idempotencyKey: "{key}", from: "{from}"
            }}) {{ row {{ id }} }} }}"#,
            account.id
        );
        schema.execute(async_graphql::Request::new(query).data(AuthAccount(account.id)))
    };
    let alias = send("Hello@Example.org", "from-alias").await;
    assert!(alias.errors.is_empty(), "{:?}", alias.errors);
    let default = send("noor@example.com", "from-default").await;
    assert!(default.errors.is_empty(), "{:?}", default.errors);
    for (from, key) in [
        ("pending@example.org", "from-pending"),
        ("stranger@example.net", "from-stranger"),
    ] {
        let refused = send(from, key).await;
        assert_eq!(refused.errors.len(), 1, "{from} must be refused");
    }
    let queued: Vec<(Vec<u8>,)> = sqlx::query_as("SELECT sealed FROM outbound_queue")
        .fetch_all(&pool)
        .await
        .expect("queue rows");
    assert_eq!(queued.len(), 2);
    for (sealed,) in &queued {
        assert!(sealed.starts_with(b"MNS1"));
    }
    let stored = backend
        .store
        .queue_senders(account.id)
        .await
        .expect("queue senders");
    assert_eq!(
        stored,
        vec![
            (
                "from-alias".to_string(),
                Some("\"Noor N Example\" <hello@example.org>".to_string())
            ),
            ("from-default".to_string(), None),
        ]
    );

    // Calendar: an account that has not granted the scope is told so, and
    // Google is not asked. Once granted, the ticked calendar's events come
    // back in order, an all-day event as its dates.
    let calendar_query = r#"{ calendarEvents(from: "2026-12-21T00:00:00Z", to: "2026-12-28T00:00:00Z") {
        hasAccess canWrite calendars { id name primary color } events { title allDay start calendarId }
    } }"#;
    let before = schema
        .execute(async_graphql::Request::new(calendar_query).data(AuthAccount(account.id)))
        .await;
    assert!(before.errors.is_empty(), "{:?}", before.errors);
    assert_eq!(
        before.data.into_json().expect("json")["calendarEvents"],
        json!({ "hasAccess": false, "canWrite": false, "calendars": [], "events": [] })
    );
    backend
        .store
        .save_tokens(
            &account,
            None,
            Some("test-access-token"),
            Some(Utc::now() + Duration::hours(1)),
            &[CALENDAR_SCOPE.to_string()],
        )
        .await
        .expect("grant calendar");
    let after = schema
        .execute(async_graphql::Request::new(calendar_query).data(AuthAccount(account.id)))
        .await;
    assert!(after.errors.is_empty(), "{:?}", after.errors);
    let calendar = after.data.into_json().expect("json")["calendarEvents"].clone();
    assert_eq!(calendar["hasAccess"], true);
    assert_eq!(
        calendar["calendars"],
        json!([{
            "id": "noor@example.com", "name": "noor@example.com",
            "primary": true, "color": "#9fe1e7"
        }])
    );
    let events = calendar["events"].as_array().expect("events");
    assert_eq!(events.len(), 2);
    assert_eq!(events[0]["title"], "Offsite");
    assert_eq!(events[0]["allDay"], true);
    assert!(
        events[0]["start"]
            .as_str()
            .is_some_and(|start| start.starts_with("2026-12-21T00:00:00")),
        "{}",
        events[0]["start"]
    );
    assert_eq!(events[1]["title"], "Standup");
    assert_eq!(events[1]["allDay"], false);
    assert_eq!(events[1]["calendarId"], "noor@example.com");

    // Calendar changes need a further permission. Without it nothing is sent
    // to Google; with it an event is created in the zone the phone named,
    // an invitation is answered, and an event is deleted, and Google is told
    // to notify the people involved each time.
    assert_eq!(calendar["canWrite"], false);
    let create = r#"mutation { createCalendarEvent(input: {
        calendarId: "noor@example.com", title: "Review", allDay: false,
        start: "2026-12-21T10:00:00Z", end: "2026-12-21T11:00:00Z", timeZone: "Europe/Lisbon",
        guests: ["ada@example.com"], addMeet: false, repeat: { frequency: WEEKLY }
    }) { id title timeZone canEdit attendees { email } } }"#;
    let refused = schema
        .execute(async_graphql::Request::new(create).data(AuthAccount(account.id)))
        .await;
    assert_eq!(refused.errors.len(), 1);
    assert_eq!(refused.errors[0].message, NOT_ALLOWED);
    assert!(CALENDAR_WRITES.lock().expect("writes").is_empty());

    backend
        .store
        .save_tokens(
            &account,
            None,
            Some("test-access-token"),
            Some(Utc::now() + Duration::hours(1)),
            &[
                CALENDAR_SCOPE.to_string(),
                CALENDAR_EVENTS_SCOPE.to_string(),
            ],
        )
        .await
        .expect("allow calendar changes");
    let created = schema
        .execute(async_graphql::Request::new(create).data(AuthAccount(account.id)))
        .await;
    assert!(created.errors.is_empty(), "{:?}", created.errors);
    assert_eq!(
        created.data.into_json().expect("json")["createCalendarEvent"],
        json!({
            "id": "noor@example.com:new1", "title": "Review",
            "timeZone": "Europe/Lisbon", "canEdit": true,
            "attendees": [{ "email": "ada@example.com" }]
        })
    );
    let answered = schema
        .execute(
            async_graphql::Request::new(
                r#"mutation { respondToCalendarEvent(id: "noor@example.com:invite1", response: ACCEPTED) {
                    myResponse isOrganizer canEdit
                } }"#,
            )
            .data(AuthAccount(account.id)),
        )
        .await;
    assert!(answered.errors.is_empty(), "{:?}", answered.errors);
    assert_eq!(
        answered.data.into_json().expect("json")["respondToCalendarEvent"],
        json!({ "myResponse": "ACCEPTED", "isOrganizer": false, "canEdit": false })
    );
    let deleted = schema
        .execute(
            async_graphql::Request::new(
                r#"mutation { deleteCalendarEvent(id: "noor@example.com:new1") }"#,
            )
            .data(AuthAccount(account.id)),
        )
        .await;
    assert!(deleted.errors.is_empty(), "{:?}", deleted.errors);

    let writes = CALENDAR_WRITES.lock().expect("writes").clone();
    let calls: Vec<(&str, &str)> = writes
        .iter()
        .map(|(method, address, _)| (method.as_str(), address.as_str()))
        .collect();
    let notify = "sendUpdates=all&conferenceDataVersion=1";
    let events = "/calendar/v3/calendars/noor%40example.com/events";
    assert_eq!(
        calls,
        [
            ("POST", format!("{events}?{notify}").as_str()),
            ("GET", format!("{events}/invite1?{notify}").as_str()),
            ("PATCH", format!("{events}/invite1?{notify}").as_str()),
            ("DELETE", format!("{events}/new1?{notify}").as_str()),
        ]
    );
    assert_eq!(
        writes[0].2["start"],
        json!({ "dateTime": "2026-12-21T10:00:00Z", "timeZone": "Europe/Lisbon" })
    );
    assert_eq!(writes[0].2["recurrence"], json!(["RRULE:FREQ=WEEKLY"]));
    assert_eq!(writes[2].2["attendees"][1]["responseStatus"], "accepted");
    assert_eq!(writes[2].2["attendees"][0]["responseStatus"], "accepted");

    let token: (Vec<u8>,) = sqlx::query_as(
        "SELECT access_token_ciphertext FROM oauth_credentials WHERE account_id = $1",
    )
    .bind(account.id)
    .fetch_one(&pool)
    .await
    .expect("token");
    assert!(token.0.starts_with(b"MNS1"));
    assert!(
        !token
            .0
            .windows(b"test-access-token".len())
            .any(|window| window == b"test-access-token")
    );

    // Without a Pub/Sub topic nothing announces a change. Asking Gmail where
    // the mailbox stands finds it, takes it in, and moves the cursor; asking
    // again with nothing new does nothing.
    let service = SyncService::new(backend.clone());
    let stands_at = |pool: sqlx::PgPool| async move {
        let (at,): (Option<String>,) =
            sqlx::query_as("SELECT last_history_id FROM sync_cursors WHERE account_id = $1")
                .bind(account.id)
                .fetch_one(&pool)
                .await
                .expect("cursor");
        at
    };
    let before = stands_at(pool.clone()).await.expect("a cursor");
    PROFILE_HISTORY.store(before.parse::<u64>().expect("number"), Ordering::SeqCst);
    assert_eq!(service.poll_mailboxes().await.expect("poll"), 0);
    PROFILE_HISTORY.store(250, Ordering::SeqCst);
    assert_eq!(service.poll_mailboxes().await.expect("poll"), 1);
    assert_eq!(stands_at(pool.clone()).await.as_deref(), Some("250"));
    assert_eq!(service.poll_mailboxes().await.expect("poll"), 0);
}
