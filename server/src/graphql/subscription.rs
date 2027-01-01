use async_graphql::{Context, ID, Subscription};
use futures::Stream;
use tokio::sync::broadcast::error::RecvError;

use super::types::{ListPatch, QueueStateEvent, ThreadUpdate};
use crate::backend::AuthAccount;
use crate::events::{Event, EventBus};
use crate::graphql::StubMode;

pub struct SubscriptionRoot;

#[Subscription(name = "Subscription")]
impl SubscriptionRoot {
    /// Mailbox list patches for the signed-in account.
    async fn list_patches(
        &self,
        ctx: &Context<'_>,
        account_id: Option<ID>,
    ) -> impl Stream<Item = ListPatch> {
        let (scope, denied) = subscription_scope(ctx, account_id);
        let mut receiver = ctx.data_unchecked::<EventBus>().subscribe();
        async_stream::stream! {
            if denied {
                return;
            }
            loop {
                match receiver.recv().await {
                    Ok(Event::ListPatch(patch)) => {
                        if scope.as_ref().is_none_or(|id| *id == patch.account_id) {
                            yield patch;
                        }
                    }
                    Ok(_) => {}
                    Err(RecvError::Lagged(_)) => continue,
                    Err(RecvError::Closed) => break,
                }
            }
        }
    }

    /// Per-thread updates for an open conversation.
    async fn thread_updates(
        &self,
        ctx: &Context<'_>,
        thread_id: ID,
    ) -> impl Stream<Item = ThreadUpdate> {
        let denied =
            ctx.data_opt::<AuthAccount>().is_none() && ctx.data_opt::<StubMode>().is_none();
        let mut receiver = ctx.data_unchecked::<EventBus>().subscribe();
        async_stream::stream! {
            if denied {
                return;
            }
            loop {
                match receiver.recv().await {
                    Ok(Event::ThreadUpdate(update)) => {
                        if update.thread_id == thread_id {
                            yield update;
                        }
                    }
                    Ok(_) => {}
                    Err(RecvError::Lagged(_)) => continue,
                    Err(RecvError::Closed) => break,
                }
            }
        }
    }

    /// Outbound queue transitions: scheduled send, cancel, retract, sent,
    /// needs-attention.
    async fn queue_state(
        &self,
        ctx: &Context<'_>,
        account_id: Option<ID>,
    ) -> impl Stream<Item = QueueStateEvent> {
        let (scope, denied) = subscription_scope(ctx, account_id);
        let mut receiver = ctx.data_unchecked::<EventBus>().subscribe();
        async_stream::stream! {
            if denied {
                return;
            }
            loop {
                match receiver.recv().await {
                    Ok(Event::QueueState(event)) => {
                        if scope.as_ref().is_none_or(|id| *id == event.account_id) {
                            yield *event;
                        }
                    }
                    Ok(_) => {}
                    Err(RecvError::Lagged(_)) => continue,
                    Err(RecvError::Closed) => break,
                }
            }
        }
    }
}

/// With a backend configured, subscriptions are always scoped to the account
/// authenticated on `connection_init`; a requested `accountId` cannot widen
/// that scope. Stub mode (no backend) keeps the schema testable without auth.
fn subscription_scope(ctx: &Context<'_>, requested: Option<ID>) -> (Option<ID>, bool) {
    if let Some(account) = ctx.data_opt::<AuthAccount>() {
        return (Some(ID::from(account.0.to_string())), false);
    }
    if ctx.data_opt::<StubMode>().is_some() {
        return (requested, false);
    }
    (None, true)
}
