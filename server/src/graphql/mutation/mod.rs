use std::sync::Arc;

use async_graphql::{Context, ID, Object, Result};
use chrono::{Duration, Utc};
use uuid::Uuid;

use super::types::{
    CalendarEvent, CalendarEventInput, CalendarResponse, DeviceRegistration, OutboundQueueRow,
    OutboundQueueState, PushEnvironment, QueueStateEvent, RegisterDeviceInput, SaveDraftInput,
    SavedDraftRef, ScheduleSendInput, SendMessageInput, SendMessagePayload, TriageInput,
    TriagePayload,
};
use crate::backend::{AuthAccount, Backend};
use crate::calendar_write;
use crate::drafts;
use crate::events::{Event, EventBus};
use crate::graphql::QueueConfig;
use crate::push::takes_sealed_alerts;
use crate::queue::{self, SendDraft};
use crate::seal;
use crate::services::{AttachmentRefusal, DeviceKeys};
use crate::sync::SyncService;

mod rows;

use rows::{RowDraft, body_hash, draft_existing_row, draft_row};

#[derive(Default)]
pub struct MutationRoot;

#[Object(name = "Mutation")]
impl MutationRoot {
    /// Apply one triage action to one or more threads. Requires an idempotency
    /// key so retries cannot double-apply.
    async fn triage(&self, ctx: &Context<'_>, input: TriageInput) -> Result<TriagePayload> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            let account = backend
                .store
                .account_by_id(account_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?
                .ok_or_else(|| async_graphql::Error::new("unknown account"))?;
            let label_ids: Vec<Uuid> = input
                .label_ids
                .as_deref()
                .unwrap_or_default()
                .iter()
                .filter_map(|id| Uuid::parse_str(id.as_str()).ok())
                .collect();
            let sync = SyncService::new(backend.clone());
            for id in &input.thread_ids {
                let thread_id = Uuid::parse_str(id.as_str())
                    .map_err(|_| async_graphql::Error::new("invalid thread id"))?;
                sync.triage_thread(
                    &account,
                    thread_id,
                    input.action,
                    &label_ids,
                    input.snooze_until,
                )
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?;
            }
        }
        Ok(TriagePayload {
            thread_ids: input.thread_ids,
            action: input.action,
            applied_at: Utc::now(),
            undo_token: Uuid::new_v4().to_string(),
        })
    }

    /// Release a composed message. Rows start `queued`: the 5s retract window is
    /// client-side, so the server dispatches as soon as the client releases.
    /// A deployment-config grace hold (`graceHoldSeconds`, default 0) may put
    /// the row in `held` and set `retractUntil` without a client request.
    /// Dispatch is idempotent on `idempotencyKey`.
    async fn send_message(
        &self,
        ctx: &Context<'_>,
        input: SendMessageInput,
    ) -> Result<SendMessagePayload> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            return queue::send_now(
                backend,
                account_id,
                SendDraft {
                    from: input.from,
                    to: input.to,
                    cc: input.cc,
                    bcc: input.bcc,
                    subject: input.subject,
                    text: input.body.text,
                    html: input.body.html,
                    in_reply_to_message_id: parse_id(&input.in_reply_to_message_id),
                    send_and_archive: input.send_and_archive,
                    idempotency_key: input.idempotency_key,
                    client_idempotency_key: input.client_idempotency_key,
                    attachment_ids: attachment_ids(
                        input.attachment_ids,
                        AttachmentRefusal::UploadMissing,
                    )?,
                    forward_attachment_ids: attachment_ids(
                        input.forward_attachment_ids,
                        AttachmentRefusal::ForwardMissing,
                    )?,
                },
            )
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()));
        }

        let now = Utc::now();
        let grace_hold_seconds = ctx.data::<QueueConfig>()?.grace_hold_seconds.min(30);
        let (state, hold_until, retract_until) = if grace_hold_seconds > 0 {
            let deadline = now + Duration::seconds(i64::from(grace_hold_seconds));
            (OutboundQueueState::Held, Some(deadline), Some(deadline))
        } else {
            (OutboundQueueState::Queued, None, None)
        };
        let body_sha256 = body_hash(&input.body);

        let row = draft_row(RowDraft {
            account_id: input.account_id.clone(),
            state,
            idempotency_key: input.idempotency_key,
            client_idempotency_key: input.client_idempotency_key,
            to: input.to,
            cc: input.cc,
            bcc: input.bcc,
            subject: input.subject,
            body_sha256: Some(body_sha256),
            in_reply_to_message_id: input.in_reply_to_message_id,
            send_and_archive: input.send_and_archive,
            scheduled_at: None,
            hold_until,
            retract_until,
        });

        publish_queue_state(ctx, &row, None, now)?;
        Ok(SendMessagePayload {
            row,
            deduplicated: false,
        })
    }

    /// Schedule a message. The row survives restarts because the timer wheel is
    /// only an optimization over `scheduled_at` in Postgres.
    async fn schedule_send(
        &self,
        ctx: &Context<'_>,
        input: ScheduleSendInput,
    ) -> Result<SendMessagePayload> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            return queue::schedule(
                backend,
                account_id,
                SendDraft {
                    from: input.from,
                    to: input.to,
                    cc: input.cc,
                    bcc: input.bcc,
                    subject: input.subject,
                    text: input.body.text,
                    html: input.body.html,
                    in_reply_to_message_id: parse_id(&input.in_reply_to_message_id),
                    send_and_archive: input.send_and_archive,
                    idempotency_key: input.idempotency_key,
                    client_idempotency_key: input.client_idempotency_key,
                    attachment_ids: attachment_ids(
                        input.attachment_ids,
                        AttachmentRefusal::UploadMissing,
                    )?,
                    forward_attachment_ids: attachment_ids(
                        input.forward_attachment_ids,
                        AttachmentRefusal::ForwardMissing,
                    )?,
                },
                input.scheduled_at,
            )
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()));
        }

        let now = Utc::now();
        let body_sha256 = body_hash(&input.body);
        let row = draft_row(RowDraft {
            account_id: input.account_id.clone(),
            state: OutboundQueueState::Scheduled,
            idempotency_key: input.idempotency_key,
            client_idempotency_key: input.client_idempotency_key,
            to: input.to,
            cc: input.cc,
            bcc: input.bcc,
            subject: input.subject,
            body_sha256: Some(body_sha256),
            in_reply_to_message_id: input.in_reply_to_message_id,
            send_and_archive: input.send_and_archive,
            scheduled_at: Some(input.scheduled_at),
            hold_until: None,
            retract_until: None,
        });

        publish_queue_state(ctx, &row, Some(OutboundQueueState::Queued), now)?;
        Ok(SendMessagePayload {
            row,
            deduplicated: false,
        })
    }

    /// Cancel a scheduled message before dispatch.
    async fn cancel_scheduled_send(
        &self,
        ctx: &Context<'_>,
        id: ID,
        idempotency_key: String,
    ) -> Result<OutboundQueueRow> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            let id =
                parse_id(&Some(id)).ok_or_else(|| async_graphql::Error::new("invalid queue id"))?;
            return queue::cancel(backend, account_id, id, &idempotency_key)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        let now = Utc::now();
        let row = draft_existing_row(id, OutboundQueueState::Cancelled, idempotency_key, now);
        publish_queue_state(ctx, &row, Some(OutboundQueueState::Scheduled), now)?;
        Ok(row)
    }

    /// Register an APNs device token for new-mail pushes. Re-registering the
    /// same token refreshes it instead of creating a duplicate device.
    async fn register_device(
        &self,
        ctx: &Context<'_>,
        input: RegisterDeviceInput,
    ) -> Result<DeviceRegistration> {
        let token = normalize_device_token(&input.token)?;
        let environment = input.environment.unwrap_or(PushEnvironment::Sandbox);
        let bundle_id = input.bundle_id.unwrap_or_default().trim().to_string();

        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            let device = backend
                .store
                .upsert_push_device_with_relay(
                    account_id,
                    &token,
                    input.platform,
                    environment,
                    &bundle_id,
                    DeviceKeys {
                        relay: input
                            .relay_key
                            .as_deref()
                            .map(str::trim)
                            .filter(|key| !key.is_empty() && key.len() <= 200),
                        alert: input
                            .alert_key
                            .as_deref()
                            .map(str::trim)
                            .filter(|key| seal::device_key(key).is_some()),
                    },
                )
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?;
            return Ok(DeviceRegistration {
                id: device.id.to_string().into(),
                platform: device.platform,
                environment: device.environment,
                topic: device.bundle_id.clone(),
                // The app says what is new itself only when all it will
                // get is the relay's silent push. A sealed alert already
                // says it.
                via_relay: backend.config.push_relay_url.is_some() && !takes_sealed_alerts(&device),
                created_at: device.created_at,
                last_seen_at: device.last_seen_at,
            });
        }

        let now = Utc::now();
        Ok(DeviceRegistration {
            id: ID::from(Uuid::new_v4().to_string()),
            platform: input.platform,
            environment,
            topic: if bundle_id.is_empty() {
                "stub.topic".to_string()
            } else {
                bundle_id
            },
            via_relay: false,
            created_at: now,
            last_seen_at: now,
        })
    }

    /// Drop a device token so this account stops receiving pushes on it.
    async fn unregister_device(&self, ctx: &Context<'_>, token: String) -> Result<bool> {
        let token = normalize_device_token(&token)?;
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            return backend
                .store
                .delete_push_device(account_id, &token)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        Ok(true)
    }

    /// Erases the signed-in account from this server, with everything kept
    /// for it, and gives its permission back to Google. Every device of the
    /// account is signed out by it. Nothing in the mailbox itself changes.
    async fn delete_account(&self, ctx: &Context<'_>) -> Result<bool> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            SyncService::new(backend.clone())
                .delete_account(account_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?;
        }
        Ok(true)
    }

    /// Keeps a message being written as a Gmail draft: a new one, or in
    /// place of the one `input.id` names. Text only.
    async fn save_draft(&self, ctx: &Context<'_>, input: SaveDraftInput) -> Result<SavedDraftRef> {
        let (backend, account_id) = draft_keeper(ctx)?;
        drafts::save(backend, account_id, input)
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))
    }

    /// Deletes a Gmail draft. One already gone is no error.
    async fn delete_draft(&self, ctx: &Context<'_>, id: ID) -> Result<bool> {
        let (backend, account_id) = draft_keeper(ctx)?;
        drafts::delete(backend, account_id, id.as_str())
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))?;
        Ok(true)
    }

    /// Adds an event to one of the account's calendars. Guests are sent
    /// Google's invitation. Needs the account to have allowed calendar
    /// changes (`CalendarEvents.canWrite`).
    async fn create_calendar_event(
        &self,
        ctx: &Context<'_>,
        input: CalendarEventInput,
    ) -> Result<CalendarEvent> {
        let (backend, account_id) = calendar_writer(ctx)?;
        calendar_write::create(backend, account_id, input)
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))
    }

    /// Changes an event. With the id of one occurrence of a repeating event
    /// only that occurrence changes; the pattern itself is not changed here.
    async fn update_calendar_event(
        &self,
        ctx: &Context<'_>,
        id: ID,
        input: CalendarEventInput,
    ) -> Result<CalendarEvent> {
        let (backend, account_id) = calendar_writer(ctx)?;
        calendar_write::update(backend, account_id, id.as_str(), input)
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))
    }

    /// Deletes an event; with a `recurringEventId`, every occurrence.
    async fn delete_calendar_event(&self, ctx: &Context<'_>, id: ID) -> Result<bool> {
        let (backend, account_id) = calendar_writer(ctx)?;
        calendar_write::delete(backend, account_id, id.as_str())
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))?;
        Ok(true)
    }

    /// Answers an invitation; with a `recurringEventId`, for every
    /// occurrence. The organiser is told.
    async fn respond_to_calendar_event(
        &self,
        ctx: &Context<'_>,
        id: ID,
        response: CalendarResponse,
    ) -> Result<CalendarEvent> {
        let (backend, account_id) = calendar_writer(ctx)?;
        calendar_write::respond(backend, account_id, id.as_str(), response)
            .await
            .map_err(|error| async_graphql::Error::new(error.to_string()))
    }

    /// Retract a message during the retract window. Once the provider has
    /// accepted a message it cannot be recalled.
    async fn retract_send(
        &self,
        ctx: &Context<'_>,
        id: ID,
        idempotency_key: String,
    ) -> Result<OutboundQueueRow> {
        if let Some(account_id) = authenticated_account(ctx)? {
            let backend = backend(ctx)?;
            let id =
                parse_id(&Some(id)).ok_or_else(|| async_graphql::Error::new("invalid queue id"))?;
            return queue::retract(backend, account_id, id, &idempotency_key)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        let now = Utc::now();
        let row = draft_existing_row(id, OutboundQueueState::Cancelled, idempotency_key, now);
        publish_queue_state(ctx, &row, Some(OutboundQueueState::Queued), now)?;
        Ok(row)
    }
}

/// Calendar changes go to Google, so they need a signed-in account and a
/// configured Google client; there is no stub for them.
fn draft_keeper<'a>(ctx: &'a Context<'_>) -> Result<(&'a Arc<Backend>, Uuid)> {
    let Some(account_id) = authenticated_account(ctx)? else {
        return Err(async_graphql::Error::new("Drafts are not available here."));
    };
    let backend = backend(ctx)?;
    if backend.gmail.is_none() {
        return Err(async_graphql::Error::new("Drafts are not available here."));
    }
    Ok((backend, account_id))
}

fn calendar_writer<'a>(ctx: &'a Context<'_>) -> Result<(&'a Arc<Backend>, Uuid)> {
    let Some(account_id) = authenticated_account(ctx)? else {
        return Err(async_graphql::Error::new(
            "The calendar is not available here.",
        ));
    };
    let backend = backend(ctx)?;
    if backend.gmail.is_none() {
        return Err(async_graphql::Error::new(
            "The calendar is not available here.",
        ));
    }
    Ok((backend, account_id))
}

fn backend<'a>(ctx: &'a Context<'_>) -> Result<&'a Arc<Backend>> {
    ctx.data::<Arc<Backend>>()
}

/// `Ok(None)` means the schema is running in stub mode (no backend). A backend
/// with no session is an authentication error, never an anonymous send.
fn authenticated_account(ctx: &Context<'_>) -> Result<Option<Uuid>> {
    if ctx.data_opt::<Arc<Backend>>().is_none() {
        return Ok(None);
    }
    match ctx.data_opt::<AuthAccount>() {
        Some(account) => Ok(Some(account.0)),
        None => Err(async_graphql::Error::new("authentication required")),
    }
}

/// APNs tokens are hex strings. Accept upper or lower case and store lower.
fn normalize_device_token(raw: &str) -> Result<String> {
    let token = raw.trim().to_ascii_lowercase();
    if token.len() < 32 || token.len() > 200 || !token.chars().all(|ch| ch.is_ascii_hexdigit()) {
        return Err(async_graphql::Error::new(
            "APNs device token must be 32-200 hexadecimal characters",
        ));
    }
    Ok(token)
}

fn parse_id(id: &Option<ID>) -> Option<Uuid> {
    id.as_ref().and_then(|id| Uuid::parse_str(id.as_str()).ok())
}

/// Attachment ids as the queue takes them. One that is not a UUID names
/// nothing, so it is refused in the words for one that is not there.
fn attachment_ids(ids: Option<Vec<ID>>, missing: AttachmentRefusal) -> Result<Vec<Uuid>> {
    ids.unwrap_or_default()
        .iter()
        .map(|id| {
            Uuid::parse_str(id.as_str()).map_err(|_| async_graphql::Error::new(missing.to_string()))
        })
        .collect()
}

fn publish_queue_state(
    ctx: &Context<'_>,
    row: &OutboundQueueRow,
    previous_state: Option<OutboundQueueState>,
    occurred_at: chrono::DateTime<Utc>,
) -> Result<()> {
    let bus = ctx.data::<EventBus>()?;
    bus.publish(Event::QueueState(Box::new(QueueStateEvent {
        queue_id: row.id.clone(),
        account_id: row.account_id.clone(),
        previous_state,
        state: row.state,
        row: row.clone(),
        occurred_at,
    })));
    Ok(())
}
