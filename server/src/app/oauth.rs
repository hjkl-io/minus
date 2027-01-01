//! Signing in with Google, and the token the app gets at the end of it.

use axum::{
    Json,
    extract::{Query, State},
    http::StatusCode,
    response::{IntoResponse, Redirect, Response},
};
use chrono::Utc;
use serde::Deserialize;

use crate::sync::SyncService;

use super::AppState;

/// Both apps claim this scheme inside their web authentication session.
pub(super) const DEFAULT_APP_REDIRECT_URI: &str = "minus://auth";

#[derive(Debug, Deserialize)]
pub(super) struct OAuthStartQuery {
    pub(super) challenge: Option<String>,
}

/// Start sign-in for one app instance. `challenge` is the PKCE S256 challenge
/// for a verifier the app keeps; it travels through Google in the signed state
/// so the result can only be redeemed by the app that started the flow.
pub(super) async fn oauth_start(
    State(state): State<AppState>,
    Query(query): Query<OAuthStartQuery>,
) -> Response {
    let Some(challenge) = query.challenge.filter(|value| is_pkce_challenge(value)) else {
        return (StatusCode::BAD_REQUEST, "start sign-in from the Minus app").into_response();
    };
    let Some(backend) = state.backend.as_ref() else {
        return (StatusCode::SERVICE_UNAVAILABLE, "backend is not configured").into_response();
    };
    let Ok(gmail) = backend.gmail() else {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            "Gmail OAuth is not configured",
        )
            .into_response();
    };
    let state_value = backend
        .store
        .crypto()
        .sign_state(&challenge, Utc::now().timestamp());
    Redirect::temporary(&gmail.authorize_url(&state_value, None)).into_response()
}

#[derive(Debug, Deserialize)]
pub(super) struct OAuthCallbackQuery {
    pub(super) code: Option<String>,
    pub(super) state: Option<String>,
    pub(super) error: Option<String>,
}

#[expect(
    clippy::too_many_lines,
    reason = "longer than the limit when the limit arrived; to be split"
)]
pub(super) async fn oauth_callback(
    State(state): State<AppState>,
    Query(query): Query<OAuthCallbackQuery>,
) -> Response {
    if let Some(error) = query.error.as_deref() {
        tracing::warn!(%error, "google oauth returned an error");
        return (StatusCode::BAD_REQUEST, "Google sign-in was not completed").into_response();
    }
    let Some(backend) = state.backend.as_ref() else {
        return (StatusCode::SERVICE_UNAVAILABLE, "backend is not configured").into_response();
    };
    let (Some(code), Some(state_value)) = (query.code.as_deref(), query.state.as_deref()) else {
        return (StatusCode::BAD_REQUEST, "missing OAuth code or state").into_response();
    };
    let Some(challenge) = backend.store.crypto().verify_state(state_value, 600) else {
        return (StatusCode::BAD_REQUEST, "OAuth state is invalid or expired").into_response();
    };
    let Ok(gmail) = backend.gmail() else {
        return (
            StatusCode::SERVICE_UNAVAILABLE,
            "Gmail OAuth is not configured",
        )
            .into_response();
    };

    let token = match gmail.exchange_code(code).await {
        Ok(token) => token,
        Err(error) => {
            tracing::warn!(%error, "oauth code exchange failed");
            return (StatusCode::BAD_GATEWAY, "Google sign-in failed").into_response();
        }
    };
    let profile = match gmail.profile(&token.access_token).await {
        Ok(profile) => profile,
        Err(error) => {
            tracing::warn!(%error, "gmail profile lookup failed");
            return (StatusCode::BAD_GATEWAY, "Google profile lookup failed").into_response();
        }
    };
    let account = match backend
        .store
        .upsert_account(&profile.email_address, &profile.email_address)
        .await
    {
        Ok(account) => account,
        Err(error) => {
            tracing::error!(%error, "account upsert failed");
            return (StatusCode::INTERNAL_SERVER_ERROR, "account setup failed").into_response();
        }
    };
    // The account's picture, for the app to show beside it. Nothing waits
    // on it: an account that kept its profile to itself has none.
    match gmail.picture(&token.access_token).await {
        Ok(picture) => {
            if let Err(error) = backend
                .store
                .set_account_picture(account.id, picture.as_deref())
                .await
            {
                tracing::warn!(%error, "account picture was not kept");
            }
        }
        Err(error) => tracing::debug!(%error, "no account picture"),
    }
    let expires_at = Utc::now() + chrono::Duration::seconds(token.expires_in.max(60));
    let scopes: Vec<String> = token
        .scope
        .as_deref()
        .map(|scope| scope.split_whitespace().map(str::to_string).collect())
        .unwrap_or_default();
    if let Err(error) = backend
        .store
        .save_tokens(
            &account,
            token.refresh_token.as_deref(),
            Some(&token.access_token),
            Some(expires_at),
            &scopes,
        )
        .await
    {
        tracing::error!(%error, "token persistence failed");
        return (
            StatusCode::INTERNAL_SERVER_ERROR,
            "credential storage failed",
        )
            .into_response();
    }

    let auth_code = match backend.store.create_auth_code(account.id, &challenge).await {
        Ok(auth_code) => auth_code,
        Err(error) => {
            tracing::error!(%error, "sign-in code creation failed");
            return (StatusCode::INTERNAL_SERVER_ERROR, "sign-in failed").into_response();
        }
    };

    // Index in the background; the client can start with an empty mailbox and
    // receive list patches as the cache fills.
    let sync = SyncService::new(backend.clone());
    let account_for_index = account.clone();
    tokio::spawn(async move {
        if let Err(error) = sync.index_at_sign_in(&account_for_index).await {
            tracing::error!(account_id = %account_for_index.id, %error, "initial index failed");
        }
    });

    let redirect = backend
        .config
        .app_redirect_uri
        .as_deref()
        .unwrap_or(DEFAULT_APP_REDIRECT_URI);
    let mut url = match url::Url::parse(redirect) {
        Ok(url) => url,
        Err(_) => {
            return (
                StatusCode::INTERNAL_SERVER_ERROR,
                "app redirect is misconfigured",
            )
                .into_response();
        }
    };
    url.query_pairs_mut().append_pair("code", &auth_code);
    Redirect::temporary(url.as_str()).into_response()
}

/// An S256 challenge is a base64url SHA-256 digest: exactly 43 characters.
pub(super) fn is_pkce_challenge(value: &str) -> bool {
    value.len() == 43
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || byte == b'-' || byte == b'_')
}

#[derive(Deserialize)]
pub(super) struct AppTokenRequest {
    pub(super) code: String,
    pub(super) verifier: String,
}

/// Redeem a one-time sign-in code for a session token.
pub(super) async fn app_token(
    State(state): State<AppState>,
    Json(request): Json<AppTokenRequest>,
) -> Response {
    let Some(backend) = state.backend.as_ref() else {
        return (StatusCode::SERVICE_UNAVAILABLE, "backend is not configured").into_response();
    };
    let account_id = match backend
        .store
        .redeem_auth_code(&request.code, &request.verifier)
        .await
    {
        Ok(Some(account_id)) => account_id,
        Ok(None) => {
            return (
                StatusCode::UNAUTHORIZED,
                "sign-in code is invalid or expired",
            )
                .into_response();
        }
        Err(error) => {
            tracing::error!(%error, "sign-in code redemption failed");
            return (StatusCode::INTERNAL_SERVER_ERROR, "sign-in failed").into_response();
        }
    };
    match backend.store.create_session(account_id).await {
        Ok(session) => Json(serde_json::json!({
            "accountId": account_id.to_string(),
            "sessionToken": session,
        }))
        .into_response(),
        Err(error) => {
            tracing::error!(%error, "session creation failed");
            (StatusCode::INTERNAL_SERVER_ERROR, "sign-in failed").into_response()
        }
    }
}
