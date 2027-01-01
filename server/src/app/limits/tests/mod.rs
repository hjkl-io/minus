use std::time::Duration;

use reqwest::Client;
use serde_json::{Value, json};
use tokio::net::TcpListener;

use super::*;
use crate::app::build_app;
use crate::events::EventBus;

#[test]
fn a_caller_gets_its_burst_and_then_the_steady_rate() {
    let limit = RateLimit::new(3, 60);
    let start = Instant::now();
    assert!(limit.allows("a", start));
    assert!(limit.allows("a", start));
    assert!(limit.allows("a", start));
    assert!(!limit.allows("a", start), "the burst is spent");
    assert!(limit.allows("b", start), "another caller is not held back");

    let later = start + Duration::from_secs(1);
    assert!(limit.allows("a", later), "one a second comes back");
    assert!(!limit.allows("a", later));
}

#[test]
fn waiting_never_gives_more_than_the_burst() {
    let limit = RateLimit::new(2, 60);
    let start = Instant::now();
    assert!(limit.allows("a", start));
    let much_later = start + Duration::from_secs(3600);
    assert!(limit.allows("a", much_later));
    assert!(limit.allows("a", much_later));
    assert!(!limit.allows("a", much_later));
}

#[test]
fn callers_owed_nothing_are_forgotten_when_there_are_too_many() {
    let limit = RateLimit::new(1, 60);
    let start = Instant::now();
    for index in 0..REMEMBERED_CALLERS {
        assert!(limit.allows(&format!("caller-{index}"), start));
    }
    let later = start + Duration::from_secs(120);
    assert!(limit.allows("one-more", later));
    let remembered = limit.buckets.lock().expect("buckets").len();
    assert_eq!(remembered, 1);
}

#[test]
fn a_caller_holds_only_so_many_sockets() {
    let sockets = Arc::new(OpenSockets::default());
    let mut places: Vec<SocketPlace> = (0..SOCKETS_PER_CALLER)
        .map(|_| sockets.open("a").expect("a place"))
        .collect();
    assert!(sockets.open("a").is_none());
    assert!(sockets.open("b").is_some());

    places.pop();
    assert!(
        sockets.open("a").is_some(),
        "a closed socket frees its place"
    );
}

#[test]
fn the_caller_is_the_last_address_a_proxy_wrote() {
    let peer: SocketAddr = "10.0.0.1:4000".parse().expect("address");
    let name: HeaderName = "x-forwarded-for".parse().expect("name");
    let mut headers = HeaderMap::new();

    assert_eq!(caller(&headers, Some(peer), None).0, "10.0.0.1");
    assert_eq!(caller(&headers, Some(peer), Some(&name)).0, "10.0.0.1");
    assert_eq!(caller(&headers, None, None).0, "unknown");

    headers.insert(&name, "198.51.100.9, 203.0.113.7".parse().expect("value"));
    assert_eq!(caller(&headers, Some(peer), Some(&name)).0, "203.0.113.7");
    // The header is believed only when the server is told a proxy writes it.
    assert_eq!(caller(&headers, Some(peer), None).0, "10.0.0.1");
}

async fn serve_stub() -> String {
    let app = build_app(None, EventBus::new(16), 0, None);
    let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
    let address = listener.local_addr().expect("address");
    tokio::spawn(async move {
        axum::serve(
            listener,
            app.into_make_service_with_connect_info::<SocketAddr>(),
        )
        .await
        .expect("serve");
    });
    format!("http://{address}")
}

#[tokio::test]
async fn sign_in_is_refused_past_its_burst_and_the_rest_still_answers() {
    let base = serve_stub().await;
    let http = Client::new();
    for _ in 0..SIGN_IN_BURST {
        let status = http
            .post(format!("{base}/oauth/app/token"))
            .send()
            .await
            .expect("answer")
            .status();
        assert_ne!(status, StatusCode::TOO_MANY_REQUESTS);
    }
    let refused = http
        .post(format!("{base}/oauth/app/token"))
        .send()
        .await
        .expect("answer");
    assert_eq!(refused.status(), StatusCode::TOO_MANY_REQUESTS);
    assert!(refused.headers().contains_key("retry-after"));

    let health = http
        .get(format!("{base}/health"))
        .send()
        .await
        .expect("answer");
    assert_eq!(health.status(), StatusCode::OK);
}

#[tokio::test]
async fn a_query_deeper_than_any_app_sends_is_refused() {
    let base = serve_stub().await;
    let depth = MAX_QUERY_DEPTH + 1;
    let query = format!(
        "{{ __schema {{ types {{ fields {{ type {}name{} }} }} }} }}",
        "{ ofType ".repeat(depth),
        " }".repeat(depth)
    );
    let answer: Value = Client::new()
        .post(format!("{base}/graphql"))
        .json(&json!({ "query": query }))
        .send()
        .await
        .expect("answer")
        .json()
        .await
        .expect("json");
    let message = answer["errors"][0]["message"].as_str().expect("an error");
    assert!(message.contains("nested too deep"), "{message}");
}

#[tokio::test]
async fn a_graphql_body_past_the_limit_is_refused() {
    let base = serve_stub().await;
    let answer = Client::new()
        .post(format!("{base}/graphql"))
        .header("content-type", "application/json")
        .body(vec![b' '; MAX_GRAPHQL_BYTES + 1])
        .send()
        .await
        .expect("answer");
    assert_eq!(answer.status(), StatusCode::PAYLOAD_TOO_LARGE);
}
