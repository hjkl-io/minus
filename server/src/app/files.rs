//! Attachments, inline images, unsubscribe headers and uploads over HTTP.

use axum::{
    Json,
    body::Body,
    extract::{Path, Query, RawQuery, State},
    http::{HeaderMap, StatusCode},
    response::{IntoResponse, Response},
};
use futures::StreamExt;
use serde::{Deserialize, Serialize};

use crate::crypto::SEAL_OVERHEAD;
use crate::gmail::{attachment_filename, safe_content_type};
use crate::services::MAX_ATTACHMENT_BYTES;
use crate::sync::SyncService;
use axum::http::header;

use super::{AppState, bearer_token, query_value};

/// An attachment's content for the signed-in account. Another account's
/// attachment id answers 404, the same as one that does not exist.
pub(super) async fn attachment(
    State(state): State<AppState>,
    Path(id): Path<String>,
    headers: HeaderMap,
) -> Response {
    let Some(backend) = state.backend.as_ref() else {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    };
    let account_id = match bearer_token(&headers) {
        Some(token) => match backend.store.lookup_session(token).await {
            Ok(Some(account_id)) => account_id,
            Ok(None) => return StatusCode::UNAUTHORIZED.into_response(),
            Err(error) => {
                tracing::warn!(%error, "session lookup failed");
                return StatusCode::INTERNAL_SERVER_ERROR.into_response();
            }
        },
        None => return StatusCode::UNAUTHORIZED.into_response(),
    };
    let Ok(attachment_id) = uuid::Uuid::parse_str(&id) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    match SyncService::new(backend.clone())
        .attachment(account_id, attachment_id)
        .await
    {
        Ok(Some(file)) => (
            [
                (header::CONTENT_TYPE, safe_content_type(&file.content_type)),
                // The app saves the content to a file; nothing should ever
                // render it in place.
                (header::CONTENT_DISPOSITION, "attachment".to_string()),
                (header::CACHE_CONTROL, "private, no-store".to_string()),
                (header::X_CONTENT_TYPE_OPTIONS, "nosniff".to_string()),
            ],
            file.bytes,
        )
            .into_response(),
        Ok(None) => StatusCode::NOT_FOUND.into_response(),
        Err(error) => {
            tracing::warn!(%error, %attachment_id, "attachment download failed");
            StatusCode::BAD_GATEWAY.into_response()
        }
    }
}

/// How one of the signed-in account's messages says its mailing can be
/// left: the two headers as the sender wrote them, for the app to act on.
/// They are read from the mail service when asked and not kept.
pub(super) async fn unsubscribe_headers(
    State(state): State<AppState>,
    Path(id): Path<String>,
    headers: HeaderMap,
) -> Response {
    let Some(backend) = state.backend.as_ref() else {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    };
    let account_id = match bearer_token(&headers) {
        Some(token) => match backend.store.lookup_session(token).await {
            Ok(Some(account_id)) => account_id,
            Ok(None) => return StatusCode::UNAUTHORIZED.into_response(),
            Err(error) => {
                tracing::warn!(%error, "session lookup failed");
                return StatusCode::INTERNAL_SERVER_ERROR.into_response();
            }
        },
        None => return StatusCode::UNAUTHORIZED.into_response(),
    };
    let Ok(message_id) = uuid::Uuid::parse_str(&id) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    match SyncService::new(backend.clone())
        .unsubscribe_headers(account_id, message_id)
        .await
    {
        Ok(Some((list, post))) => (
            [(header::CACHE_CONTROL, "private, no-store".to_string())],
            axum::Json(serde_json::json!({ "list": list, "post": post })),
        )
            .into_response(),
        Ok(None) => StatusCode::NOT_FOUND.into_response(),
        Err(error) => {
            tracing::warn!(%error, "unsubscribe headers could not be read");
            StatusCode::BAD_GATEWAY.into_response()
        }
    }
}

#[derive(Debug, Deserialize)]
pub(super) struct InlineImageQuery {
    pub(super) cid: String,
}

/// An image one of the signed-in account's messages shows in place, asked
/// for by the id its HTML uses (`cid:`). Only images are served, and only
/// kinds a browser draws without running anything.
pub(super) async fn inline_image(
    State(state): State<AppState>,
    Path(id): Path<String>,
    Query(query): Query<InlineImageQuery>,
    headers: HeaderMap,
) -> Response {
    let Some(backend) = state.backend.as_ref() else {
        return StatusCode::SERVICE_UNAVAILABLE.into_response();
    };
    let account_id = match bearer_token(&headers) {
        Some(token) => match backend.store.lookup_session(token).await {
            Ok(Some(account_id)) => account_id,
            Ok(None) => return StatusCode::UNAUTHORIZED.into_response(),
            Err(error) => {
                tracing::warn!(%error, "session lookup failed");
                return StatusCode::INTERNAL_SERVER_ERROR.into_response();
            }
        },
        None => return StatusCode::UNAUTHORIZED.into_response(),
    };
    let Ok(message_id) = uuid::Uuid::parse_str(&id) else {
        return StatusCode::NOT_FOUND.into_response();
    };
    match SyncService::new(backend.clone())
        .inline_image(account_id, message_id, query.cid.trim())
        .await
    {
        Ok(Some(file)) => {
            let content_type = safe_content_type(&file.content_type);
            const DRAWN: [&str; 6] = [
                "image/png",
                "image/jpeg",
                "image/gif",
                "image/webp",
                "image/bmp",
                "image/heic",
            ];
            if !DRAWN.contains(&content_type.as_str()) {
                return StatusCode::NOT_FOUND.into_response();
            }
            (
                [
                    (header::CONTENT_TYPE, content_type),
                    (header::CACHE_CONTROL, "private, no-store".to_string()),
                    (header::X_CONTENT_TYPE_OPTIONS, "nosniff".to_string()),
                ],
                file.bytes,
            )
                .into_response()
        }
        Ok(None) => StatusCode::NOT_FOUND.into_response(),
        Err(error) => {
            tracing::warn!(%error, %message_id, "inline image download failed");
            StatusCode::BAD_GATEWAY.into_response()
        }
    }
}

/// What a stored upload is known by. `id` is what `attachmentIds` of a
/// send takes.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct UploadResponse {
    pub(super) id: String,
    pub(super) filename: String,
    pub(super) content_type: String,
    pub(super) size_bytes: i64,
    pub(super) sha256: String,
}

/// Takes a file the signed-in account means to send with a message. The
/// request body is the file; its name is the `filename` query parameter and
/// its type the `Content-Type` header.
///
/// The body is read as it arrives and counted here. axum's own limit only
/// guards the extractors that buffer a body, and this is not one of them.
pub(super) async fn upload_attachment(
    State(state): State<AppState>,
    RawQuery(query): RawQuery,
    headers: HeaderMap,
    body: Body,
) -> Response {
    let Some(backend) = state.backend.as_ref() else {
        return refuse_upload(
            body,
            StatusCode::SERVICE_UNAVAILABLE,
            "backend is not configured",
        )
        .await;
    };
    let account_id = match bearer_token(&headers) {
        Some(token) => match backend.store.lookup_session(token).await {
            Ok(Some(account_id)) => account_id,
            Ok(None) => return refuse_upload(body, StatusCode::UNAUTHORIZED, "").await,
            Err(error) => {
                tracing::warn!(%error, "session lookup failed");
                return refuse_upload(body, StatusCode::INTERNAL_SERVER_ERROR, "").await;
            }
        },
        None => return refuse_upload(body, StatusCode::UNAUTHORIZED, "").await,
    };

    let filename = attachment_filename(&query_value(query.as_deref(), "filename"));
    let content_type = headers
        .get(header::CONTENT_TYPE)
        .and_then(|value| value.to_str().ok())
        .map(safe_content_type)
        .unwrap_or_else(|| "application/octet-stream".to_string());
    let declared = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|value| value.to_str().ok())
        .and_then(|value| value.parse::<usize>().ok());

    let content = match read_upload(body, declared).await {
        Ok(content) => content,
        Err((status, message)) => return (status, message).into_response(),
    };
    match backend
        .store
        .save_upload(account_id, &filename, &content_type, content)
        .await
    {
        Ok(upload) => {
            tracing::debug!(
                %account_id,
                upload_id = %upload.id,
                size_bytes = upload.size_bytes,
                "attachment uploaded"
            );
            (
                StatusCode::CREATED,
                Json(UploadResponse {
                    id: upload.id.to_string(),
                    filename: upload.filename,
                    content_type: upload.content_type,
                    size_bytes: upload.size_bytes,
                    sha256: upload.sha256,
                }),
            )
                .into_response()
        }
        Err(error) => {
            tracing::error!(%error, %account_id, "attachment upload could not be stored");
            (
                StatusCode::INTERNAL_SERVER_ERROR,
                "The file could not be stored.",
            )
                .into_response()
        }
    }
}

/// How much of a refused upload is still read. A client that is sending
/// when the connection closes may never see the answer, so the rest of the
/// body is taken and thrown away, within reason.
pub(super) const UPLOAD_DRAIN_BYTES: usize = 2 * MAX_ATTACHMENT_BYTES;

/// Reads an upload into one buffer with room left to seal it in place. No
/// more than the limit is ever held: a longer body is dropped at once and
/// only counted from there on.
pub(super) async fn read_upload(
    body: Body,
    declared: Option<usize>,
) -> Result<Vec<u8>, (StatusCode, &'static str)> {
    let mut too_large = declared.is_some_and(|length| length > MAX_ATTACHMENT_BYTES);
    let mut content = if too_large {
        Vec::new()
    } else {
        Vec::with_capacity(declared.unwrap_or(0) + SEAL_OVERHEAD)
    };
    let mut seen = 0usize;
    let mut stream = body.into_data_stream();
    while let Some(chunk) = stream.next().await {
        let Ok(chunk) = chunk else {
            return Err((StatusCode::BAD_REQUEST, "The upload was interrupted."));
        };
        seen += chunk.len();
        if too_large {
            if seen > UPLOAD_DRAIN_BYTES {
                break;
            }
        } else if seen > MAX_ATTACHMENT_BYTES {
            too_large = true;
            content = Vec::new();
        } else {
            content.extend_from_slice(&chunk);
        }
    }
    if too_large {
        return Err((
            StatusCode::PAYLOAD_TOO_LARGE,
            "The file is larger than 18 MB.",
        ));
    }
    if content.is_empty() {
        return Err((StatusCode::BAD_REQUEST, "The file is empty."));
    }
    Ok(content)
}

/// Answers an upload that is not going to be taken, once what the client
/// is still sending has been read and thrown away.
pub(super) async fn refuse_upload(
    body: Body,
    status: StatusCode,
    message: &'static str,
) -> Response {
    let mut seen = 0usize;
    let mut stream = body.into_data_stream();
    while let Some(Ok(chunk)) = stream.next().await {
        seen += chunk.len();
        if seen > UPLOAD_DRAIN_BYTES {
            break;
        }
    }
    (status, message).into_response()
}
