//! Process-kill acceptance harness for the durable outbound queue.
//!
//! This is intentionally a real process: the integration test in
//! `tests/kill9_harness.rs` starts it, sends `SIGKILL`, and starts it again to
//! prove scheduled sends and leased rows survive an OS-level kill.
//!
//! Usage:
//!
//! ```sh
//! TEST_KILL9_DATABASE_URL=postgres:///minus_kill9 \
//! PROBE_MASTER_KEY=$(openssl rand -base64 32) \
//!   cargo run --bin queue-kill9-harness -- worker 0
//! ```
//!
//! The process runs the real `QueueWorker` against a fake provider. `block_ms`
//! makes `send_raw` sleep after printing `DISPATCH_STARTED`, so the test can
//! kill the process mid-dispatch.

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use minus_sync::backend::Backend;
use minus_sync::config::Config;
use minus_sync::crypto::EnvelopeCrypto;
use minus_sync::events::EventBus;
use minus_sync::provider::{DispatchError, MailProvider};
use minus_sync::queue::QueueWorker;
use minus_sync::services::{Account, Store};
use sqlx::postgres::PgPoolOptions;
use std::env;
use tokio::sync::Notify;
use tokio::time;
use uuid::Uuid;

struct ProbeProvider {
    block: Duration,
}

#[async_trait]
impl MailProvider for ProbeProvider {
    async fn access_token(
        &self,
        _store: &Store,
        _account: &Account,
    ) -> Result<String, DispatchError> {
        Ok("kill9-probe-token".to_string())
    }

    async fn find_sent(
        &self,
        _access_token: &str,
        _rfc822_message_id: &str,
    ) -> Result<Option<String>, DispatchError> {
        Ok(None)
    }

    async fn send_raw(&self, _access_token: &str, _raw: &str) -> Result<String, DispatchError> {
        println!("DISPATCH_STARTED");
        if !self.block.is_zero() {
            time::sleep(self.block).await;
        }
        let provider_id = format!("kill9-{}", Uuid::new_v4());
        println!("DISPATCH_SENT {provider_id}");
        Ok(provider_id)
    }

    async fn send_mime(&self, access_token: &str, _mime: Vec<u8>) -> Result<String, DispatchError> {
        self.send_raw(access_token, "").await
    }

    async fn archive(
        &self,
        _access_token: &str,
        _provider_message_id: &str,
    ) -> Result<(), DispatchError> {
        Ok(())
    }
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let mut args = env::args().skip(1);
    let mode = args.next().unwrap_or_else(|| "worker".to_string());
    if mode != "worker" {
        anyhow::bail!("unknown mode {mode:?}; only `worker [block_ms]` is supported");
    }
    let block_ms = args
        .next()
        .map(|value| value.parse::<u64>())
        .transpose()?
        .unwrap_or(0);

    let database_url = env::var("TEST_KILL9_DATABASE_URL")
        .or_else(|_| env::var("TEST_DATABASE_URL"))
        .map_err(|_| anyhow::anyhow!("TEST_KILL9_DATABASE_URL or TEST_DATABASE_URL is required"))?;
    let master_key = env::var("PROBE_MASTER_KEY")
        .map_err(|_| anyhow::anyhow!("PROBE_MASTER_KEY (base64, 32 bytes) is required"))?;
    let master_key_id = env::var("PROBE_MASTER_KEY_ID").unwrap_or_else(|_| "kek-kill9".to_string());

    let pool = PgPoolOptions::new()
        .max_connections(4)
        .connect(&database_url)
        .await?;
    let store = Store::new(
        pool,
        EnvelopeCrypto::from_base64(&master_key, master_key_id.clone())?,
    );
    let config = Config {
        port: 0,
        database_url: Some(database_url),
        json_logs: false,
        run_migrations: false,
        grace_hold_seconds: 0,
        master_key: Some(master_key),
        master_key_id,
        gmail: None,
        push_relay_url: None,
        gmail_poll_seconds: 60,
        app_redirect_uri: None,
        client_address_header: None,
        public_base_url: None,
        run_workers: false,
        sync_initial_message_limit: 10,
    };
    let backend = Arc::new(Backend {
        store: Arc::new(store),
        gmail: None,
        provider: Some(Arc::new(ProbeProvider {
            block: Duration::from_millis(block_ms),
        })),
        bus: EventBus::new(16),
        config: Arc::new(config),
        notifier: None,
        queue_notify: Arc::new(Notify::new()),
    });

    println!("HARNESS_READY");
    QueueWorker::new(backend, "kill9-probe").run().await;
    Ok(())
}
