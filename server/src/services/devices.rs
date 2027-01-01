//! The devices that asked for alerts, and what was sent to them.

use anyhow::Result;
use chrono::{DateTime, Utc};
use sqlx::Row;
use uuid::Uuid;

use crate::graphql::types::{DevicePlatform, PushDeliveryStats, PushEnvironment};
use sqlx::postgres::PgRow;

use super::Store;

/// APNs device registration. The token is opaque and never a provider
/// credential.
#[derive(Debug, Clone)]
pub struct PushDevice {
    pub id: Uuid,
    pub account_id: Uuid,
    pub token: String,
    pub platform: DevicePlatform,
    pub environment: PushEnvironment,
    pub bundle_id: String,
    /// The relay's key for this device, when the device handed one over.
    pub relay_key: Option<String>,
    /// The device's public key for sealed alerts, when it gave one.
    pub alert_key: Option<String>,
    pub created_at: DateTime<Utc>,
    pub last_seen_at: DateTime<Utc>,
}

/// The keys a device hands over when it registers.
#[derive(Debug, Clone, Copy, Default)]
pub struct DeviceKeys<'a> {
    /// The relay's key for the device.
    pub relay: Option<&'a str>,
    /// The device's public key for sealed alerts.
    pub alert: Option<&'a str>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PushDeliveryKind {
    Alert,
    Silent,
}

impl PushDeliveryKind {
    pub fn as_str(self) -> &'static str {
        match self {
            PushDeliveryKind::Alert => "alert",
            PushDeliveryKind::Silent => "silent",
        }
    }
}

/// One send attempt with the timestamps that make latency auditable.
#[derive(Debug, Clone)]
pub struct NewPushDelivery {
    pub account_id: Uuid,
    pub device_id: Option<Uuid>,
    pub kind: PushDeliveryKind,
    pub status: String,
    pub event_at: DateTime<Utc>,
    pub delta_completed_at: DateTime<Utc>,
    pub sent_at: DateTime<Utc>,
    pub error: Option<String>,
}

pub(super) fn push_device_from_row(row: &PgRow) -> PushDevice {
    PushDevice {
        id: row.get("id"),
        account_id: row.get("account_id"),
        token: row.get("token"),
        platform: DevicePlatform::from_db(row.get::<String, _>("platform").as_str()),
        environment: PushEnvironment::from_db(row.get::<String, _>("environment").as_str()),
        bundle_id: row.get("bundle_id"),
        relay_key: row.get("relay_key"),
        alert_key: row.get("alert_key"),
        created_at: row.get("created_at"),
        last_seen_at: row.get("last_seen_at"),
    }
}

impl Store {
    pub async fn upsert_push_device(
        &self,
        account_id: Uuid,
        token: &str,
        platform: DevicePlatform,
        environment: PushEnvironment,
        bundle_id: &str,
    ) -> Result<PushDevice> {
        self.upsert_push_device_with_relay(
            account_id,
            token,
            platform,
            environment,
            bundle_id,
            DeviceKeys::default(),
        )
        .await
    }

    /// The same, with the relay's key for the device when it handed one
    /// over. A registration without a relay key keeps the key it had. The
    /// key for sealed alerts is always what the device says now: one it no
    /// longer holds would seal alerts it cannot read.
    pub async fn upsert_push_device_with_relay(
        &self,
        account_id: Uuid,
        token: &str,
        platform: DevicePlatform,
        environment: PushEnvironment,
        bundle_id: &str,
        keys: DeviceKeys<'_>,
    ) -> Result<PushDevice> {
        let row = sqlx::query(
            r#"
            INSERT INTO push_devices
                (account_id, token, platform, environment, bundle_id, relay_key, alert_key)
            VALUES ($1, $2, $3::push_platform, $4::push_environment, $5, $6, $7)
            ON CONFLICT (account_id, token) DO UPDATE SET
                platform = EXCLUDED.platform,
                environment = EXCLUDED.environment,
                bundle_id = EXCLUDED.bundle_id,
                relay_key = COALESCE(EXCLUDED.relay_key, push_devices.relay_key),
                alert_key = EXCLUDED.alert_key,
                last_seen_at = now()
            RETURNING id, account_id, token, platform::text AS platform,
                      environment::text AS environment, bundle_id, relay_key, alert_key,
                      created_at, last_seen_at
            "#,
        )
        .bind(account_id)
        .bind(token)
        .bind(platform.as_str())
        .bind(environment.as_str())
        .bind(bundle_id)
        .bind(keys.relay)
        .bind(keys.alert)
        .fetch_one(&self.pool)
        .await?;
        Ok(push_device_from_row(&row))
    }

    /// Scoped to the account so one account cannot unregister another's device.
    pub async fn delete_push_device(&self, account_id: Uuid, token: &str) -> Result<bool> {
        let result = sqlx::query("DELETE FROM push_devices WHERE account_id = $1 AND token = $2")
            .bind(account_id)
            .bind(token)
            .execute(&self.pool)
            .await?;
        Ok(result.rows_affected() > 0)
    }

    pub async fn push_devices(&self, account_id: Uuid) -> Result<Vec<PushDevice>> {
        let rows = sqlx::query(
            r#"
            SELECT id, account_id, token, platform::text AS platform,
                   environment::text AS environment, bundle_id, relay_key, alert_key,
                   created_at, last_seen_at
            FROM push_devices
            WHERE account_id = $1
            ORDER BY created_at
            "#,
        )
        .bind(account_id)
        .fetch_all(&self.pool)
        .await?;
        Ok(rows.iter().map(push_device_from_row).collect())
    }

    pub async fn record_push_delivery(&self, delivery: NewPushDelivery) -> Result<()> {
        let latency_ms = (delivery.sent_at - delivery.event_at).num_milliseconds() as f64;
        sqlx::query(
            r#"
            INSERT INTO push_deliveries (
                account_id, device_id, kind, status, event_at,
                delta_completed_at, sent_at, latency_ms, error
            )
            VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
            "#,
        )
        .bind(delivery.account_id)
        .bind(delivery.device_id)
        .bind(delivery.kind.as_str())
        .bind(&delivery.status)
        .bind(delivery.event_at)
        .bind(delivery.delta_completed_at)
        .bind(delivery.sent_at)
        .bind(latency_ms)
        .bind(&delivery.error)
        .execute(&self.pool)
        .await?;
        Ok(())
    }

    /// Visible alert deliveries only: those are what the notification budget counts.
    pub async fn push_delivery_stats(
        &self,
        account_id: Uuid,
        window_seconds: i64,
    ) -> Result<PushDeliveryStats> {
        let window_seconds = window_seconds.clamp(60, 30 * 24 * 60 * 60);
        let row = sqlx::query(
            r#"
            SELECT COUNT(*)::bigint AS total,
                   COUNT(*) FILTER (WHERE status = 'accepted')::bigint AS accepted,
                   COUNT(*) FILTER (WHERE status = 'failed')::bigint AS failed,
                   COUNT(*) FILTER (WHERE status = 'unregistered')::bigint AS unregistered,
                   percentile_cont(0.5) WITHIN GROUP (ORDER BY latency_ms) AS p50,
                   percentile_cont(0.95) WITHIN GROUP (ORDER BY latency_ms) AS p95,
                   MAX(sent_at) AS last_sent_at
            FROM push_deliveries
            WHERE account_id = $1
              AND kind = 'alert'
              AND created_at >= now() - make_interval(secs => $2::double precision)
            "#,
        )
        .bind(account_id)
        .bind(window_seconds as f64)
        .fetch_one(&self.pool)
        .await?;
        Ok(PushDeliveryStats {
            window_seconds: window_seconds as i32,
            total: row.get("total"),
            accepted: row.get("accepted"),
            failed: row.get("failed"),
            unregistered: row.get("unregistered"),
            p50_milliseconds: row.get("p50"),
            p95_milliseconds: row.get("p95"),
            last_sent_at: row.get("last_sent_at"),
        })
    }
}
