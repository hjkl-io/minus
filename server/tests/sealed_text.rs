//! What the rows say about mail is sealed: subjects, preview lines, people,
//! label names, file names, the addresses of a queued message and the
//! account's own address.
//!
//! Opt in with `TEST_DATABASE_URL`, same as `queue_integration`.

use std::sync::LazyLock;

use chrono::{Duration, Utc};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::graphql::types::OutboundQueueState;
use minus_sync::services::{
    NewAttachment, NewMessage, NewQueueRow, ParticipantData, SendAs, Store, StoredLabel, sha256_hex,
};
use sqlx::postgres::PgPoolOptions;
use sqlx::{AssertSqlSafe, PgPool};
use std::env;
use tokio::sync::{Mutex, MutexGuard};
use uuid::Uuid;

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

fn crypto() -> EnvelopeCrypto {
    EnvelopeCrypto::from_key([6u8; 32], "kek-test")
}

async fn store() -> Option<(Store, PgPool, MutexGuard<'static, ()>)> {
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
    Some((Store::new(pool.clone(), crypto()), pool, guard))
}

fn person(name: &str, email: &str) -> ParticipantData {
    ParticipantData {
        name: Some(name.to_string()),
        email: email.to_string(),
    }
}

/// Every row of every table, as the text a database dump would show.
async fn everything_stored(pool: &PgPool) -> String {
    let tables: Vec<(String,)> = sqlx::query_as(
        r#"
        SELECT tablename::text FROM pg_tables
        WHERE schemaname = current_schema() AND tablename <> '_sqlx_migrations'
        ORDER BY tablename
        "#,
    )
    .fetch_all(pool)
    .await
    .expect("tables");
    assert!(tables.len() > 10, "the tables are not where this looks");
    let mut all = String::new();
    for (table,) in tables {
        let rows: Vec<(String,)> =
            // The table names are the database's own list, read just above.
            sqlx::query_as(AssertSqlSafe(format!(
                "SELECT row_to_json(t)::text FROM \"{table}\" t"
            )))
                .fetch_all(pool)
                .await
                .expect("rows");
        for (row,) in rows {
            all.push_str(&row);
            all.push('\n');
        }
    }
    all
}

/// Fails when `stored` holds `word`, as text or as the bytes of a binary
/// column, whatever the case.
fn assert_not_stored(stored: &str, word: &str) {
    let lower = stored.to_lowercase();
    assert!(
        !lower.contains(&word.to_lowercase()),
        "{word:?} is readable in the database"
    );
    for form in [word.to_string(), word.to_lowercase()] {
        let hex: String = form.bytes().map(|byte| format!("{byte:02x}")).collect();
        assert!(
            !lower.contains(&hex),
            "{word:?} is readable in a binary column"
        );
    }
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn nothing_the_rows_say_about_mail_is_readable() {
    let Some((store, pool, _guard)) = store().await else {
        return;
    };
    let account = store
        .upsert_account("Rowan@Harbour.example", "Rowan@Harbour.example")
        .await
        .expect("account");
    store
        .set_send_as(
            account.id,
            &[SendAs {
                email: "desk@harbour.example".to_string(),
                name: Some("Rowan Quill".to_string()),
                is_default: true,
                signature: Some("Fair winds".to_string()),
            }],
        )
        .await
        .expect("send as");
    store
        .set_account_picture(account.id, Some("https://pictures.example/quillface.png"))
        .await
        .expect("picture");
    for (provider_id, name, kind) in [
        ("INBOX", "INBOX", "system"),
        ("Label_2", "voyages", "user"),
        ("Label_1", "Ledgers", "user"),
    ] {
        store
            .upsert_label(
                account.id,
                &StoredLabel {
                    id: Uuid::new_v4(),
                    provider_label_id: Some(provider_id.to_string()),
                    name: name.to_string(),
                    kind: kind.to_string(),
                    color: None,
                    unread_count: 0,
                },
            )
            .await
            .expect("label");
    }
    let received_at = Utc::now() - Duration::minutes(5);
    store
        .upsert_message(NewMessage {
            account_id: account.id,
            provider_message_id: "m1".to_string(),
            provider_thread_id: "t1".to_string(),
            from: person("Marlow Finch", "marlow@lighthouse.example"),
            to: vec![person("Rowan Quill", "rowan@harbour.example")],
            cc: vec![person("Tamsin Reed", "tamsin@lighthouse.example")],
            subject: "Tidewater manifest".to_string(),
            snippet: "The barnacle count is in".to_string(),
            body_json: Some(br#"{"text":"Forty crates of kelp"}"#.to_vec()),
            received_at,
            unread: true,
            has_attachments: true,
            attachments: vec![
                NewAttachment {
                    provider_attachment_id: "a2".to_string(),
                    filename: "soundings.csv".to_string(),
                    content_type: "text/csv".to_string(),
                    size_bytes: 10,
                    sha256: None,
                },
                NewAttachment {
                    provider_attachment_id: "a1".to_string(),
                    filename: "Chartroom.pdf".to_string(),
                    content_type: "application/pdf".to_string(),
                    size_bytes: 20,
                    sha256: None,
                },
            ],
            provider_label_ids: vec!["INBOX".to_string(), "Label_1".to_string()],
        })
        .await
        .expect("message");
    store
        .upsert_message(NewMessage {
            account_id: account.id,
            provider_message_id: "m2".to_string(),
            provider_thread_id: "t2".to_string(),
            from: person("Rowan Quill", "rowan@harbour.example"),
            to: vec![person("Tamsin Reed", "tamsin@lighthouse.example")],
            cc: Vec::new(),
            subject: "Mooring fees".to_string(),
            snippet: "Paid through spring".to_string(),
            body_json: None,
            received_at: received_at - Duration::hours(1),
            unread: false,
            has_attachments: false,
            attachments: Vec::new(),
            provider_label_ids: vec!["INBOX".to_string()],
        })
        .await
        .expect("second message");
    let body = br#"{"text":"Driftwood ledger enclosed"}"#;
    let (queued, _) = store
        .enqueue(NewQueueRow {
            account_id: account.id,
            from: Some("\"Rowan Quill\" <desk@harbour.example>".to_string()),
            state: OutboundQueueState::Scheduled,
            idempotency_key: "send-1".to_string(),
            client_idempotency_key: None,
            to: vec!["osprey@estuary.example".to_string()],
            cc: vec!["heron@estuary.example".to_string()],
            bcc: vec!["curlew@estuary.example".to_string()],
            subject: "Saltmarsh survey".to_string(),
            body_json: Some(body.to_vec()),
            in_reply_to_message_id: None,
            send_and_archive: false,
            scheduled_at: Some(Utc::now() + Duration::days(1)),
            hold_until: None,
            retract_until: None,
            next_attempt_at: Utc::now() + Duration::days(1),
            attachment_upload_ids: Vec::new(),
            forward_attachment_ids: Vec::new(),
        })
        .await
        .expect("enqueue");
    let upload = store
        .save_upload(
            account.id,
            "Lanternlist.txt",
            "text/plain",
            b"wicks".to_vec(),
        )
        .await
        .expect("upload");

    // A dump of the database shows none of it.
    let stored = everything_stored(&pool).await;
    for word in [
        "harbour.example",
        "lighthouse.example",
        "estuary.example",
        "Rowan",
        "Quill",
        "Marlow",
        "Tamsin",
        "Fair winds",
        "quillface",
        "voyages",
        "Ledgers",
        "Tidewater",
        "barnacle",
        "kelp",
        "Mooring",
        "Paid through",
        "soundings",
        "Chartroom",
        "Saltmarsh",
        "Driftwood",
        "Lanternlist",
    ] {
        assert_not_stored(&stored, word);
    }
    // Nor do the hashes of content: they are not the plain ones.
    assert_not_stored(&stored, &sha256_hex(br#"{"text":"Forty crates of kelp"}"#));
    assert_not_stored(&stored, &sha256_hex(body));
    assert_not_stored(&stored, &sha256_hex(b"wicks"));
    assert_eq!(upload.sha256.len(), 64);
    assert_eq!(queued.body_sha256.as_deref().map(str::len), Some(64));

    // The account is still found by its address, whatever the case.
    let found = store
        .account_by_email("rowan@HARBOUR.example")
        .await
        .expect("lookup")
        .expect("found");
    assert_eq!(found.id, account.id);
    assert_eq!(found.email, "Rowan@Harbour.example");
    let again = store
        .upsert_account("rowan@harbour.example", "rowan@harbour.example")
        .await
        .expect("same account");
    assert_eq!(again.id, account.id);
    assert_eq!(again.email, "rowan@harbour.example");
    assert_eq!(
        store
            .viewer(account.id)
            .await
            .expect("viewer")
            .expect("found")
            .0,
        "rowan@harbour.example"
    );
    assert_eq!(
        store.send_as(account.id).await.expect("send as")[0]
            .signature
            .as_deref(),
        Some("Fair winds")
    );
    assert_eq!(
        store
            .account_picture(account.id)
            .await
            .expect("picture")
            .as_deref(),
        Some("https://pictures.example/quillface.png")
    );

    // And everything reads back as it was written.
    let labels = store.labels_for_account(account.id).await.expect("labels");
    assert_eq!(
        labels
            .iter()
            .map(|label| label.name.as_str())
            .collect::<Vec<_>>(),
        ["INBOX", "Ledgers", "voyages"]
    );
    let summaries = store
        .thread_summaries(account.id, 10)
        .await
        .expect("summaries");
    assert_eq!(summaries.len(), 2);
    assert_eq!(summaries[0].subject, "Tidewater manifest");
    assert_eq!(summaries[0].snippet, "The barnacle count is in");
    assert_eq!(
        summaries[0].participants[0].email,
        "marlow@lighthouse.example"
    );
    assert_eq!(
        summaries[0]
            .labels
            .iter()
            .map(|label| label.name.as_str())
            .collect::<Vec<_>>(),
        ["INBOX", "Ledgers"]
    );
    let thread = store
        .thread_full(
            account.id,
            Uuid::parse_str(summaries[0].id.as_str()).expect("uuid"),
        )
        .await
        .expect("thread")
        .expect("found");
    let message = &thread.messages[0];
    assert_eq!(message.subject, "Tidewater manifest");
    assert_eq!(message.from.name.as_deref(), Some("Marlow Finch"));
    assert_eq!(message.to[0].email, "rowan@harbour.example");
    assert_eq!(message.cc[0].name.as_deref(), Some("Tamsin Reed"));
    assert_eq!(message.body_text.as_deref(), Some("Forty crates of kelp"));
    assert_eq!(
        message
            .attachments
            .iter()
            .map(|attachment| (
                attachment.filename.as_str(),
                attachment.content_type.as_str()
            ))
            .collect::<Vec<_>>(),
        [
            ("Chartroom.pdf", "application/pdf"),
            ("soundings.csv", "text/csv")
        ]
    );
    let source = store
        .attachment_source(
            account.id,
            Uuid::parse_str(message.attachments[0].id.as_str()).expect("uuid"),
        )
        .await
        .expect("source")
        .expect("found");
    assert_eq!(source.filename, "Chartroom.pdf");

    let rows = store.list_queue(account.id, None, 10).await.expect("queue");
    assert_eq!(rows[0].to, ["osprey@estuary.example"]);
    assert_eq!(rows[0].cc, ["heron@estuary.example"]);
    assert_eq!(rows[0].bcc, ["curlew@estuary.example"]);
    assert_eq!(rows[0].subject, "Saltmarsh survey");
    assert_eq!(
        store.queue_senders(account.id).await.expect("senders"),
        [(
            "send-1".to_string(),
            Some("\"Rowan Quill\" <desk@harbour.example>".to_string())
        )]
    );

    // Search looks through the sealed words: subject, preview and people,
    // whatever the case, newest first.
    for (query, subjects) in [
        ("tidewater", vec!["Tidewater manifest"]),
        ("BARNACLE", vec!["Tidewater manifest"]),
        ("marlow finch", vec!["Tidewater manifest"]),
        ("rowan@harbour", vec!["Mooring fees"]),
        ("", vec!["Tidewater manifest", "Mooring fees"]),
        ("kelp", vec![]),
    ] {
        let found = store
            .search_threads(account.id, query, 10, None)
            .await
            .expect("search");
        assert_eq!(
            found
                .threads
                .iter()
                .map(|thread| thread.subject.as_str())
                .collect::<Vec<_>>(),
            subjects,
            "{query:?}"
        );
    }
    let first = store
        .search_threads(account.id, "", 1, None)
        .await
        .expect("search");
    assert_eq!(first.threads.len(), 1);
    assert_eq!(first.threads[0].subject, "Tidewater manifest");
}
