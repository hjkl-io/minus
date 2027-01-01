//! Postgres persistence, one module per subject. Every SQL statement of the
//! server is under this folder; resolvers, sync, the queue worker and the HTTP
//! handlers call the methods here and hold no SQL of their own.
//!
//! All runtime queries are untyped (`sqlx::query`) so CI does not need a live
//! database at compile time. Integration tests opt in with `TEST_DATABASE_URL`.

use sqlx::PgPool;

use crate::crypto::EnvelopeCrypto;

mod accounts;
mod contacts;
mod credentials;
mod cursors;
mod devices;
mod labels;
mod mailbox;
mod messages;
mod queue;
mod sealing;
mod search;
mod sessions;
mod threads;
mod uploads;

pub use accounts::{Account, SendAs};
pub use credentials::OAuthRecord;
pub use cursors::SyncCursor;
pub use devices::{DeviceKeys, NewPushDelivery, PushDeliveryKind, PushDevice};
pub use labels::StoredLabel;
pub use messages::{AttachmentSource, NewAttachment, NewMessage, ParticipantData, StoredMessage};
pub use queue::{
    AttachmentRefusal, MAX_ATTACHMENT_BYTES, NewQueueRow, QueueAuditRecord, QueueRecord,
    backoff_for_attempt,
};
pub use sessions::sha256_hex;
pub use uploads::{Upload, UploadContent};

pub struct Store {
    pool: PgPool,
    crypto: EnvelopeCrypto,
}

impl Store {
    pub fn new(pool: PgPool, crypto: EnvelopeCrypto) -> Self {
        Self { pool, crypto }
    }

    pub fn pool(&self) -> &PgPool {
        &self.pool
    }

    pub fn crypto(&self) -> &EnvelopeCrypto {
        &self.crypto
    }
}
