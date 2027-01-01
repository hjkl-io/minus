//! Sending with attachments: the upload route, what a send may carry, the
//! dispatch through Gmail's media upload, and the clean-up afterwards.
//!
//! The server runs against a local Gmail HTTP mock. Opt in with
//! `TEST_DATABASE_URL`, same as `queue_integration`.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Arc, LazyLock, Mutex as StdMutex};

use axum::body::Bytes;
use axum::extract::{DefaultBodyLimit, Path, RawQuery, State};
use axum::http::{HeaderMap, StatusCode as MockStatus};
use axum::response::IntoResponse;
use axum::response::Response;
use axum::routing::{get, post};
use axum::{Json, Router};
use base64::Engine as _;
use base64::engine::general_purpose::{STANDARD, URL_SAFE_NO_PAD};
use chrono::{Duration, Utc};
use minus_sync::app::build_app;
use minus_sync::backend::{AuthAccount, Backend};
use minus_sync::config::{Config, GmailConfig};
use minus_sync::crypto::{EnvelopeCrypto, SEAL_OVERHEAD};
use minus_sync::events::EventBus;
use minus_sync::gmail::{GmailClient, b64url_encode};
use minus_sync::graphql::{MinusEmailSchema, build_schema_with_backend};
use minus_sync::provider::MailProvider;
use minus_sync::queue::QueueWorker;
use minus_sync::services::{
    AttachmentRefusal, MAX_ATTACHMENT_BYTES, NewAttachment, NewMessage, ParticipantData, Store,
    sha256_hex,
};
use reqwest::StatusCode;
use serde_json::{Value, json};
use sqlx::postgres::PgPoolOptions;
use std::env;
use std::str;
use tokio::net::TcpListener;
use tokio::net::TcpStream;
use tokio::sync::Notify;
use tokio::sync::{Mutex, MutexGuard};
use uuid::Uuid;

static DB_LOCK: LazyLock<Mutex<()>> = LazyLock::new(|| Mutex::new(()));

/// What the Gmail mock was sent, and how it should answer.
#[derive(Default)]
struct GmailMock {
    /// Messages at the media upload endpoint: query, content type, body.
    media_sends: StdMutex<Vec<(String, String, Vec<u8>)>>,
    /// The `raw` of each message at the JSON send endpoint.
    json_sends: StdMutex<Vec<String>>,
    /// How many media uploads are answered with a 503 first.
    failing_media_sends: AtomicUsize,
}

/// A received message with one attachment Gmail serves by id and one it
/// inlines. `gone` is a message Gmail no longer has.
async fn mock_message(Path(id): Path<String>) -> Response {
    if id == "gone" {
        return (
            MockStatus::NOT_FOUND,
            Json(json!({ "error": { "code": 404, "message": "Requested entity was not found." } })),
        )
            .into_response();
    }
    let mut message = json!({
        "id": id,
        "threadId": format!("thread-of-{id}"),
        "labelIds": ["SENT"],
        "snippet": "",
        "internalDate": "1760000000000",
        "payload": {
            "mimeType": "text/plain",
            "headers": [
                { "name": "From", "value": "Friend <friend@example.com>" },
                { "name": "To", "value": "Noor <noor@example.com>" },
                { "name": "Subject", "value": "Old invoice" }
            ],
            "body": { "data": b64url_encode(b"body") }
        }
    });
    if id == "m7" {
        message["payload"] = json!({
            "mimeType": "multipart/mixed",
            "headers": message["payload"]["headers"].clone(),
            "parts": [
                { "mimeType": "text/plain", "filename": "",
                  "body": { "data": b64url_encode(b"body") } },
                { "mimeType": "application/pdf", "filename": "report.pdf",
                  "body": { "attachmentId": "fresh-id", "size": 11 } },
                { "mimeType": "text/plain", "filename": "nota año.txt",
                  "body": { "data": b64url_encode(b"inline note"), "size": 11 } }
            ]
        });
    }
    Json(message).into_response()
}

async fn mock_media_send(
    State(mock): State<Arc<GmailMock>>,
    RawQuery(query): RawQuery,
    headers: HeaderMap,
    body: Bytes,
) -> Response {
    let failing = mock.failing_media_sends.load(Ordering::SeqCst);
    if failing > 0 {
        mock.failing_media_sends
            .store(failing - 1, Ordering::SeqCst);
        return (
            MockStatus::SERVICE_UNAVAILABLE,
            Json(json!({ "error": { "code": 503, "message": "Backend Error" } })),
        )
            .into_response();
    }
    let content_type = headers
        .get("content-type")
        .and_then(|value| value.to_str().ok())
        .unwrap_or_default()
        .to_string();
    let mut sends = mock.media_sends.lock().expect("sends");
    sends.push((query.unwrap_or_default(), content_type, body.to_vec()));
    Json(json!({ "id": format!("sent-media-{}", sends.len()) })).into_response()
}

async fn mock_json_send(
    State(mock): State<Arc<GmailMock>>,
    Json(body): Json<Value>,
) -> Json<Value> {
    let mut sends = mock.json_sends.lock().expect("sends");
    sends.push(body["raw"].as_str().unwrap_or_default().to_string());
    Json(json!({ "id": format!("sent-json-{}", sends.len()) }))
}

async fn spawn_gmail_mock(mock: Arc<GmailMock>) -> String {
    let app = Router::new()
        .route("/gmail/v1/users/me/messages/{id}", get(mock_message))
        .route(
            "/gmail/v1/users/me/messages/{id}/attachments/{attachment}",
            get(|| async { Json(json!({ "data": b64url_encode(b"%PDF report") })) }),
        )
        .route(
            "/gmail/v1/users/me/messages",
            get(|| async { Json(json!({})) }),
        )
        .route("/gmail/v1/users/me/messages/send", post(mock_json_send))
        .route(
            "/upload/gmail/v1/users/me/messages/send",
            post(mock_media_send).layer(DefaultBodyLimit::disable()),
        )
        .with_state(mock);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind mock");
    let address = listener.local_addr().expect("mock address");
    tokio::spawn(async move { axum::serve(listener, app).await });
    format!("http://{address}")
}

struct Harness {
    backend: Arc<Backend>,
    schema: MinusEmailSchema,
    worker: QueueWorker,
    gmail: Arc<GmailMock>,
    pool: sqlx::PgPool,
    account_id: Uuid,
    session: String,
    base: String,
    http: reqwest::Client,
    _guard: MutexGuard<'static, ()>,
}

async fn harness() -> Option<Harness> {
    let url = env::var("TEST_DATABASE_URL").ok()?;
    let guard = DB_LOCK.lock().await;
    let pool = PgPoolOptions::new()
        .max_connections(4)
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
        EnvelopeCrypto::from_key([13u8; 32], "kek-test"),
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
    let session = store.create_session(account.id).await.expect("session");

    let gmail_config = GmailConfig {
        client_id: "test-client".to_string(),
        client_secret: None,
        redirect_uri: "http://localhost/oauth/google/callback".to_string(),
        pubsub_topic: None,
        pubsub_verification_token: None,
    };
    let mock = Arc::new(GmailMock::default());
    let api_base = spawn_gmail_mock(mock.clone()).await;
    let gmail = Arc::new(GmailClient::new(&gmail_config).with_api_base(api_base));
    let backend = Arc::new(Backend {
        store: Arc::new(store),
        gmail: Some(gmail.clone()),
        // The real provider, so a send goes through the real Gmail calls.
        provider: Some(gmail as Arc<dyn MailProvider>),
        bus: EventBus::new(16),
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
        schema: build_schema_with_backend(EventBus::new(8), 0, Some(backend.clone())),
        worker: QueueWorker::new(backend.clone(), "worker-test"),
        backend,
        gmail: mock,
        pool,
        account_id: account.id,
        session,
        base,
        http: reqwest::Client::new(),
        _guard: guard,
    })
}

impl Harness {
    async fn upload_as(
        &self,
        session: Option<&str>,
        query: &str,
        content_type: Option<&str>,
        content: Vec<u8>,
    ) -> reqwest::Response {
        let mut request = self
            .http
            .post(format!("{}/attachments/uploads{query}", self.base))
            .body(content);
        if let Some(session) = session {
            request = request.bearer_auth(session);
        }
        if let Some(content_type) = content_type {
            request = request.header("Content-Type", content_type);
        }
        request.send().await.expect("upload")
    }

    /// Uploads a file for the test account and returns its id.
    async fn upload(&self, filename: &str, content_type: &str, content: &[u8]) -> String {
        let response = self
            .upload_as(
                Some(&self.session),
                &format!("?filename={filename}"),
                Some(content_type),
                content.to_vec(),
            )
            .await;
        assert_eq!(response.status(), StatusCode::CREATED);
        let body: Value = response.json().await.expect("json");
        body["id"].as_str().expect("id").to_string()
    }

    /// Runs `sendMessage`, or `scheduleSend` when `scheduled_at` is given.
    async fn send(
        &self,
        key: &str,
        uploads: &[&str],
        forwards: &[&str],
        scheduled_at: Option<&str>,
    ) -> async_graphql::Response {
        let (field, when) = match scheduled_at {
            Some(at) => ("scheduleSend", format!(r#"scheduledAt: "{at}""#)),
            None => ("sendMessage", String::new()),
        };
        let query = format!(
            r#"mutation {{ {field}(input: {{
                accountId: "ignored", to: ["ada@example.com"], cc: [], bcc: [],
                subject: "Files", body: {{ text: "See attached." }}, sendAndArchive: false,
                idempotencyKey: "{key}", {when}
                attachmentIds: {}, forwardAttachmentIds: {}
            }}) {{ deduplicated row {{ id state }} }} }}"#,
            json!(uploads),
            json!(forwards)
        );
        self.schema
            .execute(async_graphql::Request::new(query).data(AuthAccount(self.account_id)))
            .await
    }

    /// Sends and returns the queue row's id; the send must be accepted.
    async fn send_ok(&self, key: &str, uploads: &[&str], forwards: &[&str]) -> Uuid {
        let response = self.send(key, uploads, forwards, None).await;
        assert!(response.errors.is_empty(), "{:?}", response.errors);
        let json = response.data.into_json().expect("json");
        Uuid::parse_str(json["sendMessage"]["row"]["id"].as_str().expect("id")).expect("uuid")
    }

    async fn count(&self, sql: &'static str) -> i64 {
        let (count,): (i64,) = sqlx::query_as(sql)
            .fetch_one(&self.pool)
            .await
            .expect("count");
        count
    }

    /// The state and last error of a queue row.
    async fn row(&self, id: Uuid) -> (String, Option<String>, i32, bool) {
        sqlx::query_as(
            "SELECT state::text, last_error, attempts, needs_attention FROM outbound_queue WHERE id = $1",
        )
        .bind(id)
        .fetch_one(&self.pool)
        .await
        .expect("queue row")
    }

    /// Caches a received message with two attachments and returns their
    /// ids, the PDF first.
    async fn received(&self, account_id: Uuid, provider_message_id: &str) -> Vec<String> {
        self.received_sized(account_id, provider_message_id, 11)
            .await
    }

    async fn received_sized(
        &self,
        account_id: Uuid,
        provider_message_id: &str,
        pdf_size: i64,
    ) -> Vec<String> {
        let message_id = self
            .backend
            .store
            .upsert_message(NewMessage {
                account_id,
                provider_message_id: provider_message_id.to_string(),
                provider_thread_id: format!("thread-of-{provider_message_id}"),
                from: ParticipantData {
                    name: Some("Friend".to_string()),
                    email: "friend@example.com".to_string(),
                },
                to: Vec::new(),
                cc: Vec::new(),
                subject: "Old invoice".to_string(),
                snippet: String::new(),
                body_json: Some(b"{\"text\":\"body\",\"html\":null}".to_vec()),
                received_at: Utc::now(),
                unread: false,
                has_attachments: true,
                attachments: vec![
                    NewAttachment {
                        provider_attachment_id: "stale-id".to_string(),
                        filename: "report.pdf".to_string(),
                        content_type: "application/pdf".to_string(),
                        size_bytes: pdf_size,
                        sha256: None,
                    },
                    NewAttachment {
                        provider_attachment_id: String::new(),
                        filename: "nota año.txt".to_string(),
                        content_type: "text/plain".to_string(),
                        size_bytes: 11,
                        sha256: None,
                    },
                ],
                provider_label_ids: Vec::new(),
            })
            .await
            .expect("cache message");
        let rows: Vec<(Uuid,)> = sqlx::query_as(
            "SELECT id FROM attachments WHERE message_id = $1 ORDER BY size_bytes DESC",
        )
        .bind(message_id)
        .fetch_all(&self.pool)
        .await
        .expect("attachments");
        rows.into_iter().map(|row| row.0.to_string()).collect()
    }

    fn refused(response: &async_graphql::Response, why: AttachmentRefusal) {
        assert_eq!(response.errors.len(), 1, "{:?}", response.errors);
        assert_eq!(response.errors[0].message, why.to_string());
    }
}

/// The parts of a `multipart/mixed` message: the headers of each, and its
/// content decoded from base64.
fn mixed_parts(mime: &[u8]) -> Vec<(String, Vec<u8>)> {
    let mime = str::from_utf8(mime).expect("ascii message");
    let boundary = mime
        .split("multipart/mixed; boundary=\"")
        .nth(1)
        .and_then(|rest| rest.split('"').next())
        .expect("mixed boundary");
    let (_, body) = mime
        .split_once(&format!("\r\n\r\n--{boundary}\r\n"))
        .expect("first delimiter");
    let (body, _) = body
        .split_once(&format!("\r\n--{boundary}--\r\n"))
        .expect("closing delimiter");
    body.split(&format!("\r\n--{boundary}\r\n"))
        .map(|part| {
            let (headers, content) = part.split_once("\r\n\r\n").expect("part headers");
            assert!(content.split("\r\n").all(|line| line.len() <= 76));
            (
                headers.to_string(),
                STANDARD
                    .decode(content.replace("\r\n", ""))
                    .expect("base64 part"),
            )
        })
        .collect()
}

/// Uploads `total` bytes in chunks with no declared length and returns the
/// status. Written out as raw HTTP because the client library always
/// declares a length for bytes it holds.
async fn chunked_upload(base: &str, session: &str, total: usize) -> u16 {
    use tokio::io::{AsyncReadExt, AsyncWriteExt};

    let address = base.trim_start_matches("http://");
    let mut stream = TcpStream::connect(address).await.expect("connect");
    let head = format!(
        "POST /attachments/uploads?filename=big.bin HTTP/1.1\r\nHost: {address}\r\n\
         Authorization: Bearer {session}\r\nTransfer-Encoding: chunked\r\n\
         Connection: close\r\n\r\n"
    );
    stream.write_all(head.as_bytes()).await.expect("head");
    let chunk = vec![0x5a; 500_000];
    let mut sent = 0;
    while sent < total {
        let size = chunk.len().min(total - sent);
        stream
            .write_all(format!("{size:x}\r\n").as_bytes())
            .await
            .expect("chunk size");
        stream.write_all(&chunk[..size]).await.expect("chunk");
        stream.write_all(b"\r\n").await.expect("chunk end");
        sent += size;
    }
    stream.write_all(b"0\r\n\r\n").await.expect("last chunk");

    let mut response = Vec::new();
    stream.read_to_end(&mut response).await.expect("response");
    String::from_utf8_lossy(&response)
        .split(' ')
        .nth(1)
        .and_then(|status| status.parse().ok())
        .expect("status line")
}

#[tokio::test]
async fn upload_needs_a_session_and_stores_the_file_encrypted() {
    let Some(h) = harness().await else { return };
    let content: Vec<u8> = b"quarterly figures, not for other eyes. "
        .iter()
        .copied()
        .cycle()
        // More than the 2 MB axum lets a buffered body have by default.
        .take(3_000_000)
        .collect();

    for session in [None, Some("not-a-session")] {
        let response = h
            .upload_as(
                session,
                "?filename=a.pdf",
                Some("application/pdf"),
                content.clone(),
            )
            .await;
        assert_eq!(response.status(), StatusCode::UNAUTHORIZED, "{session:?}");
    }
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads")
            .await,
        0
    );

    let response = h
        .upload_as(
            Some(&h.session),
            "?filename=R%C3%A9sum%C3%A9%20+%20plan%2Bnotes.pdf",
            Some("Application/PDF; name=x"),
            content.clone(),
        )
        .await;
    assert_eq!(response.status(), StatusCode::CREATED);
    let body: Value = response.json().await.expect("json");
    assert_eq!(body["filename"], "Résumé + plan+notes.pdf");
    assert_eq!(body["contentType"], "application/pdf");
    assert_eq!(body["sizeBytes"], 3_000_000);
    // The hash is keyed with the account's key: not the file's plain one,
    // which would let a row be matched against a known file.
    let hash = body["sha256"].as_str().expect("hash").to_string();
    assert_eq!(hash.len(), 64);
    assert_ne!(hash, sha256_hex(&content));
    let id = Uuid::parse_str(body["id"].as_str().expect("id")).expect("uuid");

    let stored: (Uuid, Option<Uuid>, i64, String, Vec<u8>, Vec<u8>) = sqlx::query_as(
        r#"
        SELECT account_id, queue_id, size_bytes, sha256, ciphertext, sealed
        FROM outbound_attachment_uploads WHERE id = $1
        "#,
    )
    .bind(id)
    .fetch_one(&h.pool)
    .await
    .expect("upload row");
    assert_eq!(stored.0, h.account_id);
    assert_eq!(stored.1, None);
    // The name and type are sealed.
    assert!(stored.5.starts_with(b"MNS1"));
    assert!(!stored.5.windows(4).any(|window| window == b"plan"));
    assert_eq!(stored.2, 3_000_000);
    assert_eq!(stored.3, hash);
    // Sealed in the envelope bodies use, with nothing of the file readable.
    assert!(stored.4.starts_with(b"MNS1"));
    assert_eq!(stored.4.len(), content.len() + SEAL_OVERHEAD);
    let marker = &content[..39];
    assert!(
        !stored
            .4
            .windows(marker.len())
            .any(|window| window == marker)
    );

    // A name is only ever a name, and a file without one still has one.
    let named = |body: Value| body["filename"].as_str().expect("filename").to_string();
    let response = h
        .upload_as(
            Some(&h.session),
            "?filename=..%2F..%2Fetc%2Fpasswd%0D%0A",
            None,
            b"x".to_vec(),
        )
        .await;
    assert_eq!(response.status(), StatusCode::CREATED);
    let body: Value = response.json().await.expect("json");
    assert_eq!(body["contentType"], "application/octet-stream");
    assert_eq!(named(body), "passwd");
    let response = h.upload_as(Some(&h.session), "", None, b"x".to_vec()).await;
    assert_eq!(response.status(), StatusCode::CREATED);
    assert_eq!(named(response.json().await.expect("json")), "attachment");
}

#[tokio::test]
async fn upload_is_refused_when_empty_or_over_the_limit() {
    let Some(h) = harness().await else { return };

    let empty = h
        .upload_as(
            Some(&h.session),
            "?filename=a.txt",
            Some("text/plain"),
            Vec::new(),
        )
        .await;
    assert_eq!(empty.status(), StatusCode::BAD_REQUEST);
    assert_eq!(empty.text().await.expect("text"), "The file is empty.");

    let over = h
        .upload_as(
            Some(&h.session),
            "?filename=big.bin",
            None,
            vec![0x5a; MAX_ATTACHMENT_BYTES + 1],
        )
        .await;
    assert_eq!(over.status(), StatusCode::PAYLOAD_TOO_LARGE);
    assert_eq!(
        over.text().await.expect("text"),
        "The file is larger than 18 MB."
    );
    // The same without a declared length, so only counting can tell.
    assert_eq!(
        chunked_upload(&h.base, &h.session, MAX_ATTACHMENT_BYTES + 1).await,
        413
    );
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads")
            .await,
        0
    );
    assert_eq!(chunked_upload(&h.base, &h.session, 2_500_000).await, 201);
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads WHERE size_bytes = 2500000")
            .await,
        1
    );

    // A file of exactly the limit is taken.
    let most = h
        .upload_as(
            Some(&h.session),
            "?filename=big.bin",
            None,
            vec![0x5a; MAX_ATTACHMENT_BYTES],
        )
        .await;
    assert_eq!(most.status(), StatusCode::CREATED);
    let body: Value = most.json().await.expect("json");
    assert_eq!(body["sizeBytes"], MAX_ATTACHMENT_BYTES);

    // And it goes out whole, in a message Gmail has room for.
    let queued = h
        .send_ok("largest", &[body["id"].as_str().expect("id")], &[])
        .await;
    h.worker.run_once().await.expect("sweep");
    assert_eq!(h.row(queued).await.0, "sent");
    let sends = h.gmail.media_sends.lock().expect("sends");
    assert!(sends[0].2.len() < 25_000_000, "{}", sends[0].2.len());
    let parts = mixed_parts(&sends[0].2);
    assert_eq!(parts[1].1.len(), MAX_ATTACHMENT_BYTES);
    assert!(parts[1].1.iter().all(|byte| *byte == 0x5a));
}

#[tokio::test]
async fn a_send_is_refused_for_attachments_it_may_not_carry() {
    let Some(h) = harness().await else { return };
    let other = h
        .backend
        .store
        .upsert_account("other@example.com", "other@example.com")
        .await
        .expect("other account");
    let other_session = h
        .backend
        .store
        .create_session(other.id)
        .await
        .expect("session");

    let mine = h.upload("mine.txt", "text/plain", b"0123456789").await;
    let response = h
        .upload_as(
            Some(&other_session),
            "?filename=theirs.txt",
            None,
            b"theirs".to_vec(),
        )
        .await;
    let theirs: Value = response.json().await.expect("json");
    let theirs = theirs["id"].as_str().expect("id").to_string();
    let forwards = h.received(h.account_id, "m7").await;
    let their_forwards = h.received(other.id, "m7").await;
    let unknown = Uuid::new_v4().to_string();

    // An upload that does not exist, is not an id at all, or is someone
    // else's: all the same to the person asking.
    for id in [unknown.as_str(), "not-an-id", theirs.as_str()] {
        let response = h.send("refused-upload", &[&mine, id], &[], None).await;
        Harness::refused(&response, AttachmentRefusal::UploadMissing);
    }
    for id in [unknown.as_str(), "not-an-id", their_forwards[0].as_str()] {
        let response = h
            .send("refused-forward", &[&mine], &[&forwards[0], id], None)
            .await;
        Harness::refused(&response, AttachmentRefusal::ForwardMissing);
    }
    let response = h
        .send(
            "refused-scheduled",
            &[&unknown],
            &[],
            Some("2030-01-01T09:00:00Z"),
        )
        .await;
    Harness::refused(&response, AttachmentRefusal::UploadMissing);

    // Together they may be 18 MB and not a byte more. An upload counts by
    // what was stored, a forwarded attachment by its recorded size.
    let most = (MAX_ATTACHMENT_BYTES - 10 - 11) as i64;
    let heavy = h.received_sized(h.account_id, "m8", most + 1).await;
    let response = h
        .send("refused-size", &[&mine], &[&heavy[0], &heavy[1]], None)
        .await;
    Harness::refused(&response, AttachmentRefusal::TooLarge);

    // Nothing was queued, and the upload is still free to be sent.
    assert_eq!(h.count("SELECT count(*) FROM outbound_queue").await, 0);
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads WHERE queue_id IS NOT NULL")
            .await,
        0
    );

    let fits = h.received_sized(h.account_id, "m9", most).await;
    // Naming a file twice sends it once.
    let queued = h
        .send_ok("accepted", &[&mine, &mine], &[&fits[0], &fits[1], &fits[0]])
        .await;
    let carried: (Vec<Uuid>, Vec<Uuid>) = sqlx::query_as(
        "SELECT attachment_upload_ids, forward_attachment_ids FROM outbound_queue WHERE id = $1",
    )
    .bind(queued)
    .fetch_one(&h.pool)
    .await
    .expect("queue row");
    assert_eq!(carried.0, [Uuid::parse_str(&mine).expect("uuid")]);
    assert_eq!(
        carried.1,
        [
            Uuid::parse_str(&fits[0]).expect("uuid"),
            Uuid::parse_str(&fits[1]).expect("uuid")
        ]
    );

    // An upload goes out with one message only. The same send repeated is
    // the same message, not a second claim.
    let response = h.send("second-use", &[&mine], &[], None).await;
    Harness::refused(&response, AttachmentRefusal::UploadInUse);
    let repeated = h.send("accepted", &[&mine], &[&fits[0]], None).await;
    assert!(repeated.errors.is_empty(), "{:?}", repeated.errors);
    let repeated = repeated.data.into_json().expect("json");
    assert_eq!(repeated["sendMessage"]["deduplicated"], true);
    assert_eq!(repeated["sendMessage"]["row"]["id"], queued.to_string());
    assert_eq!(h.count("SELECT count(*) FROM outbound_queue").await, 1);
}

#[tokio::test]
async fn dispatch_sends_uploads_and_forwards_then_removes_the_uploads() {
    let Some(h) = harness().await else { return };
    let photo: Vec<u8> = (0..=255u8).cycle().take(5000).collect();
    let upload = h.upload("fotograf%C3%ADa.png", "image/png", &photo).await;
    let forwards = h.received(h.account_id, "m7").await;

    let queued = h
        .send_ok("with-files", &[&upload], &[&forwards[0], &forwards[1]])
        .await;
    // Gmail stumbles once: the message waits, with its files.
    h.gmail.failing_media_sends.store(1, Ordering::SeqCst);
    h.worker.run_once().await.expect("first sweep");
    let (state, last_error, attempts, _) = h.row(queued).await;
    assert_eq!((state.as_str(), attempts), ("queued", 1), "{last_error:?}");
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads WHERE queue_id IS NOT NULL")
            .await,
        1
    );

    sqlx::query("UPDATE outbound_queue SET next_attempt_at = now() - interval '1 second'")
        .execute(&h.pool)
        .await
        .expect("make retry due");
    h.worker.run_once().await.expect("second sweep");
    let (state, last_error, attempts, _) = h.row(queued).await;
    assert_eq!((state.as_str(), attempts), ("sent", 2), "{last_error:?}");

    {
        let sends = h.gmail.media_sends.lock().expect("sends");
        assert_eq!(sends.len(), 1);
        let (query, content_type, mime) = &sends[0];
        assert_eq!(query, "uploadType=media");
        assert_eq!(content_type, "message/rfc822");
        let text = String::from_utf8_lossy(mime);
        assert!(text.starts_with("To: ada@example.com\r\nSubject: Files\r\n"));
        assert!(text.contains(&format!(
            "X-Minus-Message-ID: <minus-{queued}@minus.invalid>\r\n"
        )));

        // The body, then what was forwarded, then what was uploaded.
        let parts = mixed_parts(mime);
        assert_eq!(parts.len(), 4);
        assert!(
            parts[0]
                .0
                .starts_with("Content-Type: text/plain; charset=\"UTF-8\"\r\n")
        );
        assert_eq!(parts[0].1, b"See attached.");
        assert_eq!(
            parts[1].0,
            "Content-Type: application/pdf\r\n\
             Content-Disposition: attachment;\r\n filename=\"report.pdf\"\r\n\
             Content-Transfer-Encoding: base64"
        );
        assert_eq!(parts[1].1, b"%PDF report");
        assert_eq!(
            parts[2].0,
            "Content-Type: text/plain\r\n\
             Content-Disposition: attachment;\r\n filename=\"nota a_o.txt\";\r\n \
             filename*=UTF-8''nota%20a%C3%B1o.txt\r\n\
             Content-Transfer-Encoding: base64"
        );
        assert_eq!(parts[2].1, b"inline note");
        assert_eq!(
            parts[3].0,
            "Content-Type: image/png\r\n\
             Content-Disposition: attachment;\r\n filename=\"fotograf_a.png\";\r\n \
             filename*=UTF-8''fotograf%C3%ADa.png\r\n\
             Content-Transfer-Encoding: base64"
        );
        assert_eq!(parts[3].1, photo);
    }
    assert!(h.gmail.json_sends.lock().expect("sends").is_empty());
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads")
            .await,
        0,
        "a sent message's uploads are deleted"
    );
    // The same send asked for again is still the message that went out.
    let repeated = h.send("with-files", &[&upload], &[], None).await;
    assert!(repeated.errors.is_empty(), "{:?}", repeated.errors);

    // A message without attachments goes the way it always has.
    let plain = h.send_ok("no-files", &[], &[]).await;
    h.worker.run_once().await.expect("plain sweep");
    assert_eq!(h.row(plain).await.0, "sent");
    assert_eq!(h.gmail.media_sends.lock().expect("sends").len(), 1);
    let json_sends = h.gmail.json_sends.lock().expect("sends").clone();
    assert_eq!(json_sends.len(), 1);
    let raw = String::from_utf8(URL_SAFE_NO_PAD.decode(&json_sends[0]).expect("base64url"))
        .expect("utf8");
    assert!(raw.contains("MIME-Version: 1.0\r\nContent-Type: text/plain; charset=\"UTF-8\"\r\n"));
    assert!(!raw.contains("multipart"));
}

#[tokio::test]
async fn a_file_that_is_gone_fails_the_send_and_frees_its_uploads() {
    let Some(h) = harness().await else { return };

    // Gmail no longer has the message a forwarded attachment came with.
    let upload = h.upload("kept.txt", "text/plain", b"kept").await;
    let gone = h.received(h.account_id, "gone").await;
    let queued = h.send_ok("forward-gone", &[&upload], &[&gone[0]]).await;
    h.worker.run_once().await.expect("sweep");
    let (state, last_error, attempts, needs_attention) = h.row(queued).await;
    assert_eq!(state, "failed");
    assert_eq!(
        last_error,
        Some(AttachmentRefusal::ForwardMissing.to_string())
    );
    assert_eq!(attempts, 1);
    assert!(needs_attention);
    assert!(h.gmail.media_sends.lock().expect("sends").is_empty());

    // The upload outlives the failed message and can go out with a new one.
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads WHERE queue_id IS NULL")
            .await,
        1
    );
    let again = h.send_ok("forward-dropped", &[&upload], &[]).await;

    // An upload that has vanished from under its message.
    sqlx::query("DELETE FROM outbound_attachment_uploads")
        .execute(&h.pool)
        .await
        .expect("lose the upload");
    h.worker.run_once().await.expect("sweep");
    let (state, last_error, _, needs_attention) = h.row(again).await;
    assert_eq!(state, "failed");
    assert_eq!(
        last_error,
        Some(AttachmentRefusal::UploadMissing.to_string())
    );
    assert!(needs_attention);
    assert!(h.gmail.media_sends.lock().expect("sends").is_empty());
    assert!(h.gmail.json_sends.lock().expect("sends").is_empty());
}

#[tokio::test]
async fn cancelled_sends_and_unclaimed_uploads_are_cleaned_up() {
    let Some(h) = harness().await else { return };

    // Cancelling a scheduled message deletes the files it would have sent.
    let scheduled_file = h.upload("later.txt", "text/plain", b"later").await;
    let response = h
        .send(
            "scheduled",
            &[&scheduled_file],
            &[],
            Some("2030-01-01T09:00:00Z"),
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    let json = response.data.into_json().expect("json");
    assert_eq!(json["scheduleSend"]["row"]["state"], "SCHEDULED");
    let row_id = json["scheduleSend"]["row"]["id"].as_str().expect("id");
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads WHERE queue_id IS NOT NULL")
            .await,
        1
    );
    let cancel = h
        .schema
        .execute(
            async_graphql::Request::new(format!(
                r#"mutation {{ cancelScheduledSend(id: "{row_id}", idempotencyKey: "cancel-1") {{ state }} }}"#
            ))
            .data(AuthAccount(h.account_id)),
        )
        .await;
    assert!(cancel.errors.is_empty(), "{:?}", cancel.errors);
    assert_eq!(
        h.count("SELECT count(*) FROM outbound_attachment_uploads")
            .await,
        0
    );

    // The sweep: an upload nobody sent within a day goes; a fresh one and
    // one waiting with a scheduled message stay, however old.
    let stale = h.upload("stale.txt", "text/plain", b"stale").await;
    let fresh = h.upload("fresh.txt", "text/plain", b"fresh").await;
    let waiting = h.upload("waiting.txt", "text/plain", b"waiting").await;
    let response = h
        .send(
            "scheduled-old",
            &[&waiting],
            &[],
            Some("2030-01-01T09:00:00Z"),
        )
        .await;
    assert!(response.errors.is_empty(), "{:?}", response.errors);
    sqlx::query(
        "UPDATE outbound_attachment_uploads SET created_at = now() - interval '24 hours 1 minute' WHERE id = ANY($1)",
    )
    .bind(vec![
        Uuid::parse_str(&stale).expect("uuid"),
        Uuid::parse_str(&waiting).expect("uuid"),
    ])
    .execute(&h.pool)
    .await
    .expect("age uploads");
    sqlx::query(
        "UPDATE outbound_attachment_uploads SET created_at = now() - interval '23 hours 59 minutes' WHERE id = $1",
    )
    .bind(Uuid::parse_str(&fresh).expect("uuid"))
    .execute(&h.pool)
    .await
    .expect("age upload");

    h.worker.sweep_uploads().await;
    let mut left: Vec<(Uuid,)> = sqlx::query_as("SELECT id FROM outbound_attachment_uploads")
        .fetch_all(&h.pool)
        .await
        .expect("uploads");
    left.sort();
    let mut kept = vec![
        (Uuid::parse_str(&fresh).expect("uuid"),),
        (Uuid::parse_str(&waiting).expect("uuid"),),
    ];
    kept.sort();
    assert_eq!(left, kept);
}
