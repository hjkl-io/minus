use async_graphql::{Enum, ID, InputObject, SimpleObject};
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};

/// Durable outbound queue states.
///
/// The contractual happy path is `held -> queued -> scheduled -> sent` with
/// `cancelled` reachable before dispatch. `failed` is a needs-attention
/// terminal for dispatches whose retry budget is exhausted; it never silently
/// disappears.
#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum OutboundQueueState {
    Held,
    Queued,
    Scheduled,
    Sent,
    Cancelled,
    Failed,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct QueueAuditEntry {
    pub id: ID,
    pub queue_id: ID,
    pub from_state: Option<OutboundQueueState>,
    pub to_state: OutboundQueueState,
    pub actor: String,
    pub detail: Option<String>,
    pub idempotency_key: Option<String>,
    pub occurred_at: DateTime<Utc>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct OutboundQueueRow {
    pub id: ID,
    pub account_id: ID,
    pub state: OutboundQueueState,
    /// Stable dedupe key for the mutation that created this row.
    pub idempotency_key: String,
    /// Device-side key, kept so a retried client request cannot duplicate a send.
    pub client_idempotency_key: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    /// SHA-256 of the plaintext body, used for integrity and dedupe.
    pub body_sha256: Option<String>,
    pub in_reply_to_message_id: Option<ID>,
    pub send_and_archive: bool,
    pub scheduled_at: Option<DateTime<Utc>>,
    pub hold_until: Option<DateTime<Utc>>,
    pub retract_until: Option<DateTime<Utc>>,
    pub attempts: i32,
    pub lease_owner: Option<String>,
    pub lease_expires_at: Option<DateTime<Utc>>,
    pub provider_message_id: Option<String>,
    pub last_error: Option<String>,
    /// True when a failed dispatch needs a human or retry decision.
    pub needs_attention: bool,
    pub created_at: DateTime<Utc>,
    pub updated_at: DateTime<Utc>,
    pub audit: Vec<QueueAuditEntry>,
}

#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum LabelKind {
    System,
    User,
}

/// Client platform that registered an APNs device token.
#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub enum DevicePlatform {
    #[graphql(name = "MACOS")]
    Macos,
    #[graphql(name = "IOS")]
    Ios,
}

impl DevicePlatform {
    pub fn as_str(self) -> &'static str {
        match self {
            DevicePlatform::Macos => "macos",
            DevicePlatform::Ios => "ios",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value {
            "ios" => DevicePlatform::Ios,
            _ => DevicePlatform::Macos,
        }
    }
}

/// APNs environment a device token belongs to. Sandbox and production tokens
/// are not interchangeable.
#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum PushEnvironment {
    Sandbox,
    Production,
}

impl PushEnvironment {
    pub fn as_str(self) -> &'static str {
        match self {
            PushEnvironment::Sandbox => "sandbox",
            PushEnvironment::Production => "production",
        }
    }

    pub fn from_db(value: &str) -> Self {
        match value {
            "production" => PushEnvironment::Production,
            _ => PushEnvironment::Sandbox,
        }
    }
}

/// A message being written, kept as one of Gmail's drafts.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct MailDraft {
    /// Gmail's id for the draft. It stays the same as the draft is rewritten.
    pub id: ID,
    /// The id of the draft's message, which is a new one every time the
    /// draft is written: a different one means the draft changed.
    pub message_id: String,
    /// The thread the draft answers, when the app knows that thread.
    pub thread_id: Option<ID>,
    /// The message an answer is taken to answer: the thread's newest.
    pub in_reply_to_message_id: Option<ID>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    /// The address it is to be sent from.
    pub from: Option<String>,
    pub subject: String,
    /// The draft as plain text. One written elsewhere with formatting is
    /// given without it.
    pub body_text: String,
    /// The draft carries files. They are not given here.
    pub has_attachments: bool,
    pub updated_at: DateTime<Utc>,
}

/// A message being written, to keep as a Gmail draft. Text only: files are
/// not sent with it.
#[derive(InputObject, Clone, Debug)]
pub struct SaveDraftInput {
    /// The draft to write in place of, from an earlier `saveDraft` or from
    /// `drafts`. Without it a new draft is made.
    pub id: Option<ID>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    pub body_text: String,
    /// One of the account's own addresses. The default one when absent.
    pub from: Option<String>,
    /// The thread an answer or a forward belongs to.
    pub thread_id: Option<ID>,
    /// The message being answered.
    pub in_reply_to_message_id: Option<ID>,
}

/// The draft Gmail kept.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct SavedDraftRef {
    pub id: ID,
    pub message_id: String,
}

#[derive(InputObject, Clone, Debug)]
pub struct RegisterDeviceInput {
    /// Opaque APNs device token from the system push registration callback.
    pub token: String,
    pub platform: DevicePlatform,
    /// Defaults to `SANDBOX`; production builds must send `PRODUCTION`.
    pub environment: Option<PushEnvironment>,
    /// App bundle topic. Defaults to the server `APNS_TOPIC`.
    pub bundle_id: Option<String>,
    /// The key the device got from the relay, for a server that sends
    /// through it. A server with its own push key ignores it.
    pub relay_key: Option<String>,
    /// The public half of a key pair the device made, for alerts sent
    /// through the relay: 32 bytes of X25519, base64url. The server seals
    /// an alert's text with it so that only this device can read it.
    pub alert_key: Option<String>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct DeviceRegistration {
    pub id: ID,
    pub platform: DevicePlatform,
    pub environment: PushEnvironment,
    /// APNs topic the server will use for this device.
    pub topic: String,
    /// True when this server tells the device through the relay: a silent
    /// "there is news", after which the app says what is new itself.
    pub via_relay: bool,
    pub created_at: DateTime<Utc>,
    pub last_seen_at: DateTime<Utc>,
}

/// The server's part of the time an alert takes: from Gmail's webhook
/// arriving to Apple's push service accepting the alert. The client
/// measures its own part from `eventAt`.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct PushDeliveryStats {
    pub window_seconds: i32,
    pub total: i64,
    pub accepted: i64,
    pub failed: i64,
    pub unregistered: i64,
    pub p50_milliseconds: Option<f64>,
    pub p95_milliseconds: Option<f64>,
    pub last_sent_at: Option<DateTime<Utc>>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Label {
    pub id: ID,
    pub name: String,
    pub kind: LabelKind,
    pub color: Option<String>,
    pub unread_count: i32,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Participant {
    pub name: Option<String>,
    pub email: String,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Attachment {
    pub id: ID,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: i64,
    /// SHA-256 of the plaintext attachment.
    pub sha256: Option<String>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Message {
    pub id: ID,
    pub thread_id: ID,
    pub from: Participant,
    pub to: Vec<Participant>,
    pub cc: Vec<Participant>,
    pub subject: String,
    pub snippet: String,
    /// Plaintext body over TLS. The server decrypts it just-in-time from the
    /// encrypted cache; it is never stored plaintext.
    pub body_text: Option<String>,
    pub body_html: Option<String>,
    /// SHA-256 of the plaintext body.
    pub body_sha256: Option<String>,
    pub received_at: DateTime<Utc>,
    pub unread: bool,
    pub has_attachments: bool,
    pub attachments: Vec<Attachment>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct ThreadSummary {
    pub id: ID,
    pub subject: String,
    pub snippet: String,
    pub participants: Vec<Participant>,
    pub last_message_at: DateTime<Utc>,
    pub unread: bool,
    pub starred: bool,
    pub labels: Vec<Label>,
    pub message_count: i32,
    pub has_attachments: bool,
    /// Set while the thread is snoozed: when it returns to the inbox.
    #[serde(default)]
    pub snoozed_until: Option<DateTime<Utc>>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Thread {
    pub id: ID,
    pub subject: String,
    pub participants: Vec<Participant>,
    pub labels: Vec<Label>,
    pub last_message_at: DateTime<Utc>,
    pub unread: bool,
    pub starred: bool,
    pub messages: Vec<Message>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct MailboxDelta {
    /// Cursor to pass on the next `mailboxDelta` call.
    pub next_cursor: String,
    pub has_more: bool,
    /// True when the supplied cursor is too old and the client must resync.
    pub reset_required: bool,
    pub upserts: Vec<ThreadSummary>,
    pub labels: Vec<Label>,
    pub deleted_thread_ids: Vec<ID>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct ListPatch {
    pub account_id: ID,
    pub cursor: String,
    pub reset_required: bool,
    pub upserts: Vec<ThreadSummary>,
    pub deleted_thread_ids: Vec<ID>,
}

#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum ThreadUpdateKind {
    Upserted,
    Deleted,
    TriageChanged,
    LabelsChanged,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct ThreadUpdate {
    pub thread_id: ID,
    pub kind: ThreadUpdateKind,
    pub thread: Option<Thread>,
    pub occurred_at: DateTime<Utc>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct QueueStateEvent {
    pub queue_id: ID,
    pub account_id: ID,
    pub previous_state: Option<OutboundQueueState>,
    pub state: OutboundQueueState,
    pub row: OutboundQueueRow,
    pub occurred_at: DateTime<Utc>,
}

#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum SearchScope {
    All,
    Inbox,
    Sent,
    Drafts,
    Scheduled,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct SearchConnection {
    pub threads: Vec<ThreadSummary>,
    pub next_cursor: Option<String>,
    pub total_estimate: i32,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Viewer {
    pub account_id: ID,
    pub email: String,
    pub provider: String,
    pub sync_cursor: String,
    /// The addresses this account may send from. Empty until the first
    /// sign-in after the server learned to ask.
    pub send_as: Vec<SendAsAddress>,
    /// True when Google no longer accepts the account's sign-in. Mail does
    /// not arrive or send until the person signs in with Google again.
    pub needs_reconnect: bool,
    /// Where the account's own picture is at Google; null when the account
    /// has none, or signed in before the server asked for it.
    pub picture_url: Option<String>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SendAsAddress {
    pub email: String,
    pub name: Option<String>,
    pub is_default: bool,
    /// The address's Gmail signature as plain text; null when it has none.
    pub signature: Option<String>,
}

/// Someone the account has exchanged mail with, offered when a recipient
/// is typed.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct Contact {
    pub name: Option<String>,
    pub email: String,
}

#[derive(Enum, Copy, Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum TriageAction {
    Archive,
    MoveToInbox,
    MarkRead,
    MarkUnread,
    Star,
    Unstar,
    Trash,
    Untrash,
    Snooze,
    Unsnooze,
    ApplyLabel,
    RemoveLabel,
}

#[derive(InputObject)]
pub struct TriageInput {
    pub thread_ids: Vec<ID>,
    pub action: TriageAction,
    pub label_ids: Option<Vec<ID>>,
    pub snooze_until: Option<DateTime<Utc>>,
    /// Client-generated idempotency key so retries do not double-apply.
    pub idempotency_key: String,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct TriagePayload {
    pub thread_ids: Vec<ID>,
    pub action: TriageAction,
    pub applied_at: DateTime<Utc>,
    /// Opaque token the client can use for an optimistic undo.
    pub undo_token: String,
}

/// Composed body sent over TLS. The server encrypts it before persisting and
/// returns only encryption metadata, never key material.
#[derive(InputObject)]
pub struct MessageBodyInput {
    pub text: String,
    pub html: Option<String>,
}

#[derive(InputObject)]
pub struct SendMessageInput {
    pub account_id: ID,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    /// Plaintext body over TLS; the server envelope-encrypts it at rest.
    pub body: MessageBodyInput,
    pub in_reply_to_message_id: Option<ID>,
    pub send_and_archive: bool,
    pub idempotency_key: String,
    pub client_idempotency_key: Option<String>,
    /// One of the viewer's `sendAs` addresses; the default when absent.
    pub from: Option<String>,
    /// Files to attach, by the `id` the upload route (`POST
    /// /attachments/uploads`) answered with. Each can go out with one
    /// message.
    pub attachment_ids: Option<Vec<ID>>,
    /// Attachments of received messages to send again, by `Attachment.id`.
    /// The server reads them from the provider when it sends.
    pub forward_attachment_ids: Option<Vec<ID>>,
}

#[derive(InputObject)]
pub struct ScheduleSendInput {
    pub account_id: ID,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub bcc: Vec<String>,
    pub subject: String,
    /// Plaintext body over TLS; the server envelope-encrypts it at rest.
    pub body: MessageBodyInput,
    pub scheduled_at: DateTime<Utc>,
    pub in_reply_to_message_id: Option<ID>,
    pub send_and_archive: bool,
    pub idempotency_key: String,
    pub client_idempotency_key: Option<String>,
    /// One of the viewer's `sendAs` addresses; the default when absent.
    pub from: Option<String>,
    /// Files to attach, by the `id` the upload route (`POST
    /// /attachments/uploads`) answered with. Each can go out with one
    /// message.
    pub attachment_ids: Option<Vec<ID>>,
    /// Attachments of received messages to send again, by `Attachment.id`.
    /// The server reads them from the provider when it sends.
    pub forward_attachment_ids: Option<Vec<ID>>,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize)]
pub struct SendMessagePayload {
    pub row: OutboundQueueRow,
    /// True when an existing row matched the idempotency key.
    pub deduplicated: bool,
}

/// One of the account's Google calendars.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize, PartialEq)]
#[graphql(name = "Calendar")]
pub struct CalendarInfo {
    pub id: ID,
    pub name: String,
    /// The calendar's colour as `#rrggbb`, when Google gives one.
    pub color: Option<String>,
    /// The account's own calendar, as opposed to one it subscribes to.
    pub primary: bool,
    /// The account may add events to this calendar.
    pub can_edit: bool,
    /// How long before an event the account is told of it on this calendar,
    /// in minutes, unless the event says otherwise. Not part of the
    /// contract: each event carries its own.
    #[graphql(skip)]
    #[serde(default)]
    pub default_reminders: Vec<i32>,
}

#[derive(Enum, Copy, Clone, Eq, PartialEq, Debug, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum CalendarResponse {
    Accepted,
    Declined,
    Tentative,
    NeedsAction,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct CalendarAttendee {
    pub name: Option<String>,
    pub email: String,
    pub response: CalendarResponse,
    /// This attendee is the signed-in account.
    pub is_self: bool,
    pub organizer: bool,
}

#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct CalendarEvent {
    pub id: ID,
    pub calendar_id: ID,
    /// For one occurrence of a repeating event, the id of the whole series.
    /// Answering, changing or deleting by this id acts on every occurrence.
    pub recurring_event_id: Option<ID>,
    pub title: String,
    /// When the event starts. For an all-day event this is midnight UTC of
    /// its first day: read the date, not the instant, so the day is the same
    /// in every time zone.
    pub start: DateTime<Utc>,
    /// When the event ends. For an all-day event this is midnight UTC of the
    /// day after its last day.
    pub end: DateTime<Utc>,
    pub all_day: bool,
    /// The time zone a timed event was made in, as an IANA name. Its times
    /// keep to that zone's clock when the clocks change.
    pub time_zone: Option<String>,
    /// The signed-in account organises this event.
    pub is_organizer: bool,
    /// The signed-in account may change or delete this event.
    pub can_edit: bool,
    pub location: Option<String>,
    pub notes: Option<String>,
    pub attendees: Vec<CalendarAttendee>,
    /// How the signed-in account answered, when it is a guest.
    pub my_response: Option<CalendarResponse>,
    /// The event's page in Google Calendar.
    pub web_url: Option<String>,
    /// The link to join the call, when the event has one.
    pub meeting_url: Option<String>,
    /// How long before the event starts the account asked to be told of
    /// it, in minutes, soonest first: the event's own reminders, or its
    /// calendar's. Empty when it asked for none.
    pub reminder_minutes: Option<Vec<i32>>,
}

/// The events that touch a range of time, on the calendars the account
/// shows in Google Calendar.
#[derive(SimpleObject, Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct CalendarEvents {
    /// False when the account has not granted calendar access. The lists are
    /// then empty, and signing in again is what grants it.
    pub has_access: bool,
    /// False when the account has let Minus read its calendar but not
    /// change it. Signing in again is what allows changes.
    pub can_write: bool,
    pub calendars: Vec<CalendarInfo>,
    pub events: Vec<CalendarEvent>,
}

#[derive(Enum, Copy, Clone, Eq, PartialEq, Debug, Serialize, Deserialize)]
#[graphql(rename_items = "SCREAMING_SNAKE_CASE")]
pub enum CalendarFrequency {
    Daily,
    Weekly,
    Monthly,
    Yearly,
}

/// How a new event repeats: every `interval` days, weeks, months or years,
/// for ever or until a last day.
#[derive(InputObject, Clone, Debug)]
pub struct CalendarRepeatInput {
    pub frequency: CalendarFrequency,
    /// Every how many; 1 when left out.
    pub interval: Option<i32>,
    /// For a timed event, the last moment an occurrence may start.
    pub until: Option<DateTime<Utc>>,
    /// For an all-day event, the last day, as `YYYY-MM-DD`.
    pub until_date: Option<String>,
}

/// An event to create, or what an existing one should become.
///
/// A timed event gives `start`, `end` and the IANA `timeZone` its clock
/// times are meant in; guests see it in their own. An all-day event gives
/// `startDate` and `endDate` (its last day) as `YYYY-MM-DD` and no zone, so
/// it is the same days everywhere.
#[derive(InputObject, Clone, Debug)]
pub struct CalendarEventInput {
    pub calendar_id: ID,
    pub title: String,
    pub all_day: bool,
    pub start: Option<DateTime<Utc>>,
    pub end: Option<DateTime<Utc>>,
    pub start_date: Option<String>,
    pub end_date: Option<String>,
    pub time_zone: Option<String>,
    pub location: Option<String>,
    pub notes: Option<String>,
    /// Email addresses. Google sends each an invitation, and tells them of
    /// later changes.
    pub guests: Vec<String>,
    /// Adds a Google Meet link when the event has no call yet.
    pub add_meet: bool,
    /// Only when creating. A repeating event's pattern is not changed here.
    pub repeat: Option<CalendarRepeatInput>,
}
