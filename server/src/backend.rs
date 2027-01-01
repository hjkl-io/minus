use std::sync::Arc;

use anyhow::{Context, Result};
use sqlx::PgPool;
use tokio::sync::Notify;
use uuid::Uuid;

use crate::config::Config;
use crate::config::GmailConfig;
use crate::crypto::EnvelopeCrypto;
use crate::events::EventBus;
use crate::gmail::GmailClient;
use crate::provider::MailProvider;
use crate::push::{NotificationService, RelayPusher};
use crate::services::Store;

/// Authenticated account attached to a GraphQL request by the HTTP layer.
#[derive(Clone, Copy, Debug)]
pub struct AuthAccount(pub Uuid);

/// Shared runtime dependencies. Present only when Postgres is configured; the
/// schema is still served without it.
pub struct Backend {
    pub store: Arc<Store>,
    pub gmail: Option<Arc<GmailClient>>,
    pub provider: Option<Arc<dyn MailProvider>>,
    pub bus: EventBus,
    pub config: Arc<Config>,
    /// New-mail fan-out. `None` when APNs is not configured; tests inject a
    /// fake `PushSending` through `NotificationService`.
    pub notifier: Option<NotificationService>,
    pub queue_notify: Arc<Notify>,
}

impl Backend {
    pub fn new(pool: PgPool, config: Arc<Config>) -> Result<Arc<Self>> {
        let master_key = config.require_master_key()?;
        let crypto = EnvelopeCrypto::from_base64(master_key, config.master_key_id.clone())
            .context("parse MASTER_ENCRYPTION_KEY")?;
        let bus = EventBus::with_pool(2048, pool.clone());
        let store = Arc::new(Store::new(pool, crypto));
        let gmail: Option<Arc<GmailClient>> = config
            .gmail
            .as_ref()
            .map(|gmail| Arc::new(GmailClient::new(gmail)));
        let provider = gmail
            .as_ref()
            .map(|gmail| gmail.clone() as Arc<dyn MailProvider>);
        let notifier = config.push_relay_url.as_deref().map(|relay| {
            NotificationService::new(store.clone(), Arc::new(RelayPusher::new(relay)))
        });
        Ok(Arc::new(Self {
            store,
            gmail,
            provider,
            bus,
            config,
            notifier,
            queue_notify: Arc::new(Notify::new()),
        }))
    }

    pub fn provider(&self) -> Result<&Arc<dyn MailProvider>> {
        self.provider
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("no mail provider is configured"))
    }

    pub fn gmail(&self) -> Result<&GmailClient> {
        self.gmail
            .as_deref()
            .ok_or_else(|| anyhow::anyhow!("Gmail OAuth is not configured"))
    }

    pub fn gmail_config(&self) -> Result<&GmailConfig> {
        self.config
            .gmail
            .as_ref()
            .ok_or_else(|| anyhow::anyhow!("Gmail OAuth is not configured"))
    }

    /// New-mail fan-out is available only when APNs is configured; callers
    /// skip push and keep the mailbox pipeline running without it.
    pub fn notifications(&self) -> Option<NotificationService> {
        self.notifier.clone()
    }

    pub fn wake_queue(&self) {
        self.queue_notify.notify_one();
    }
}
