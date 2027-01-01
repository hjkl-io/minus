# Minus v1 GraphQL contract

Source of truth: [`schema/schema.graphql`](../schema/schema.graphql), generated from
the Rust server with `cargo run --bin export-schema` and enforced in CI.

The schema is the shared contract between `minus-sync` and the apps. It is
frozen: every released app speaks it, so a change is decided first and then
made on purpose. A server started without a database still serves the
schema, answering with empty or placeholder data and never calling Gmail.

## Transport

- Queries and mutations: `POST /graphql` (JSON), Playground at `GET /graphql`.
- Subscriptions: GraphQL over WebSocket at `/graphql/ws`
  (`graphql-transport-ws`), on the same Axum server and port.
- Health: `GET /health`.
- Authentication: `Authorization: Bearer <token>` on HTTP and the
  `connection_init` payload for WebSockets. Account identity is derived from the
  token, not supplied by the client for ordinary queries.

## Queries

| Field | Purpose |
|---|---|
| `mailboxDelta(cursor)` | Incremental sync. No cursor = snapshot; too-old cursor sets `resetRequired`. |
| `thread(id)` | Full thread with messages and attachments. |
| `search(query, limit, cursor, scope)` | Search over the cached mailbox. |
| `outboundQueue(states, limit)` | Scheduled view and needs-attention surface. |
| `pushDeliveryStats(windowSeconds)` | The server's share of the time an alert takes: alerts the relay accepted in the window, with p50/p95 milliseconds from Gmail's announcement. |
| `viewer` | The signed-in account. A server without a database answers with a placeholder account, `stub-account`, which the apps treat as not signed in. |
| `calendarEvents(from, to)` | The events that touch a range on the calendars the account shows in Google Calendar, read from Google on request and not stored. `hasAccess` is false when the account has not granted calendar access. An all-day event's `start` and `end` are midnight UTC of its first day and of the day after its last; read them as dates. |

## Mutations

| Field | Purpose |
|---|---|
| `triage(input)` | One of archive/inbox/read/unread/star/trash/snooze/label actions over thread ids. |
| `sendMessage(input)` | Release a composed message; the server dispatches on release (no client-supplied hold). |
| `scheduleSend(input)` | Store a message for dispatch at `scheduledAt`. |
| `cancelScheduledSend(id, idempotencyKey)` | Cancel before dispatch. |
| `createCalendarEvent(input)` | Adds an event to a calendar the account may write to. A timed event carries its instants and the IANA `timeZone` its clock times are meant in; an all-day event carries `startDate`/`endDate` (last day) and no zone. Guests are invited by Google. Needs `CalendarEvents.canWrite`. |
| `updateCalendarEvent(id, input)` | Changes an event in place. Existing guests keep their answers; a repeating event keeps its pattern. |
| `deleteCalendarEvent(id)` | Deletes an event; with a `recurringEventId`, every occurrence. |
| `respondToCalendarEvent(id, response)` | Answers an invitation; with a `recurringEventId`, for every occurrence. |
| `retractSend(id, idempotencyKey)` | Cancel during an enabled server grace hold; with the default no-hold config the client retracts locally before releasing. |
| `registerDevice(input)` | Register an APNs token (`MACOS` or `IOS`, `SANDBOX` or `PRODUCTION`). Re-registering the same token refreshes it. |
| `unregisterDevice(token)` | Stop pushes to a token for the authenticated account (for example on sign out). |

Every mutating input carries a client-generated `idempotencyKey`. Retrying the
same key returns the original row (`deduplicated: true`) instead of
creating a second send.

Composed bodies use `MessageBodyInput { text, html }` over TLS. The server
envelope-encrypts the body before persisting it; clients never hold a data key
or a master key. Responses expose `bodySha256` but never key material.

## Subscriptions

| Field | Purpose |
|---|---|
| `listPatches(accountId)` | Mailbox list upserts/deletes while the app is open. |
| `threadUpdates(threadId)` | Changes to an open conversation. |
| `queueState(accountId)` | Outbound queue transitions for scheduled send/retract/sent/needs-attention. |

`accountId` is optional; when omitted the server uses the authenticated account.
Clients must tolerate reconnects to any replica: subscription fan-out is not
pinned to a machine. Replicas relay events through Postgres `LISTEN/NOTIFY`
(channel `minus_events`) and keep the in-process bus only as a local latency
shortcut. Notifications larger than the Postgres payload limit are downgraded to
a `resetRequired` patch; clients then reconcile from `mailboxDelta` and
`outboundQueue`.

## Durable outbound queue

The queue lives in Postgres (`outbound_queue`) and is the source of truth for
send, send-later, and retract.

```
held ──► queued ──► scheduled ──► sent
  │         │            │
  └─────────┴────────────┴──► cancelled
                             failed (needs attention, retry budget exhausted)
```

- **held** — reserved for an optional deployment-level grace hold. The default
  is **no server hold** (`graceHoldSeconds = 0`): `sendMessage` starts
  `queued` and the 5s retract window is entirely client-side. When the
  deployment config enables a non-zero grace hold, the row starts `held` with
  `holdUntil`/`retractUntil` set and moves to `queued` at the deadline (or
  earlier via `retractSend`). Clients never request a server hold.
- **queued** — due for dispatch now.
- **scheduled** — dispatch at `scheduledAt`. Timers are derived from rows; a
  startup sweep re-arms anything a restart missed.
- **sent** — provider accepted the message; `providerMessageId` is recorded.
- **cancelled** — cancelled by the user before dispatch (schedule cancel or
  retract).
- **failed** — visible needs-attention state; the row is never silently dropped.

Reliability rules encoded in the schema and migration:

- `idempotencyKey` is unique per account; `outbound_dispatch_attempts` records
  one provider request id per attempt with a unique constraint.
- Due-row leasing (`leaseOwner`, `leaseExpiresAt`) makes sweeps safe across
  replicas.
- `audit` is an append-only trail of state transitions (actor, from/to state,
  detail, idempotency key, timestamp).
- Bodies are **envelope-encrypted at rest** (see
  [`at-rest-encryption.md`](./at-rest-encryption.md)). A body is ciphertext
  in Postgres. Postgres stores `bodySha256` (a hash of the plaintext keyed with the
  account's key) and encryption metadata, never plaintext. Subjects, preview
  lines, people, label names and file names are sealed the same way. `bodyObjectKey` is internal and
  is not part of the client-facing contract. Ciphertext blobs carry the
  envelope version, so rotation does not require a schema migration.
- Once Gmail accepts a message it cannot be recalled. The UI must never imply
  otherwise beyond the retract window.

## Changing the contract

1. `cargo run --bin export-schema -- --check ../schema/schema.graphql` runs
   in CI and fails when the server and the checked-in schema disagree.
2. A schema change is a reviewed contract change, never an incidental edit:
   apps already installed keep speaking the old one.
