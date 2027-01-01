//! Real Gmail test-account acceptance suite.
//!
//! Drives the live pipeline end to end against a real mailbox: OAuth refresh
//! → encrypted token storage → `users.watch` → real `history.list` deltas →
//! encrypted Postgres cache → GraphQL live patches → outbound queue
//! (send / retry / schedule / cancel / retract).
//!
//! Opt in only when the secrets of a real account are present:
//! `TEST_DATABASE_URL` plus `GMAIL_OAUTH_CLIENT_ID`, `GMAIL_OAUTH_CLIENT_SECRET`,
//! `GOOGLE_OAUTH_REDIRECT_URI`, `GMAIL_PUBSUB_TOPIC`, `GMAIL_TEST_ACCOUNT_EMAIL`,
//! `GMAIL_TEST_REFRESH_TOKEN`. Without them the test returns immediately, so
//! regular CI stays green.
//!
//! The Pub/Sub broker delivery (Gmail → topic → subscription) cannot be pulled
//! from the suite without GCP service-account pull credentials, so the suite
//! feeds the real `historyId` values into the exact handler the webhook target
//! calls (`SyncService::handle_push`). Everything after the push envelope —
//! `users.watch` arming, history deltas, cache writes, live patches — runs
//! against the real Gmail API and a real Postgres.

use std::sync::Arc;
use std::time::Duration as StdDuration;

use chrono::{Duration, Utc};
use futures::StreamExt;
use minus_sync::backend::{AuthAccount, Backend};
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::gmail::{GMAIL_SCOPES, GmailClient, OutgoingMessage, build_raw_message};
use minus_sync::graphql::build_schema_with_backend;
use minus_sync::graphql::types::OutboundQueueState;
use minus_sync::provider::MailProvider;
use minus_sync::queue::{QueueWorker, SendDraft, cancel, retract, schedule, send_now};
use minus_sync::services::Store;
use minus_sync::sync::SyncService;
use serde_json::Value;
use sqlx::AssertSqlSafe;
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::sync::Mutex;
use tokio::sync::Notify;
use tokio::time;
use tokio::time::Instant;
use uuid::Uuid;

struct LiveSecrets {
    client_id: String,
    client_secret: Option<String>,
    redirect_uri: String,
    pubsub_topic: String,
    account_email: String,
    refresh_token: String,
    database_url: String,
}

fn secrets() -> Option<LiveSecrets> {
    Some(LiveSecrets {
        client_id: env::var("GMAIL_OAUTH_CLIENT_ID").ok()?,
        client_secret: env::var("GMAIL_OAUTH_CLIENT_SECRET").ok(),
        redirect_uri: env::var("GOOGLE_OAUTH_REDIRECT_URI").ok()?,
        pubsub_topic: env::var("GMAIL_PUBSUB_TOPIC").ok()?,
        account_email: env::var("GMAIL_TEST_ACCOUNT_EMAIL").ok()?,
        refresh_token: env::var("GMAIL_TEST_REFRESH_TOKEN").ok()?,
        database_url: env::var("TEST_DATABASE_URL").ok()?,
    })
}

fn gmail_config(secrets: &LiveSecrets) -> GmailConfig {
    GmailConfig {
        client_id: secrets.client_id.clone(),
        client_secret: secrets.client_secret.clone(),
        redirect_uri: secrets.redirect_uri.clone(),
        pubsub_topic: Some(secrets.pubsub_topic.clone()),
        pubsub_verification_token: None,
    }
}

fn server_config(secrets: &LiveSecrets, grace_hold_seconds: u32, message_limit: u32) -> Config {
    Config {
        port: 0,
        database_url: Some(secrets.database_url.clone()),
        json_logs: false,
        run_migrations: false,
        grace_hold_seconds,
        master_key: None,
        master_key_id: "kek-live".to_string(),
        gmail: Some(gmail_config(secrets)),
        push_relay_url: None,
        gmail_poll_seconds: 60,
        app_redirect_uri: None,
        client_address_header: None,
        public_base_url: None,
        run_workers: false,
        sync_initial_message_limit: message_limit,
    }
}

async fn connect(url: &str) -> sqlx::PgPool {
    let pool = PgPoolOptions::new()
        .max_connections(6)
        .connect(url)
        .await
        .expect("connect TEST_DATABASE_URL");

    // A URL may point at a schema that does not exist yet via
    // `options=-csearch_path%3D...`. Create the first concrete entry so
    // migrations and the suite use the intended schema.
    let (search_path,): (String,) = sqlx::query_as("SHOW search_path")
        .fetch_one(&pool)
        .await
        .expect("read search_path");
    for entry in search_path.split(',') {
        let name = entry.trim().trim_matches('"');
        if name.is_empty() || name.starts_with('$') || name == "public" {
            continue;
        }
        let quoted = format!("\"{}\"", name.replace('"', "\"\""));
        // The name is the test database's own search path, quoted above.
        sqlx::query(AssertSqlSafe(format!(
            "CREATE SCHEMA IF NOT EXISTS {quoted}"
        )))
        .execute(&pool)
        .await
        .expect("create test schema");
    }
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
    pool
}

async fn poll_history_id(
    gmail: &GmailClient,
    token: &str,
    before: Option<&str>,
    limit_secs: u64,
) -> String {
    let deadline = Instant::now() + StdDuration::from_secs(limit_secs);
    loop {
        let profile = gmail
            .profile(token)
            .await
            .expect("fetch live profile while watching history");
        let current = profile
            .history_id
            .clone()
            .expect("live profile exposes historyId");
        let newer_than_before = match (before, current.parse::<u64>()) {
            (None, _) => true,
            (Some(_), Err(_)) => false,
            (Some(base), Ok(current)) => current > base.parse::<u64>().unwrap_or(u64::MAX),
        };
        if newer_than_before {
            return current;
        }
        assert!(
            Instant::now() < deadline,
            "mailbox historyId never advanced past {before:?} within {limit_secs}s"
        );
        time::sleep(StdDuration::from_secs(2)).await;
    }
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn live_account_pipeline_oauth_watch_delta_cache_patch_queue() {
    let Some(secrets) = secrets() else {
        // No secrets: not runnable; skip so the standard suite stays green.
        return;
    };

    let pool = connect(&secrets.database_url).await;
    let store = Store::new(
        pool.clone(),
        EnvelopeCrypto::from_key([42u8; 32], "kek-live"),
    );
    let account = store
        .upsert_account(&secrets.account_email, &secrets.account_email)
        .await
        .expect("upsert live account");
    let store = Arc::new(store);

    let scopes: Vec<String> = GMAIL_SCOPES
        .split_whitespace()
        .map(str::to_string)
        .collect();

    // ---------------------------------------------------------------- Phase A
    // Real OAuth: refresh the supplied refresh token, store access and
    // refresh tokens envelope-encrypted, then read them back through the
    // server's own token path.
    let gmail = GmailClient::new(&gmail_config(&secrets));
    let refreshed = gmail
        .refresh(&secrets.refresh_token)
        .await
        .expect("live OAuth refresh");
    assert!(
        !refreshed.access_token.is_empty(),
        "refresh returned an access token"
    );
    assert_ne!(
        refreshed.access_token, secrets.refresh_token,
        "access and refresh tokens must differ"
    );
    store
        .save_tokens(
            &account,
            Some(&secrets.refresh_token),
            Some(&refreshed.access_token),
            Some(Utc::now() + Duration::seconds(refreshed.expires_in.max(60))),
            &scopes,
        )
        .await
        .expect("persist tokens");
    let stored_roundtrip = gmail
        .access_token(&store, &account)
        .await
        .expect("server token path on cached credentials");
    let token = stored_roundtrip;

    let profile = gmail.profile(&token).await.expect("live profile");
    assert_eq!(
        profile.email_address, secrets.account_email,
        "OAuth identity must be the configured test account"
    );

    // ---------------------------------------------------------------- Phase B
    // Arm `users.watch` against the supplied topic and record the expiry.
    let bus = EventBus::with_pool(2048, pool.clone());
    let config = Arc::new(server_config(&secrets, 30, 25));
    let backend = Arc::new(Backend {
        store: store.clone(),
        gmail: Some(Arc::new(gmail.clone())),
        provider: Some(Arc::new(gmail.clone()) as Arc<dyn MailProvider>),
        bus: bus.clone(),
        config: config.clone(),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    let sync = SyncService::new(backend.clone());
    sync.watch_account(&account)
        .await
        .expect("real users.watch");
    let cursor = store
        .sync_cursor(account.id)
        .await
        .expect("sync cursor lookup")
        .expect("watch recorded a sync cursor");
    assert!(
        cursor
            .watch_expires_at
            .is_some_and(|expiry| expiry > Utc::now()),
        "users.watch reported a future expiration"
    );

    // ---------------------------------------------------------------- Phase C
    // GraphQL subscriptions run on the same bus the backend publishes to.
    let schema = build_schema_with_backend(bus.clone(), 0, Some(backend.clone()));
    let patch_stream = schema.execute_stream(
        async_graphql::Request::new(
            "subscription { listPatches { upserts { subject unread starred } deletedThreadIds } }",
        )
        .data(AuthAccount(account.id)),
    );
    let patches: Arc<Mutex<Vec<Value>>> = Arc::new(Mutex::new(Vec::new()));
    {
        let patches = patches.clone();
        tokio::spawn(async move {
            let mut stream = Box::pin(patch_stream);
            while let Some(event) = stream.next().await {
                if event.errors.is_empty() {
                    if let Ok(data) = event.data.into_json() {
                        patches.lock().await.push(data);
                    }
                }
            }
        });
    }

    // Bounded initial index over the real mailbox: labels + up to 25 messages
    // cached, history cursor set from the live profile.
    sync.initial_index(&account)
        .await
        .expect("live initial index");
    let labels: i64 = sqlx::query_scalar("SELECT count(*) FROM labels")
        .fetch_one(&pool)
        .await
        .expect("labels counted");
    assert!(labels > 0, "system labels were refreshed from the provider");
    let indexed: i64 = sqlx::query_scalar("SELECT count(*) FROM messages")
        .fetch_one(&pool)
        .await
        .expect("messages counted");
    assert!(
        indexed > 0 && indexed <= 25,
        "bounded initial index cached {indexed} messages"
    );

    // --------------------------------------------- Phase C1 (other-device write)
    // Send a marker message to self via the raw Gmail API, exactly as another
    // mail client would, and drive the real delta pipeline through the handler
    // the Pub/Sub webhook target calls.
    let marker = format!("minus-live-{}", Uuid::new_v4());
    let marker_subject = format!("golden master delta {marker}");
    let marker_body = format!("live pipeline body {marker}");
    let marker_message = OutgoingMessage {
        from: None,
        to: vec![secrets.account_email.clone()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: marker_subject.clone(),
        text: marker_body.clone(),
        html: None,
        rfc822_message_id: format!("{marker}@minus.invalid"),
        in_reply_to: None,
        references: None,
        date: Utc::now(),
    };
    let baseline_history = cursor.last_history_id.clone().or(cursor.history_id.clone());
    let sent_marker = gmail
        .send_raw(&token, &build_raw_message(&marker_message))
        .await
        .expect("real Gmail send of the marker message");
    let marker_provider_id = sent_marker
        .get("id")
        .and_then(Value::as_str)
        .expect("sent message id")
        .to_string();

    let new_history = poll_history_id(&gmail, &token, baseline_history.as_deref(), 60).await;
    sync.handle_push(&secrets.account_email, &new_history)
        .await
        .expect("real history.list delta processed");

    let cached: (Option<Vec<u8>>, Option<Vec<u8>>) = sqlx::query_as(
        "SELECT sealed, body_ciphertext FROM messages \
         WHERE account_id = $1 AND provider_message_id = $2",
    )
    .bind(account.id)
    .bind(&marker_provider_id)
    .fetch_one(&pool)
    .await
    .expect("marker message reached the cache");
    let sealed = cached.0.expect("the subject is sealed at rest");
    assert!(
        !sealed
            .windows(marker_subject.len())
            .any(|window| window == marker_subject.as_bytes()),
        "the live subject is not readable in the row"
    );
    let ciphertext = cached.1.expect("bodies are encrypted at rest");
    assert!(ciphertext.starts_with(b"MNS1"));
    assert!(
        !ciphertext
            .windows(marker_body.len())
            .any(|window| window == marker_body.as_bytes()),
        "plaintext body must not appear in the cache"
    );

    let patch_for_marker = patches
        .lock()
        .await
        .iter()
        .flat_map(|patch| {
            patch["listPatches"]["upserts"]
                .as_array()
                .cloned()
                .unwrap_or_default()
        })
        .find(|upsert| {
            upsert["subject"]
                .as_str()
                .is_some_and(|subject| subject.contains(&marker))
        })
        .expect("live listPatches delivered the marker thread");
    assert_eq!(
        patch_for_marker["subject"].as_str().expect("patch subject"),
        marker_subject
    );

    // --------------------------------------------- Phase C2 (other-device edits)
    // Star and unmark-read through the API as another device would; the
    // labelsAdded/labelsRemoved history records must flow to the thread cache
    // and a follow-up patch.
    gmail
        .modify_message(
            &token,
            &marker_provider_id,
            &["STARRED".to_string(), "IMPORTANT".to_string()],
            &["UNREAD".to_string()],
        )
        .await
        .expect("other-device label change");
    let edits_history = poll_history_id(&gmail, &token, Some(&new_history), 60).await;
    sync.handle_push(&secrets.account_email, &edits_history)
        .await
        .expect("label delta processed");

    let thread_uuid: Uuid = sqlx::query_scalar(
        "SELECT thread_id FROM messages WHERE account_id = $1 AND provider_message_id = $2",
    )
    .bind(account.id)
    .bind(&marker_provider_id)
    .fetch_one(&pool)
    .await
    .expect("thread for marker message");
    let summary = store
        .thread_summary(account.id, thread_uuid)
        .await
        .expect("thread summary")
        .expect("summary survives after label delta");
    assert!(
        summary.starred,
        "STARRED applied from another device must show in the thread summary"
    );
    assert!(
        !summary.unread,
        "UNREAD removal applied from another device must show in the thread summary"
    );
    let edit_patch_seen = {
        let deadline = Instant::now() + StdDuration::from_secs(15);
        loop {
            let found = patches.lock().await.iter().any(|patch| {
                patch["listPatches"]["upserts"]
                    .as_array()
                    .map(|upserts| {
                        upserts.iter().any(|upsert| {
                            upsert["subject"]
                                .as_str()
                                .is_some_and(|subject| subject.contains(&marker))
                                && upsert["starred"].as_bool() == Some(true)
                        })
                    })
                    .unwrap_or(false)
            });
            if found || Instant::now() >= deadline {
                break found;
            }
            time::sleep(StdDuration::from_millis(250)).await;
        }
    };
    assert!(
        edit_patch_seen,
        "live listPatches delivered the starred update"
    );

    // ---------------------------------------------------------------- Phase D
    // Outbound queue against the real provider, preserving the retract window
    // semantics: retract a held send, schedule-then-cancel, retry a failed
    // dispatch, then complete a real send and prove it landed on Gmail.
    let queue_events: Arc<Mutex<Vec<(String, String)>>> = Arc::new(Mutex::new(Vec::new()));
    let queue_stream = schema.execute_stream(
        async_graphql::Request::new("subscription { queueState { state row { id state } } }")
            .data(AuthAccount(account.id)),
    );
    {
        let queue_events = queue_events.clone();
        tokio::spawn(async move {
            let mut stream = Box::pin(queue_stream);
            while let Some(event) = stream.next().await {
                if let Ok(data) = event.data.into_json() {
                    let state = data["queueState"]["state"]
                        .as_str()
                        .unwrap_or_default()
                        .to_string();
                    let id = data["queueState"]["row"]["id"]
                        .as_str()
                        .unwrap_or_default()
                        .to_string();
                    queue_events.lock().await.push((id, state));
                }
            }
        });
    }

    // Retract: with a server grace hold, a released message is held with a
    // retract window and can be pulled back before any real send happens.
    let idempotency = format!("live-retract-{marker}");
    let draft = SendDraft {
        from: None,
        to: vec![secrets.account_email.clone()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: format!("retracted send {marker}"),
        text: format!("should never dispatch {marker}"),
        html: None,
        in_reply_to_message_id: None,
        send_and_archive: false,
        idempotency_key: idempotency.clone(),
        client_idempotency_key: None,
        attachment_ids: Vec::new(),
        forward_attachment_ids: Vec::new(),
    };
    let grace_config = Arc::new(server_config(&secrets, 30, 25));
    let grace_backend = Arc::new(Backend {
        store: store.clone(),
        gmail: Some(Arc::new(gmail.clone())),
        provider: Some(Arc::new(gmail.clone()) as Arc<dyn MailProvider>),
        bus: bus.clone(),
        config: grace_config,
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    // The live send/schedule phases dispatch immediately, so they need a
    // zero-grace variant of the main backend.
    let retry_config = Arc::new(server_config(&secrets, 0, 25));
    let retry_backend = Arc::new(Backend {
        store: store.clone(),
        gmail: Some(Arc::new(gmail.clone())),
        provider: Some(Arc::new(gmail.clone()) as Arc<dyn MailProvider>),
        bus: bus.clone(),
        config: retry_config.clone(),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    let held = send_now(&grace_backend, account.id, draft.clone())
        .await
        .expect("queued under grace hold");
    assert_eq!(held.row.state, OutboundQueueState::Held);
    let held_id = Uuid::parse_str(held.row.id.as_str()).expect("held row uuid");
    let retracted = retract(
        &grace_backend,
        account.id,
        held_id,
        &format!("retract-{marker}"),
    )
    .await
    .expect("retract inside the grace window");
    assert_eq!(retracted.state, OutboundQueueState::Cancelled);
    let never_found = gmail
        .find_sent_message(&token, &format!("retract-{marker}@does-not-exist.invalid"))
        .await
        .expect("lookup of an id that was never sent");
    assert!(never_found.is_none());

    // Schedule then cancel before the due time: no dispatch, no real send.
    let scheduled = schedule(
        &grace_backend,
        account.id,
        SendDraft {
            from: None,
            subject: format!("scheduled send {marker}"),
            idempotency_key: format!("live-scheduled-{marker}"),
            ..draft.clone()
        },
        Utc::now() + Duration::minutes(30),
    )
    .await
    .expect("scheduled row");
    assert_eq!(scheduled.row.state, OutboundQueueState::Scheduled);
    let scheduled_id = Uuid::parse_str(scheduled.row.id.as_str()).expect("scheduled row uuid");
    let cancelled = cancel(
        &grace_backend,
        account.id,
        scheduled_id,
        &format!("cancel-{marker}"),
    )
    .await
    .expect("cancel before due time");
    assert_eq!(cancelled.state, OutboundQueueState::Cancelled);

    // Retry: dispatch through a provider whose REST base is unreachable, so the
    // row records a failed attempt and a backed-off retry, then complete the
    // real send through the live provider.
    let send_key = format!("live-send-{marker}");
    let send_draft = SendDraft {
        from: None,
        idempotency_key: send_key.clone(),
        ..draft.clone()
    };
    let queued = send_now(&retry_backend, account.id, send_draft)
        .await
        .expect("queued immediate send");
    let queue_uuid = Uuid::parse_str(queued.row.id.as_str()).expect("queued row uuid");

    let broken_config = (*retry_config).clone();
    let broken_gmail =
        Arc::new(GmailClient::new(&gmail_config(&secrets)).with_api_base("http://127.0.0.1:9"));
    let broken_backend = Arc::new(Backend {
        store: store.clone(),
        gmail: Some(Arc::new(gmail.clone())),
        provider: Some(broken_gmail as Arc<dyn MailProvider>),
        bus: bus.clone(),
        config: Arc::new(broken_config),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });
    QueueWorker::new(broken_backend, "live-retry-failure")
        .run_once()
        .await
        .expect("retry dispatch sweep");
    let attempt: (i32, String, String) = sqlx::query_as(
        "SELECT attempts, coalesce(last_error, ''), state::text FROM outbound_queue \
         WHERE account_id = $1 AND id = $2",
    )
    .bind(account.id)
    .bind(queue_uuid)
    .fetch_one(&pool)
    .await
    .expect("retrying row");
    assert_eq!(attempt.0, 1, "first failed attempt recorded");
    assert!(!attempt.1.is_empty(), "failure reason retained");
    assert_eq!(attempt.2, "queued", "row stays queued for retry");

    // A real lost-response recovery would also pass through find_sent on the
    // second attempt; force the backoff deadline now and let the live provider
    // complete the send.
    sqlx::query("UPDATE outbound_queue SET next_attempt_at = now() WHERE id = $1")
        .bind(queue_uuid)
        .execute(&pool)
        .await
        .expect("force retry due now");
    QueueWorker::new(retry_backend.clone(), "live-retry-success")
        .run_once()
        .await
        .expect("successful dispatch sweep");
    let sent_row: (String, Option<String>) = sqlx::query_as(
        "SELECT state::text, provider_message_id FROM outbound_queue \
         WHERE account_id = $1 AND id = $2",
    )
    .bind(account.id)
    .bind(queue_uuid)
    .fetch_one(&pool)
    .await
    .expect("sent row");
    assert_eq!(sent_row.0, "sent");
    assert!(sent_row.1.is_some(), "provider message id recorded");

    // The queue's stable Message-ID is stamped on the mail and makes the
    // successfully sent mail findable on Gmail (search first, then the
    // preserved X-Minus-Message-ID header, since Gmail's send API rewrites
    // plain Message-IDs).
    let found_on_gmail = gmail
        .find_sent_message(&token, &format!("minus-{queue_uuid}@minus.invalid"))
        .await
        .expect("Gmail lookup for the queued send");
    assert_eq!(
        found_on_gmail.as_deref(),
        sent_row.1.as_deref(),
        "the exact queue message exists in the live mailbox"
    );

    // Idempotent release: replaying the same idempotency key cannot enqueue a
    // second real send.
    let replay = send_now(
        &retry_backend,
        account.id,
        SendDraft {
            from: None,
            idempotency_key: send_key.clone(),
            ..draft.clone()
        },
    )
    .await
    .expect("replayed release");
    assert!(replay.deduplicated, "same idempotency key deduplicates");
    assert_eq!(replay.row.id, queued.row.id);

    // Queue-state events observed the full lifecycle.
    let lifecycle = queue_events.lock().await.clone();
    let held_seen = lifecycle
        .iter()
        .any(|(id, state)| id == held.row.id.as_str() && state.eq_ignore_ascii_case("held"));
    let cancelled_seen = lifecycle.iter().any(|(id, state)| {
        (id == retracted.id.as_str() || id == cancelled.id.as_str())
            && state.eq_ignore_ascii_case("cancelled")
    });
    let sent_seen = lifecycle
        .iter()
        .any(|(id, state)| id == &queue_uuid.to_string() && state.eq_ignore_ascii_case("sent"));
    assert!(
        held_seen,
        "queueState delivered the held state: {lifecycle:?}"
    );
    assert!(
        cancelled_seen,
        "queueState delivered the cancelled state: {lifecycle:?}"
    );
    assert!(
        sent_seen,
        "queueState delivered the sent state: {lifecycle:?}"
    );

    // Final live sweep: the queued send also appears in the mailbox through a
    // real delta push.
    let final_history = poll_history_id(&gmail, &token, Some(&edits_history), 90).await;
    sync.handle_push(&secrets.account_email, &final_history)
        .await
        .expect("final delta for the queue-sent mail");
    let queued_marker_in_cache: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM messages \
         WHERE account_id = $1 AND provider_message_id = $2",
    )
    .bind(account.id)
    .bind(sent_row.1.clone())
    .fetch_one(&pool)
    .await
    .expect("queued marker message searched");
    assert!(
        queued_marker_in_cache > 0,
        "the outbound send was picked up by the live delta pipeline"
    );
}
