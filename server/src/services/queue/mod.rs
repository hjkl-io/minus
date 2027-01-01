//! The durable outbound queue.

pub(super) mod dispatch;
pub(super) mod enqueue;
pub(super) mod read;

pub use dispatch::backoff_for_attempt;
pub use enqueue::{AttachmentRefusal, MAX_ATTACHMENT_BYTES, NewQueueRow};
pub use read::{QueueAuditRecord, QueueRecord};
