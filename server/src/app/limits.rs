//! How much one caller may ask of this server.
//!
//! Signing in goes through Google and a session is a long random token, so
//! guessing a way in is not the danger. Being worn down is: a caller that
//! asks without end, sends bodies without end or holds sockets open. Each
//! limit here is far above what an app in use reaches.

use std::collections::HashMap;
use std::net::SocketAddr;
use std::sync::{Arc, Mutex, PoisonError};
use std::time::Instant;

use axum::extract::{ConnectInfo, Request, State};
use axum::http::header::RETRY_AFTER;
use axum::http::{HeaderMap, HeaderName, StatusCode};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};

use super::AppState;

/// The largest GraphQL request taken. Files go by the upload route, which
/// counts for itself; this covers a long message written in the app.
pub(super) const MAX_GRAPHQL_BYTES: usize = 8 * 1024 * 1024;

/// The apps' deepest operation is five levels and their largest about
/// fifty fields.
pub const MAX_QUERY_DEPTH: usize = 20;

pub const MAX_QUERY_COMPLEXITY: usize = 1000;

const SIGN_IN_BURST: u32 = 30;

const SIGN_IN_PER_MINUTE: u32 = 30;

/// An app that fills an empty mailbox asks often, and a household or an
/// office shares one address.
const REQUEST_BURST: u32 = 600;

const REQUESTS_PER_MINUTE: u32 = 1200;

const SOCKETS_PER_CALLER: u32 = 40;

/// Past this many callers remembered, those owed nothing are forgotten.
const REMEMBERED_CALLERS: usize = 10_000;

struct Bucket {
    left: f64,
    seen: Instant,
}

/// A token bucket for each caller: `burst` at once, refilled at a steady
/// rate.
pub struct RateLimit {
    burst: f64,
    per_second: f64,
    buckets: Mutex<HashMap<String, Bucket>>,
}

impl RateLimit {
    pub fn new(burst: u32, per_minute: u32) -> Self {
        Self {
            burst: f64::from(burst),
            per_second: f64::from(per_minute) / 60.0,
            buckets: Mutex::new(HashMap::new()),
        }
    }

    /// Takes one from the caller's allowance; false when none is left.
    pub fn allows(&self, caller: &str, now: Instant) -> bool {
        let mut buckets = self.buckets.lock().unwrap_or_else(PoisonError::into_inner);
        if buckets.len() >= REMEMBERED_CALLERS && !buckets.contains_key(caller) {
            buckets.retain(|_, bucket| self.refilled(bucket, now) < self.burst);
        }
        let bucket = buckets.entry(caller.to_string()).or_insert(Bucket {
            left: self.burst,
            seen: now,
        });
        bucket.left = self.refilled(bucket, now);
        bucket.seen = now;
        if bucket.left < 1.0 {
            return false;
        }
        bucket.left -= 1.0;
        true
    }

    fn refilled(&self, bucket: &Bucket, now: Instant) -> f64 {
        let waited = now.saturating_duration_since(bucket.seen).as_secs_f64();
        (bucket.left + waited * self.per_second).min(self.burst)
    }

    /// Seconds until a caller that was refused may ask again.
    fn wait_seconds(&self) -> u64 {
        (1.0 / self.per_second).ceil().max(1.0) as u64
    }
}

/// How many sockets each caller holds open.
#[derive(Default)]
pub struct OpenSockets {
    held: Mutex<HashMap<String, u32>>,
}

impl OpenSockets {
    /// A place for one more socket, given back when the guard is dropped;
    /// none when the caller holds as many as it may.
    pub fn open(self: &Arc<Self>, caller: &str) -> Option<SocketPlace> {
        let mut held = self.held.lock().unwrap_or_else(PoisonError::into_inner);
        let count = held.entry(caller.to_string()).or_insert(0);
        if *count >= SOCKETS_PER_CALLER {
            return None;
        }
        *count += 1;
        Some(SocketPlace {
            sockets: self.clone(),
            caller: caller.to_string(),
        })
    }
}

/// One socket's place in a caller's count.
pub struct SocketPlace {
    sockets: Arc<OpenSockets>,
    caller: String,
}

impl Drop for SocketPlace {
    fn drop(&mut self) {
        let mut held = self
            .sockets
            .held
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if let Some(count) = held.get_mut(&self.caller) {
            *count = count.saturating_sub(1);
            if *count == 0 {
                held.remove(&self.caller);
            }
        }
    }
}

/// The limits of one running server.
pub struct Limits {
    /// The header a proxy in front of this server writes the caller's
    /// address in (`CLIENT_ADDRESS_HEADER`). Without one the address the
    /// connection came from is the caller.
    address_header: Option<HeaderName>,
    sign_in: RateLimit,
    requests: RateLimit,
    pub(super) sockets: Arc<OpenSockets>,
}

impl Limits {
    pub fn new(address_header: Option<&str>) -> Self {
        Self {
            address_header: address_header.and_then(|name| name.parse().ok()),
            sign_in: RateLimit::new(SIGN_IN_BURST, SIGN_IN_PER_MINUTE),
            requests: RateLimit::new(REQUEST_BURST, REQUESTS_PER_MINUTE),
            sockets: Arc::new(OpenSockets::default()),
        }
    }
}

/// Who is asking, as far as a limit is concerned: an address.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Caller(pub String);

/// The address a request came from. A proxy that passes requests on adds
/// the address it saw to the end of the header, so the last one is the one
/// to believe; anything before it the caller could have written.
pub(super) fn caller(
    headers: &HeaderMap,
    peer: Option<SocketAddr>,
    address_header: Option<&HeaderName>,
) -> Caller {
    let named = address_header
        .and_then(|name| headers.get(name))
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.rsplit(',').next())
        .map(str::trim)
        .filter(|value| !value.is_empty());
    Caller(match (named, peer) {
        (Some(address), _) => address.to_string(),
        (None, Some(peer)) => peer.ip().to_string(),
        (None, None) => "unknown".to_string(),
    })
}

fn caller_of(state: &AppState, request: &Request) -> Caller {
    let peer = request
        .extensions()
        .get::<ConnectInfo<SocketAddr>>()
        .map(|info| info.0);
    caller(
        request.headers(),
        peer,
        state.limits.address_header.as_ref(),
    )
}

fn refused(limit: &RateLimit) -> Response {
    (
        StatusCode::TOO_MANY_REQUESTS,
        [(RETRY_AFTER, limit.wait_seconds().to_string())],
        "too many requests",
    )
        .into_response()
}

/// Holds the routes that start or finish a sign-in to a few a minute.
pub(super) async fn limit_sign_in(
    State(state): State<AppState>,
    request: Request,
    next: Next,
) -> Response {
    let caller = caller_of(&state, &request);
    if !state.limits.sign_in.allows(&caller.0, Instant::now()) {
        return refused(&state.limits.sign_in);
    }
    next.run(request).await
}

/// Holds everything an app asks to a rate no app in use reaches, and
/// tells the handler who asked.
pub(super) async fn limit_requests(
    State(state): State<AppState>,
    mut request: Request,
    next: Next,
) -> Response {
    let caller = caller_of(&state, &request);
    if !state.limits.requests.allows(&caller.0, Instant::now()) {
        return refused(&state.limits.requests);
    }
    request.extensions_mut().insert(caller);
    next.run(request).await
}

#[cfg(test)]
mod tests;
