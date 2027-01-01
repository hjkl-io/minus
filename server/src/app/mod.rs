use std::sync::Arc;

use async_graphql::http::ALL_WEBSOCKET_PROTOCOLS;
use async_graphql_axum::{GraphQLProtocol, GraphQLRequest, GraphQLResponse, GraphQLWebSocket};
use axum::{
    Extension, Json, Router,
    extract::{Query, State, WebSocketUpgrade},
    http::{HeaderMap, StatusCode},
    middleware::from_fn_with_state,
    response::{Html, IntoResponse, Response},
    routing::{get, post},
};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sqlx::PgPool;
use tower_http::limit::RequestBodyLimitLayer;
use tower_http::trace::TraceLayer;
use tracing::instrument;

use crate::backend::{AuthAccount, Backend};
use crate::events::EventBus;
use crate::graphql::{MinusEmailSchema, build_schema_with_backend};
use crate::sync::{SyncService, decode_pubsub_push};
use async_graphql::http;
use axum::http::header;

mod files;
pub mod limits;
mod oauth;

use files::{attachment, inline_image, unsubscribe_headers, upload_attachment};
use limits::{Caller, Limits, MAX_GRAPHQL_BYTES, limit_requests, limit_sign_in};
use oauth::{app_token, oauth_callback, oauth_start};

#[derive(Clone)]
pub struct AppState {
    pub schema: MinusEmailSchema,
    pub pool: Option<PgPool>,
    pub backend: Option<Arc<Backend>>,
    pub limits: Arc<Limits>,
}

pub fn build_app(
    pool: Option<PgPool>,
    bus: EventBus,
    grace_hold_seconds: u32,
    backend: Option<Arc<Backend>>,
) -> Router {
    let schema = build_schema_with_backend(bus, grace_hold_seconds, backend.clone());
    let limits =
        Arc::new(Limits::new(backend.as_ref().and_then(|backend| {
            backend.config.client_address_header.as_deref()
        })));
    let state = AppState {
        schema,
        pool,
        backend,
        limits,
    };

    // The playground is a development tool; release builds do not serve it.
    let graphql = if cfg!(debug_assertions) {
        get(graphql_playground).post(graphql_handler)
    } else {
        post(graphql_handler)
    };

    let sign_in = Router::new()
        .route("/oauth/google/start", get(oauth_start))
        .route("/oauth/google/callback", get(oauth_callback))
        .route("/oauth/app/token", post(app_token))
        .route_layer(from_fn_with_state(state.clone(), limit_sign_in));
    let api = Router::new()
        .route(
            "/graphql",
            graphql.layer(RequestBodyLimitLayer::new(MAX_GRAPHQL_BYTES)),
        )
        .route("/graphql/ws", get(graphql_ws))
        .route("/attachments/uploads", post(upload_attachment))
        .route("/attachments/{id}", get(attachment))
        .route("/messages/{id}/inline", get(inline_image))
        .route("/messages/{id}/unsubscribe", get(unsubscribe_headers))
        .route_layer(from_fn_with_state(state.clone(), limit_requests));

    // Google's announcements come from Google's addresses, many accounts
    // through few of them, and each is checked against a secret: no limit
    // by address fits them.
    Router::new()
        .route("/health", get(health))
        .route("/webhooks/gmail", post(gmail_webhook))
        .merge(sign_in)
        .merge(api)
        .layer(TraceLayer::new_for_http())
        .with_state(state)
}

#[derive(Serialize)]
struct HealthResponse {
    status: &'static str,
    service: &'static str,
    version: &'static str,
    database: &'static str,
    now: DateTime<Utc>,
}

#[instrument(skip_all)]
async fn health(State(state): State<AppState>) -> (StatusCode, Json<HealthResponse>) {
    let database = match &state.pool {
        Some(pool) => match sqlx::query("SELECT 1").execute(pool).await {
            Ok(_) => "ok",
            Err(error) => {
                tracing::warn!(%error, "database health check failed");
                "unreachable"
            }
        },
        None => "unconfigured",
    };

    let (status_code, status) = if database == "unreachable" {
        (StatusCode::SERVICE_UNAVAILABLE, "degraded")
    } else {
        (StatusCode::OK, "ok")
    };

    let body = HealthResponse {
        status,
        service: "minus-sync",
        version: env!("CARGO_PKG_VERSION"),
        database,
        now: Utc::now(),
    };

    (status_code, Json(body))
}

async fn graphql_handler(
    State(state): State<AppState>,
    headers: HeaderMap,
    request: GraphQLRequest,
) -> GraphQLResponse {
    let mut request = request.into_inner();
    if let Some(backend) = state.backend.as_ref() {
        if let Some(token) = bearer_token(&headers) {
            match backend.store.lookup_session(token).await {
                Ok(Some(account_id)) => {
                    request = request.data(AuthAccount(account_id));
                }
                Ok(None) => {}
                Err(error) => tracing::warn!(%error, "session lookup failed"),
            }
        }
    }
    state.schema.execute(request).await.into()
}

async fn graphql_ws(
    State(state): State<AppState>,
    Extension(caller): Extension<Caller>,
    protocol: GraphQLProtocol,
    ws: WebSocketUpgrade,
) -> Response {
    let Some(place) = state.limits.sockets.open(&caller.0) else {
        return (StatusCode::TOO_MANY_REQUESTS, "too many open connections").into_response();
    };
    let schema = state.schema.clone();
    let backend = state.backend.clone();
    ws.protocols(ALL_WEBSOCKET_PROTOCOLS)
        .on_upgrade(move |stream| async move {
            let socket = GraphQLWebSocket::new(stream, schema, protocol).on_connection_init(
                move |payload| {
                    let backend = backend.clone();
                    async move {
                        let Some(backend) = backend else {
                            return Ok(async_graphql::Data::default());
                        };
                        let Some(token) = connection_token(&payload) else {
                            return Err(async_graphql::Error::new("authentication required"));
                        };
                        match backend.store.lookup_session(token).await {
                            Ok(Some(account_id)) => {
                                let mut data = async_graphql::Data::default();
                                data.insert(AuthAccount(account_id));
                                Ok(data)
                            }
                            Ok(None) => Err(async_graphql::Error::new("invalid session")),
                            Err(error) => {
                                tracing::error!(%error, "websocket session lookup failed");
                                Err(async_graphql::Error::new("authentication failed"))
                            }
                        }
                    }
                },
            );
            socket.serve().await;
            drop(place);
        })
        .into_response()
}

fn connection_token(payload: &Value) -> Option<&str> {
    payload
        .get("authorization")
        .or_else(|| payload.get("Authorization"))
        .and_then(Value::as_str)
        .or_else(|| payload.get("token").and_then(Value::as_str))
        .and_then(|value| value.strip_prefix("Bearer ").or(Some(value)))
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

async fn graphql_playground() -> Html<String> {
    Html(http::playground_source(
        async_graphql::http::GraphQLPlaygroundConfig::new("/graphql")
            .subscription_endpoint("/graphql/ws"),
    ))
}

#[derive(Debug, Deserialize)]
struct PubSubQuery {
    token: Option<String>,
}

async fn gmail_webhook(
    State(state): State<AppState>,
    Query(query): Query<PubSubQuery>,
    headers: HeaderMap,
    Json(body): Json<Value>,
) -> StatusCode {
    // Start of the notification budget: Gmail delivery event observed by us.
    let received_at = Utc::now();
    let Some(backend) = state.backend.as_ref() else {
        return StatusCode::SERVICE_UNAVAILABLE;
    };
    let expected = backend
        .config
        .gmail
        .as_ref()
        .and_then(|gmail| gmail.pubsub_verification_token.as_deref());
    let Some(expected) = expected else {
        tracing::error!("GMAIL_PUBSUB_VERIFICATION_TOKEN is unset; rejecting unauthenticated push");
        return StatusCode::SERVICE_UNAVAILABLE;
    };
    let provided = query.token.as_deref().or_else(|| {
        headers
            .get("x-goog-channel-token")
            .and_then(|v| v.to_str().ok())
    });
    if provided != Some(expected) {
        return StatusCode::UNAUTHORIZED;
    }

    let (email, history_id) = match decode_pubsub_push(&body) {
        Ok(Some(value)) => value,
        Ok(None) => return StatusCode::BAD_REQUEST,
        Err(error) => {
            tracing::warn!(%error, "malformed pubsub push body");
            return StatusCode::BAD_REQUEST;
        }
    };

    let sync = SyncService::new(backend.clone());
    tokio::spawn(async move {
        if let Err(error) = sync.handle_push_at(&email, &history_id, received_at).await {
            tracing::error!(%history_id, %error, "gmail push processing failed");
        }
    });
    StatusCode::NO_CONTENT
}

/// The value of one query parameter, percent-decoded as RFC 3986 has it:
/// `%XX` is a byte of UTF-8 and a `+` is a plus, which is how
/// `URLComponents` on the phone writes a query. Empty when absent.
fn query_value(query: Option<&str>, name: &str) -> String {
    let Some(value) = query.unwrap_or_default().split('&').find_map(|pair| {
        let (key, value) = pair.split_once('=').unwrap_or((pair, ""));
        (key == name).then_some(value)
    }) else {
        return String::new();
    };
    let bytes = value.as_bytes();
    let hex = |index: usize| {
        bytes
            .get(index)
            .and_then(|byte| char::from(*byte).to_digit(16))
    };
    let mut decoded = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if bytes[index] == b'%' {
            if let (Some(high), Some(low)) = (hex(index + 1), hex(index + 2)) {
                decoded.push((high * 16 + low) as u8);
                index += 3;
                continue;
            }
        }
        decoded.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&decoded).into_owned()
}

fn bearer_token(headers: &HeaderMap) -> Option<&str> {
    headers
        .get(header::AUTHORIZATION)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.strip_prefix("Bearer "))
        .map(str::trim)
        .filter(|value| !value.is_empty())
}

#[cfg(test)]
mod tests;
