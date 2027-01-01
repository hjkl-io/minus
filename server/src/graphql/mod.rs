pub mod mutation;
pub mod query;
pub mod subscription;
pub mod types;

use std::sync::Arc;

use async_graphql::Schema;

use crate::app::limits::{MAX_QUERY_COMPLEXITY, MAX_QUERY_DEPTH};
use crate::backend::Backend;
use crate::events::EventBus;

/// Deployment-level queue timing. The default is no server hold; a
/// deployment can set `grace_hold_seconds` without a schema migration.
#[derive(Clone, Copy, Debug, Default)]
pub struct QueueConfig {
    pub grace_hold_seconds: u32,
}

pub type MinusEmailSchema =
    Schema<query::QueryRoot, mutation::MutationRoot, subscription::SubscriptionRoot>;

/// Marker data for the backend-less stub schema (schema tests and local boots
/// without Postgres). Subscriptions may use client-supplied account ids only in
/// this mode; with a real backend they are always scoped to the session.
#[derive(Clone, Copy, Debug)]
pub struct StubMode;

pub fn build_schema(bus: EventBus) -> MinusEmailSchema {
    build_schema_with_backend(bus, 0, None)
}

pub fn build_schema_with_grace(bus: EventBus, grace_hold_seconds: u32) -> MinusEmailSchema {
    build_schema_with_backend(bus, grace_hold_seconds, None)
}

pub fn build_schema_with_backend(
    bus: EventBus,
    grace_hold_seconds: u32,
    backend: Option<Arc<Backend>>,
) -> MinusEmailSchema {
    let mut builder = Schema::build(
        query::QueryRoot,
        mutation::MutationRoot,
        subscription::SubscriptionRoot,
    )
    .data(bus)
    .data(QueueConfig {
        grace_hold_seconds: grace_hold_seconds.min(30),
    });
    if let Some(backend) = backend {
        builder = builder.data(backend);
    } else {
        builder = builder.data(StubMode);
    }
    builder
        .limit_depth(MAX_QUERY_DEPTH)
        .limit_complexity(MAX_QUERY_COMPLEXITY)
        .finish()
}
