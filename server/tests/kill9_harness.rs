//! OS-level `kill -9` acceptance test for the durable outbound queue.
//!
//! Opt in with `TEST_KILL9_DATABASE_URL` (use a dedicated database or schema;
//! the test truncates its tables). The harness binary is a real child process:
//! the test sends `SIGKILL` and starts a fresh process to prove that:
//!
//! 1. a scheduled send survives the process dying before it is due, and
//! 2. an in-flight leased row is still present after the kill and is reclaimed
//!    by the next process's startup lease sweep.
//!
//! ```sh
//! TEST_KILL9_DATABASE_URL=postgres:///minus_kill9 \
//!   cargo test --test kill9_harness
//! ```

use std::io::{BufRead, BufReader};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use base64::Engine as _;
use base64::engine::general_purpose::STANDARD;
use chrono::{Duration as ChronoDuration, Utc};
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::graphql::types::OutboundQueueState;
use minus_sync::services::{NewQueueRow, Store};
use sqlx::postgres::PgPoolOptions;
use sqlx::{AssertSqlSafe, PgPool, Row};
use std::env;
use std::thread;
use tokio::time;
use uuid::Uuid;

const KEY_ID: &str = "kek-kill9";

struct ChildLines {
    child: Option<Child>,
    lines: Receiver<String>,
    reader: Option<JoinHandle<()>>,
}

impl ChildLines {
    fn spawn(url: &str, master_key: &str, block_ms: u64) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_queue-kill9-harness"))
            .arg("worker")
            .arg(block_ms.to_string())
            .env("TEST_KILL9_DATABASE_URL", url)
            .env("PROBE_MASTER_KEY", master_key)
            .env("PROBE_MASTER_KEY_ID", KEY_ID)
            .stdout(Stdio::piped())
            .stderr(Stdio::inherit())
            .spawn()
            .expect("spawn queue-kill9-harness");
        let stdout = child.stdout.take().expect("harness stdout");
        let (sender, lines) = mpsc::channel();
        let reader = thread::spawn(move || {
            for line in BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if sender.send(line).is_err() {
                    break;
                }
            }
        });
        Self {
            child: Some(child),
            lines,
            reader: Some(reader),
        }
    }

    fn wait_for(&self, needle: &str, timeout: Duration) -> bool {
        let deadline = Instant::now() + timeout;
        loop {
            let remaining = deadline.saturating_duration_since(Instant::now());
            if remaining.is_zero() {
                return false;
            }
            match self.lines.recv_timeout(remaining) {
                Ok(line) => {
                    if line.contains(needle) {
                        return true;
                    }
                }
                Err(RecvTimeoutError::Timeout) => return false,
                Err(RecvTimeoutError::Disconnected) => return false,
            }
        }
    }

    fn kill(&mut self) {
        if let Some(mut child) = self.child.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
        if let Some(reader) = self.reader.take() {
            let _ = reader.join();
        }
    }
}

impl Drop for ChildLines {
    fn drop(&mut self) {
        self.kill();
    }
}

fn master_key() -> String {
    STANDARD.encode([7u8; 32])
}

async fn connect(url: &str) -> PgPool {
    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(url)
        .await
        .expect("connect TEST_KILL9_DATABASE_URL");

    // A URL may point at a schema that does not exist yet via
    // `options=-csearch_path%3D...`. Create the first concrete entry so
    // migrations and the harness use the intended schema.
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
    pool
}

fn scheduled_row(account_id: Uuid, key: &str, due_in: ChronoDuration) -> NewQueueRow {
    let due = Utc::now() + due_in;
    NewQueueRow {
        from: None,
        account_id,
        state: OutboundQueueState::Scheduled,
        idempotency_key: key.to_string(),
        client_idempotency_key: None,
        to: vec!["friend@example.com".to_string()],
        cc: Vec::new(),
        bcc: Vec::new(),
        subject: "survives kill -9".to_string(),
        body_json: Some(br#"{"text":"durable body","html":null}"#.to_vec()),
        in_reply_to_message_id: None,
        send_and_archive: false,
        scheduled_at: Some(due),
        hold_until: None,
        retract_until: None,
        next_attempt_at: due,
        attachment_upload_ids: Vec::new(),
        forward_attachment_ids: Vec::new(),
    }
}

fn queued_row(account_id: Uuid, key: &str) -> NewQueueRow {
    NewQueueRow {
        from: None,
        state: OutboundQueueState::Queued,
        next_attempt_at: Utc::now() - ChronoDuration::seconds(1),
        ..scheduled_row(account_id, key, ChronoDuration::zero())
    }
}

struct QueueRowState {
    state: String,
    provider_id: Option<String>,
    attempts: i32,
    lease_owner: Option<String>,
}

async fn row_state(pool: &PgPool, id: Uuid) -> Option<QueueRowState> {
    let row = sqlx::query(
        "SELECT state::text AS state, provider_message_id, attempts, lease_owner \
         FROM outbound_queue WHERE id = $1",
    )
    .bind(id)
    .fetch_optional(pool)
    .await
    .expect("read queue row")?;
    Some(QueueRowState {
        state: row.get("state"),
        provider_id: row.get("provider_message_id"),
        attempts: row.get("attempts"),
        lease_owner: row.get("lease_owner"),
    })
}

async fn wait_for_state(pool: &PgPool, id: Uuid, expected: &str) -> (Option<String>, i32) {
    let deadline = Instant::now() + Duration::from_secs(15);
    loop {
        if let Some(row) = row_state(pool, id).await {
            if row.state == expected {
                return (row.provider_id, row.attempts);
            }
        }
        assert!(
            Instant::now() < deadline,
            "row {id} did not reach {expected} before the deadline"
        );
        time::sleep(Duration::from_millis(50)).await;
    }
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
#[tokio::test]
async fn scheduled_and_in_flight_rows_survive_sigkill() {
    let Some(url) = env::var("TEST_KILL9_DATABASE_URL").ok() else {
        return;
    };
    let pool = connect(&url).await;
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

    let key = master_key();
    let store = Store::new(
        pool.clone(),
        EnvelopeCrypto::from_base64(&key, KEY_ID).expect("crypto"),
    );
    let account = store
        .upsert_account(
            &format!("kill9-{}@example.com", Uuid::new_v4()),
            "kill9-probe",
        )
        .await
        .expect("account");

    // Scenario 1: a scheduled send outlives a process killed before it is due.
    let (scheduled, _) = store
        .enqueue(scheduled_row(
            account.id,
            "scheduled-kill9",
            ChronoDuration::milliseconds(1_500),
        ))
        .await
        .expect("enqueue scheduled");
    let scheduled_id = Uuid::parse_str(scheduled.id.as_str()).expect("uuid");

    let mut first = ChildLines::spawn(&url, &key, 0);
    assert!(
        first.wait_for("HARNESS_READY", Duration::from_secs(10)),
        "first worker did not start"
    );
    time::sleep(Duration::from_millis(300)).await;
    first.kill();

    let row = row_state(&pool, scheduled_id)
        .await
        .expect("scheduled row still exists after kill -9");
    assert_eq!(row.state, "scheduled");
    assert_eq!(row.attempts, 0);

    time::sleep(Duration::from_millis(1_400)).await;
    let mut second = ChildLines::spawn(&url, &key, 0);
    let (provider_id, attempts) = wait_for_state(&pool, scheduled_id, "sent").await;
    assert!(
        provider_id
            .as_deref()
            .is_some_and(|id| id.starts_with("kill9-")),
        "scheduled send was not dispatched after restart: {provider_id:?}"
    );
    assert!(attempts >= 1);
    second.kill();

    // Scenario 2: a row leased by a killed process is not lost; the next
    // process's startup sweep reclaims it after the lease expires.
    let (queued, _) = store
        .enqueue(queued_row(account.id, "leased-kill9"))
        .await
        .expect("enqueue queued");
    let queued_id = Uuid::parse_str(queued.id.as_str()).expect("uuid");

    let mut in_flight = ChildLines::spawn(&url, &key, 60_000);
    assert!(
        in_flight.wait_for("DISPATCH_STARTED", Duration::from_secs(10)),
        "worker never started dispatching the due row"
    );
    in_flight.kill();

    let row = row_state(&pool, queued_id)
        .await
        .expect("leased row still exists after kill -9");
    assert_eq!(
        row.state, "queued",
        "in-flight row must not vanish or terminalize"
    );
    assert!(
        row.provider_id.is_none(),
        "killed process must not claim it sent"
    );
    assert!(row.attempts >= 1);
    assert!(
        row.lease_owner.is_some(),
        "the killed process's lease is visible"
    );

    // Simulate the 60s lease elapsing, then let a fresh process reclaim it.
    sqlx::query(
        "UPDATE outbound_queue SET lease_expires_at = now() - interval '1 second' WHERE id = $1",
    )
    .bind(queued_id)
    .execute(&pool)
    .await
    .expect("expire lease");

    let mut recovered = ChildLines::spawn(&url, &key, 0);
    let (provider_id, attempts) = wait_for_state(&pool, queued_id, "sent").await;
    assert!(
        provider_id
            .as_deref()
            .is_some_and(|id| id.starts_with("kill9-")),
        "leased row was not recovered after restart: {provider_id:?}"
    );
    assert!(attempts >= 2);
    recovered.kill();
}
