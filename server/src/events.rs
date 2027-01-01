use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};
use sqlx::PgPool;
use sqlx::postgres::PgListener;
use tokio::sync::broadcast;
use uuid::Uuid;

use crate::graphql::types::{ListPatch, QueueStateEvent, ThreadUpdate};
use std::fmt;
use tokio::runtime::Handle;
use tokio::time;

/// Postgres channel used for cross-replica subscription fan-out.
pub const NOTIFY_CHANNEL: &str = "minus_events";

/// `pg_notify` rejects payloads larger than 8000 bytes. Leave room for the
/// channel name and envelope bookkeeping.
const NOTIFY_PAYLOAD_LIMIT: usize = 7_800;

/// Fan-out event for GraphQL subscriptions.
///
/// Local delivery is an optimization: Postgres `LISTEN/NOTIFY` carries the same
/// event to subscribers on other replicas. A restarted or different replica can
/// still rebuild subscription truth from Postgres, so a dropped notification is
/// never the only copy of durable state.
#[derive(Clone, Debug, Serialize, Deserialize)]
pub enum Event {
    ListPatch(ListPatch),
    ThreadUpdate(ThreadUpdate),
    QueueState(Box<QueueStateEvent>),
}

impl Event {
    /// Shrink an event that exceeds the `NOTIFY` payload limit into a signal
    /// that tells clients to reconcile from the authoritative mailbox delta.
    fn degraded(&self) -> Event {
        match self {
            Event::ListPatch(patch) => Event::ListPatch(ListPatch {
                account_id: patch.account_id.clone(),
                cursor: patch.cursor.clone(),
                reset_required: true,
                upserts: Vec::new(),
                deleted_thread_ids: Vec::new(),
            }),
            Event::ThreadUpdate(update) => Event::ThreadUpdate(ThreadUpdate {
                thread_id: update.thread_id.clone(),
                kind: update.kind,
                thread: None,
                occurred_at: update.occurred_at,
            }),
            Event::QueueState(event) => {
                let mut event = event.clone();
                event.row.audit.clear();
                Event::QueueState(event)
            }
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
struct Envelope {
    origin: String,
    event: Event,
}

#[derive(Clone)]
pub struct EventBus {
    sender: broadcast::Sender<Event>,
    origin: Arc<str>,
    pool: Option<PgPool>,
}

impl EventBus {
    pub fn new(capacity: usize) -> Self {
        Self::build(capacity, None)
    }

    /// Bus backed by Postgres `LISTEN/NOTIFY`. Events published here reach
    /// subscribers on every replica connected to the same database.
    pub fn with_pool(capacity: usize, pool: PgPool) -> Self {
        Self::build(capacity, Some(pool))
    }

    fn build(capacity: usize, pool: Option<PgPool>) -> Self {
        let (sender, _receiver) = broadcast::channel(capacity.max(1));
        let origin: Arc<str> = Arc::from(Uuid::new_v4().to_string());
        Self {
            sender,
            origin,
            pool,
        }
    }

    pub fn subscribe(&self) -> broadcast::Receiver<Event> {
        self.sender.subscribe()
    }

    /// Publish locally and, when a database is attached, notify other replicas.
    /// Publishing with no active subscribers is not an error.
    pub fn publish(&self, event: Event) {
        self.deliver(event.clone());
        if let Some(payload) = encode_notification(&self.origin, &event) {
            self.notify(payload);
        }
    }

    fn deliver(&self, event: Event) {
        let _ = self.sender.send(event);
    }

    fn notify(&self, payload: String) {
        let Some(pool) = self.pool.clone() else {
            return;
        };
        let Ok(handle) = Handle::try_current() else {
            return;
        };
        handle.spawn(async move {
            if let Err(error) = sqlx::query("SELECT pg_notify($1, $2)")
                .bind(NOTIFY_CHANNEL)
                .bind(payload)
                .execute(&pool)
                .await
            {
                tracing::warn!(%error, "postgres event fan-out failed");
            }
        });
    }

    /// Subscribe to the Postgres channel and relay remote events into the local
    /// broadcast bus. Returns once the initial `LISTEN` is active so a caller
    /// cannot publish into a not-yet-listening replica.
    pub async fn start_listener(&self) -> anyhow::Result<()> {
        let Some(pool) = self.pool.clone() else {
            return Ok(());
        };
        let mut listener = PgListener::connect_with(&pool).await?;
        listener.listen(NOTIFY_CHANNEL).await?;
        let sender = self.sender.clone();
        let origin = self.origin.clone();
        tokio::spawn(async move {
            let mut listener = listener;
            loop {
                match listener.recv().await {
                    Ok(notification) => {
                        let Some(envelope) = decode_notification(notification.payload()) else {
                            tracing::warn!("ignoring malformed postgres event notification");
                            continue;
                        };
                        if envelope.origin.as_str() != origin.as_ref() {
                            let _ = sender.send(envelope.event);
                        }
                    }
                    Err(error) => {
                        tracing::warn!(%error, "postgres event listener disconnected; reconnecting");
                        loop {
                            time::sleep(Duration::from_secs(1)).await;
                            match PgListener::connect_with(&pool).await {
                                Ok(mut reconnected) => {
                                    match reconnected.listen(NOTIFY_CHANNEL).await {
                                        Ok(()) => {
                                            listener = reconnected;
                                            break;
                                        }
                                        Err(error) => tracing::warn!(
                                            %error,
                                            "postgres event listener re-listen failed"
                                        ),
                                    }
                                }
                                Err(error) => {
                                    tracing::warn!(%error, "postgres event listener reconnect failed")
                                }
                            }
                        }
                    }
                }
            }
        });
        Ok(())
    }
}

fn encode_notification(origin: &str, event: &Event) -> Option<String> {
    encode_envelope(origin, event).or_else(|| {
        let degraded = event.degraded();
        let payload = encode_envelope(origin, &degraded)?;
        tracing::debug!(
            event_len = payload.len(),
            "degraded oversized event notification to a reset signal"
        );
        Some(payload)
    })
}

fn encode_envelope(origin: &str, event: &Event) -> Option<String> {
    let payload = serde_json::to_string(&Envelope {
        origin: origin.to_string(),
        event: event.clone(),
    })
    .ok()?;
    (payload.len() <= NOTIFY_PAYLOAD_LIMIT).then_some(payload)
}

fn decode_notification(payload: &str) -> Option<Envelope> {
    serde_json::from_str(payload).ok()
}

impl fmt::Debug for EventBus {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("EventBus")
            .field("subscribers", &self.sender.receiver_count())
            .field("origin", &self.origin)
            .field("cross_replica", &self.pool.is_some())
            .finish()
    }
}

#[cfg(test)]
mod tests;
