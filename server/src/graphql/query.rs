use std::sync::Arc;

use async_graphql::{Context, ID, Object, Result};
use chrono::{DateTime, Utc};
use uuid::Uuid;

use super::types::{
    CalendarEvents, Contact, MailDraft, MailboxDelta, OutboundQueueRow, OutboundQueueState,
    PushDeliveryStats, SearchConnection, SearchScope, SendAsAddress, Thread, Viewer,
};
use crate::backend::{AuthAccount, Backend};
use crate::calendar;
use crate::drafts;
use crate::sync::SyncService;

#[derive(Default)]
pub struct QueryRoot;

#[Object(name = "Query")]
impl QueryRoot {
    /// Incremental mailbox sync. Omit `cursor` for a full snapshot; pass the
    /// previous `nextCursor` for the delta.
    async fn mailbox_delta(
        &self,
        ctx: &Context<'_>,
        cursor: Option<String>,
    ) -> Result<MailboxDelta> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            return backend
                .store
                .mailbox_delta(account_id, cursor.as_deref())
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        Ok(MailboxDelta {
            next_cursor: advance_cursor(cursor.as_deref()),
            has_more: false,
            reset_required: false,
            upserts: Vec::new(),
            labels: Vec::new(),
            deleted_thread_ids: Vec::new(),
        })
    }

    /// Full thread with messages. Returns null when the thread does not exist or
    /// is not visible to the authenticated account.
    async fn thread(&self, ctx: &Context<'_>, id: ID) -> Result<Option<Thread>> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            let thread_id = Uuid::parse_str(id.as_str())
                .map_err(|_| async_graphql::Error::new("invalid thread id"))?;
            // The first open reads the whole conversation from Gmail. If
            // that fails, what is cached is still better than nothing.
            if backend.gmail.is_some() {
                if let Err(error) = SyncService::new(backend.clone())
                    .complete_thread(account_id, thread_id)
                    .await
                {
                    tracing::warn!(%account_id, %thread_id, %error, "could not complete thread from Gmail");
                }
            }
            return backend
                .store
                .thread_full(account_id, thread_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        Ok(None)
    }

    async fn search(
        &self,
        ctx: &Context<'_>,
        query: String,
        limit: Option<i32>,
        cursor: Option<String>,
        scope: Option<SearchScope>,
        #[graphql(desc = "Only threads under this label. With it the query may be empty.")]
        label_id: Option<ID>,
    ) -> Result<SearchConnection> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            let limit = limit.unwrap_or(50);
            let label = match label_id.as_ref() {
                Some(id) => {
                    let id = Uuid::parse_str(id.as_str())
                        .map_err(|_| async_graphql::Error::new("unknown label"))?;
                    let found = backend
                        .store
                        .provider_label_ids(account_id, &[id])
                        .await
                        .map_err(|error| async_graphql::Error::new(error.to_string()))?;
                    Some(
                        found
                            .into_iter()
                            .next()
                            .ok_or_else(|| async_graphql::Error::new("unknown label"))?,
                    )
                }
                None => None,
            };
            // Gmail searches the whole mailbox. The cache only answers when
            // Gmail cannot, so a provider outage still returns something.
            if backend.gmail.is_some() && (!query.trim().is_empty() || label.is_some()) {
                let gmail_query = match scope {
                    Some(SearchScope::Inbox) => format!("in:inbox {query}"),
                    Some(SearchScope::Sent) => format!("in:sent {query}"),
                    Some(SearchScope::Drafts) => format!("in:drafts {query}"),
                    _ => query.clone(),
                };
                let account = backend
                    .store
                    .account_by_id(account_id)
                    .await
                    .map_err(|error| async_graphql::Error::new(error.to_string()))?
                    .ok_or_else(|| async_graphql::Error::new("unknown account"))?;
                let gmail_query = gmail_query.trim();
                match SyncService::new(backend.clone())
                    .search_gmail(
                        &account,
                        (!gmail_query.is_empty()).then_some(gmail_query),
                        label.as_deref(),
                        cursor.as_deref().filter(|page| !page.is_empty()),
                        limit.clamp(1, 50) as u32,
                    )
                    .await
                {
                    Ok((threads, next_cursor)) => {
                        return Ok(SearchConnection {
                            total_estimate: threads.len() as i32,
                            threads,
                            next_cursor,
                        });
                    }
                    Err(error) => {
                        tracing::warn!(%account_id, %error, "gmail search failed; using the cache");
                    }
                }
            }
            return backend
                .store
                .search_threads(account_id, &query, i64::from(limit), scope)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        let _ = (query, limit, cursor, scope, label_id);
        Ok(SearchConnection {
            threads: Vec::new(),
            next_cursor: None,
            total_estimate: 0,
        })
    }

    /// Scheduled view and needs-attention surface.
    async fn outbound_queue(
        &self,
        ctx: &Context<'_>,
        states: Option<Vec<OutboundQueueState>>,
        limit: Option<i32>,
    ) -> Result<Vec<OutboundQueueRow>> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            return backend
                .store
                .list_queue(account_id, states, limit.unwrap_or(100))
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        let _ = (states, limit);
        Ok(Vec::new())
    }

    /// How long a visible alert took on the server: from Gmail's webhook
    /// arriving to Apple's push service accepting the alert. An app measures
    /// its own part from the payload's `eventAt`.
    async fn push_delivery_stats(
        &self,
        ctx: &Context<'_>,
        window_seconds: Option<i32>,
    ) -> Result<PushDeliveryStats> {
        let window = i64::from(window_seconds.unwrap_or(60 * 60));
        if let Some((backend, account_id)) = backend_account(ctx)? {
            return backend
                .store
                .push_delivery_stats(account_id, window)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        Ok(PushDeliveryStats {
            window_seconds: window.clamp(60, 30 * 24 * 60 * 60) as i32,
            total: 0,
            accepted: 0,
            failed: 0,
            unregistered: 0,
            p50_milliseconds: None,
            p95_milliseconds: None,
            last_sent_at: None,
        })
    }

    /// The messages being written that Gmail holds as drafts, the newest
    /// first, read from Gmail on request.
    async fn drafts(&self, ctx: &Context<'_>) -> Result<Vec<MailDraft>> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            if backend.gmail.is_some() {
                return drafts::list(backend, account_id)
                    .await
                    .map_err(|error| async_graphql::Error::new(error.to_string()));
            }
        }
        Ok(Vec::new())
    }

    /// The events that touch `from`..`to` on the calendars the account shows
    /// in Google Calendar, read from Google on request. `hasAccess` is false
    /// when the account has not granted calendar access.
    async fn calendar_events(
        &self,
        ctx: &Context<'_>,
        from: DateTime<Utc>,
        to: DateTime<Utc>,
    ) -> Result<CalendarEvents> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            if backend.gmail.is_some() {
                return calendar::events(backend, account_id, from, to)
                    .await
                    .map_err(|error| async_graphql::Error::new(error.to_string()));
            }
        }
        Ok(CalendarEvents {
            has_access: false,
            can_write: false,
            calendars: Vec::new(),
            events: Vec::new(),
        })
    }

    /// The people the account has exchanged mail with, best first: those it
    /// has written to, most often first, then those who wrote to it.
    async fn contacts(&self, ctx: &Context<'_>, limit: Option<i32>) -> Result<Vec<Contact>> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            let limit = i64::from(limit.unwrap_or(500).clamp(1, 1000));
            return backend
                .store
                .contacts(account_id, limit)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()));
        }
        let _ = limit;
        Ok(Vec::new())
    }

    /// The authenticated account. A server running without a database
    /// returns an account that is plainly made up.
    async fn viewer(&self, ctx: &Context<'_>) -> Result<Viewer> {
        if let Some((backend, account_id)) = backend_account(ctx)? {
            let Some((email, history_id)) = backend
                .store
                .viewer(account_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?
            else {
                return Err(async_graphql::Error::new("account not found"));
            };
            // The app asks for this at every start: a good moment to pick up
            // an alias or a signature changed in Gmail.
            if backend.gmail.is_some() {
                SyncService::new(backend.clone())
                    .refresh_send_as_if_stale(account_id)
                    .await;
            }
            let send_as = backend
                .store
                .send_as(account_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?
                .into_iter()
                .map(|address| SendAsAddress {
                    email: address.email,
                    name: address.name,
                    is_default: address.is_default,
                    signature: address.signature,
                })
                .collect();
            let needs_reconnect = SyncService::new(backend.clone())
                .needs_reconnect(account_id)
                .await;
            let picture_url = backend
                .store
                .account_picture(account_id)
                .await
                .map_err(|error| async_graphql::Error::new(error.to_string()))?;
            return Ok(Viewer {
                account_id: ID::from(account_id.to_string()),
                email,
                provider: "gmail".to_string(),
                sync_cursor: history_id,
                send_as,
                needs_reconnect,
                picture_url,
            });
        }
        Ok(Viewer {
            account_id: ID::from("stub-account"),
            email: "stub@example.invalid".to_string(),
            provider: "gmail".to_string(),
            sync_cursor: "0".to_string(),
            send_as: Vec::new(),
            needs_reconnect: false,
            picture_url: None,
        })
    }
}

fn backend_account<'a>(ctx: &'a Context<'_>) -> Result<Option<(&'a Arc<Backend>, Uuid)>> {
    let Some(backend) = ctx.data_opt::<Arc<Backend>>() else {
        return Ok(None);
    };
    let Some(account) = ctx.data_opt::<AuthAccount>() else {
        return Err(async_graphql::Error::new("authentication required"));
    };
    Ok(Some((backend, account.0)))
}

fn advance_cursor(cursor: Option<&str>) -> String {
    let current = cursor
        .and_then(|value| value.parse::<u64>().ok())
        .unwrap_or(0);
    (current + 1).to_string()
}
