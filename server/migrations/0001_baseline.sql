-- The schema of minus-sync.
--
-- Nothing a person wrote is stored readable. A column named `sealed` or
-- ending in `_sealed` holds text sealed with the account's key; a column
-- ending in `_ciphertext` holds an encrypted body, file or token. What stays
-- readable is what the queries sort, filter and join by: ids, dates, counts
-- and flags. docs/at-rest-encryption.md has the list and the reasons.
--
-- This file is never edited once it has been applied anywhere: the server
-- refuses to start when an applied migration's text has changed. A change
-- to the schema is a new file beside it.

CREATE TYPE outbound_queue_state AS ENUM (
    'held',
    'queued',
    'scheduled',
    'sent',
    'cancelled',
    'failed'
);

CREATE TYPE push_environment AS ENUM (
    'sandbox',
    'production'
);

CREATE TYPE push_platform AS ENUM (
    'macos',
    'ios'
);

-- One row per mail account. An account is found by a keyed hash of its
-- address (`provider_account_id`); the address itself is sealed. `dek_wrapped`
-- is the account's own key, wrapped by the master key: every sealed column
-- of every table below is sealed with it.
CREATE TABLE accounts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    provider text DEFAULT 'gmail'::text NOT NULL,
    provider_account_id text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    dek_wrapped bytea,
    dek_key_id text,
    dek_version integer DEFAULT 1 NOT NULL,
    dek_rotated_at timestamp with time zone,
    email_sealed bytea,
    send_as_sealed bytea,
    picture_sealed bytea
);

-- The files of a received message: sealed names, readable sizes. The
-- content stays in Gmail and is fetched when someone opens it.
CREATE TABLE attachments (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    message_id uuid NOT NULL,
    size_bytes bigint NOT NULL,
    sha256 text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    alg text DEFAULT 'AES-256-GCM'::text NOT NULL,
    envelope_version integer DEFAULT 1 NOT NULL,
    ciphertext_sha256 text,
    sealed bytea
);

-- A one-time code handed to the app when a sign-in ends, exchanged at once
-- for a session. Only its hash is kept.
CREATE TABLE auth_codes (
    code_sha256 text NOT NULL,
    account_id uuid NOT NULL,
    challenge text NOT NULL,
    expires_at timestamp with time zone NOT NULL
);

-- An app's session. Only the hash of its token is kept.
CREATE TABLE auth_sessions (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    token_sha256 text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_used_at timestamp with time zone,
    expires_at timestamp with time zone NOT NULL,
    revoked_at timestamp with time zone
);

-- The master keys this database has been written under, by label.
CREATE TABLE encryption_key_versions (
    key_id text NOT NULL,
    algorithm text DEFAULT 'AES-256-GCM'::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    retired_at timestamp with time zone
);

-- An account's labels. A system label's Gmail id is its name (`INBOX`); the
-- name a person gave a label is sealed.
CREATE TABLE labels (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    provider_label_id text,
    kind text DEFAULT 'user'::text NOT NULL,
    color text,
    unread_count integer DEFAULT 0 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    sealed bytea,
    CONSTRAINT labels_kind_check CHECK ((kind = ANY (ARRAY['system'::text, 'user'::text])))
);

-- One row per message. The body is encrypted, and the subject, the people
-- and the preview line are sealed. Ids, dates and flags stay readable,
-- because the queries sort and filter by them.
CREATE TABLE messages (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    thread_id uuid NOT NULL,
    provider_message_id text NOT NULL,
    body_sha256 text,
    received_at timestamp with time zone NOT NULL,
    unread boolean DEFAULT false NOT NULL,
    has_attachments boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    body_ciphertext bytea,
    body_alg text DEFAULT 'AES-256-GCM'::text NOT NULL,
    body_envelope_version integer DEFAULT 1 NOT NULL,
    sealed bytea,
    CONSTRAINT messages_body_shape CHECK (((body_sha256 IS NULL) = (body_ciphertext IS NULL)))
);

-- The Google sign-in of an account, encrypted. `reconnect_needed_at` is
-- set when Google refuses it.
CREATE TABLE oauth_credentials (
    account_id uuid NOT NULL,
    refresh_token_ciphertext bytea NOT NULL,
    access_token_ciphertext bytea,
    access_token_expires_at timestamp with time zone,
    scopes text[] DEFAULT '{}'::text[] NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    token_alg text DEFAULT 'AES-256-GCM'::text NOT NULL,
    token_envelope_version integer DEFAULT 1 NOT NULL,
    reconnect_needed_at timestamp with time zone
);

-- A file waiting to go out with a message, encrypted, removed once the
-- message is sent or cancelled.
CREATE TABLE outbound_attachment_uploads (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    queue_id uuid,
    size_bytes bigint NOT NULL,
    sha256 text NOT NULL,
    ciphertext bytea NOT NULL,
    alg text DEFAULT 'AES-256-GCM'::text NOT NULL,
    envelope_version integer DEFAULT 1 NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    sealed bytea
);
ALTER TABLE ONLY outbound_attachment_uploads ALTER COLUMN ciphertext SET STORAGE EXTERNAL;

-- Each try at sending a queued message.
CREATE TABLE outbound_dispatch_attempts (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    queue_id uuid NOT NULL,
    attempt_no integer NOT NULL,
    provider_request_id text NOT NULL,
    outcome text DEFAULT 'started'::text NOT NULL,
    provider_message_id text,
    error text,
    started_at timestamp with time zone DEFAULT now() NOT NULL,
    finished_at timestamp with time zone
);

-- Messages waiting to be sent: held for undo, queued, or scheduled. Who
-- they go to and what they say is sealed.
CREATE TABLE outbound_queue (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    state outbound_queue_state DEFAULT 'held'::outbound_queue_state NOT NULL,
    idempotency_key text NOT NULL,
    client_idempotency_key text,
    body_sha256 text,
    in_reply_to_message_id uuid,
    send_and_archive boolean DEFAULT false NOT NULL,
    scheduled_at timestamp with time zone,
    hold_until timestamp with time zone,
    retract_until timestamp with time zone,
    attempts integer DEFAULT 0 NOT NULL,
    lease_owner text,
    lease_expires_at timestamp with time zone,
    provider_message_id text,
    last_error text,
    needs_attention boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    body_ciphertext bytea,
    body_alg text DEFAULT 'AES-256-GCM'::text NOT NULL,
    body_envelope_version integer DEFAULT 1 NOT NULL,
    next_attempt_at timestamp with time zone DEFAULT now() NOT NULL,
    attachment_upload_ids uuid[] DEFAULT '{}'::uuid[] NOT NULL,
    forward_attachment_ids uuid[] DEFAULT '{}'::uuid[] NOT NULL,
    sealed bytea,
    CONSTRAINT outbound_queue_body_shape CHECK (((body_sha256 IS NULL) = (body_ciphertext IS NULL)))
);

-- Every change of state of a queued message, in order.
CREATE TABLE outbound_queue_audit (
    id bigint NOT NULL,
    queue_id uuid NOT NULL,
    from_state outbound_queue_state,
    to_state outbound_queue_state NOT NULL,
    actor text NOT NULL,
    detail text,
    idempotency_key text,
    occurred_at timestamp with time zone DEFAULT now() NOT NULL
);

CREATE SEQUENCE outbound_queue_audit_id_seq;

ALTER SEQUENCE outbound_queue_audit_id_seq OWNED BY outbound_queue_audit.id;

-- Each try at telling a device of new mail, with the times that show how
-- long it took.
CREATE TABLE push_deliveries (
    id bigint NOT NULL,
    account_id uuid NOT NULL,
    device_id uuid,
    kind text NOT NULL,
    status text NOT NULL,
    event_at timestamp with time zone NOT NULL,
    delta_completed_at timestamp with time zone NOT NULL,
    sent_at timestamp with time zone NOT NULL,
    latency_ms double precision NOT NULL,
    error text,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    CONSTRAINT push_deliveries_kind_check CHECK ((kind = ANY (ARRAY['alert'::text, 'silent'::text])))
);

CREATE SEQUENCE push_deliveries_id_seq;

ALTER SEQUENCE push_deliveries_id_seq OWNED BY push_deliveries.id;

-- The devices to tell of new mail: Apple's token, the key the relay gave
-- the device, and the key alerts are sealed with.
CREATE TABLE push_devices (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    token text NOT NULL,
    platform push_platform NOT NULL,
    environment push_environment NOT NULL,
    bundle_id text DEFAULT ''::text NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    last_seen_at timestamp with time zone DEFAULT now() NOT NULL,
    relay_key text,
    alert_key text
);

-- How far each account has been read from Gmail, and until when Gmail
-- announces its changes.
CREATE TABLE sync_cursors (
    account_id uuid NOT NULL,
    history_id text,
    watch_expires_at timestamp with time zone,
    last_delta_at timestamp with time zone,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    last_history_id text
);

-- Which thread carries which label.
CREATE TABLE thread_labels (
    thread_id uuid NOT NULL,
    label_id uuid NOT NULL
);

-- One row per conversation. The subject, the preview line and the people
-- are sealed.
CREATE TABLE threads (
    id uuid DEFAULT gen_random_uuid() NOT NULL,
    account_id uuid NOT NULL,
    provider_thread_id text NOT NULL,
    last_message_at timestamp with time zone NOT NULL,
    unread boolean DEFAULT false NOT NULL,
    starred boolean DEFAULT false NOT NULL,
    trashed boolean DEFAULT false NOT NULL,
    snoozed_until timestamp with time zone,
    message_count integer DEFAULT 0 NOT NULL,
    has_attachments boolean DEFAULT false NOT NULL,
    created_at timestamp with time zone DEFAULT now() NOT NULL,
    updated_at timestamp with time zone DEFAULT now() NOT NULL,
    deleted_at timestamp with time zone,
    resurfaced_at timestamp with time zone,
    completed_at timestamp with time zone,
    sealed bytea,
    people_sealed bytea
);

ALTER TABLE ONLY outbound_queue_audit ALTER COLUMN id SET DEFAULT nextval('outbound_queue_audit_id_seq'::regclass);

ALTER TABLE ONLY push_deliveries ALTER COLUMN id SET DEFAULT nextval('push_deliveries_id_seq'::regclass);

ALTER TABLE ONLY accounts
    ADD CONSTRAINT accounts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY accounts
    ADD CONSTRAINT accounts_provider_provider_account_id_key UNIQUE (provider, provider_account_id);

ALTER TABLE ONLY attachments
    ADD CONSTRAINT attachments_pkey PRIMARY KEY (id);

ALTER TABLE ONLY auth_codes
    ADD CONSTRAINT auth_codes_pkey PRIMARY KEY (code_sha256);

ALTER TABLE ONLY auth_sessions
    ADD CONSTRAINT auth_sessions_pkey PRIMARY KEY (id);

ALTER TABLE ONLY auth_sessions
    ADD CONSTRAINT auth_sessions_token_sha256_key UNIQUE (token_sha256);

ALTER TABLE ONLY encryption_key_versions
    ADD CONSTRAINT encryption_key_versions_pkey PRIMARY KEY (key_id);

ALTER TABLE ONLY labels
    ADD CONSTRAINT labels_account_id_provider_label_id_key UNIQUE (account_id, provider_label_id);

ALTER TABLE ONLY labels
    ADD CONSTRAINT labels_pkey PRIMARY KEY (id);

ALTER TABLE ONLY messages
    ADD CONSTRAINT messages_account_id_provider_message_id_key UNIQUE (account_id, provider_message_id);

ALTER TABLE ONLY messages
    ADD CONSTRAINT messages_pkey PRIMARY KEY (id);

ALTER TABLE ONLY oauth_credentials
    ADD CONSTRAINT oauth_credentials_pkey PRIMARY KEY (account_id);

ALTER TABLE ONLY outbound_attachment_uploads
    ADD CONSTRAINT outbound_attachment_uploads_pkey PRIMARY KEY (id);

ALTER TABLE ONLY outbound_dispatch_attempts
    ADD CONSTRAINT outbound_dispatch_attempts_pkey PRIMARY KEY (id);

ALTER TABLE ONLY outbound_dispatch_attempts
    ADD CONSTRAINT outbound_dispatch_attempts_provider_request_id_key UNIQUE (provider_request_id);

ALTER TABLE ONLY outbound_dispatch_attempts
    ADD CONSTRAINT outbound_dispatch_attempts_queue_id_attempt_no_key UNIQUE (queue_id, attempt_no);

ALTER TABLE ONLY outbound_queue
    ADD CONSTRAINT outbound_queue_account_id_idempotency_key_key UNIQUE (account_id, idempotency_key);

ALTER TABLE ONLY outbound_queue_audit
    ADD CONSTRAINT outbound_queue_audit_pkey PRIMARY KEY (id);

ALTER TABLE ONLY outbound_queue
    ADD CONSTRAINT outbound_queue_pkey PRIMARY KEY (id);

ALTER TABLE ONLY push_deliveries
    ADD CONSTRAINT push_deliveries_pkey PRIMARY KEY (id);

ALTER TABLE ONLY push_devices
    ADD CONSTRAINT push_devices_account_token_key UNIQUE (account_id, token);

ALTER TABLE ONLY push_devices
    ADD CONSTRAINT push_devices_pkey PRIMARY KEY (id);

ALTER TABLE ONLY sync_cursors
    ADD CONSTRAINT sync_cursors_pkey PRIMARY KEY (account_id);

ALTER TABLE ONLY thread_labels
    ADD CONSTRAINT thread_labels_pkey PRIMARY KEY (thread_id, label_id);

ALTER TABLE ONLY threads
    ADD CONSTRAINT threads_account_id_provider_thread_id_key UNIQUE (account_id, provider_thread_id);

ALTER TABLE ONLY threads
    ADD CONSTRAINT threads_pkey PRIMARY KEY (id);

CREATE INDEX auth_sessions_account_idx ON auth_sessions USING btree (account_id);

CREATE INDEX messages_thread_received_idx ON messages USING btree (thread_id, received_at);

CREATE INDEX outbound_attachment_uploads_queue_idx ON outbound_attachment_uploads USING btree (queue_id) WHERE (queue_id IS NOT NULL);

CREATE INDEX outbound_attachment_uploads_unclaimed_idx ON outbound_attachment_uploads USING btree (created_at) WHERE (queue_id IS NULL);

CREATE INDEX outbound_queue_audit_queue_idx ON outbound_queue_audit USING btree (queue_id, occurred_at);

CREATE INDEX outbound_queue_due_idx ON outbound_queue USING btree (state, scheduled_at) WHERE (state = ANY (ARRAY['held'::outbound_queue_state, 'queued'::outbound_queue_state, 'scheduled'::outbound_queue_state]));

CREATE INDEX outbound_queue_lease_idx ON outbound_queue USING btree (lease_expires_at) WHERE (lease_expires_at IS NOT NULL);

CREATE INDEX outbound_queue_next_attempt_idx ON outbound_queue USING btree (next_attempt_at) WHERE (state = ANY (ARRAY['held'::outbound_queue_state, 'queued'::outbound_queue_state, 'scheduled'::outbound_queue_state]));

CREATE INDEX push_deliveries_account_created_idx ON push_deliveries USING btree (account_id, created_at DESC);

CREATE INDEX push_deliveries_alert_latency_idx ON push_deliveries USING btree (account_id, kind, created_at DESC);

CREATE INDEX push_devices_account_idx ON push_devices USING btree (account_id);

CREATE INDEX thread_labels_label_idx ON thread_labels USING btree (label_id, thread_id);

CREATE INDEX threads_account_last_message_idx ON threads USING btree (account_id, last_message_at DESC);

CREATE INDEX threads_deleted_at_idx ON threads USING btree (deleted_at) WHERE (deleted_at IS NOT NULL);

CREATE INDEX threads_snoozed_until_idx ON threads USING btree (snoozed_until) WHERE (snoozed_until IS NOT NULL);

ALTER TABLE ONLY attachments
    ADD CONSTRAINT attachments_message_id_fkey FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE;

ALTER TABLE ONLY auth_codes
    ADD CONSTRAINT auth_codes_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY auth_sessions
    ADD CONSTRAINT auth_sessions_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY labels
    ADD CONSTRAINT labels_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY messages
    ADD CONSTRAINT messages_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY messages
    ADD CONSTRAINT messages_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES threads(id) ON DELETE CASCADE;

ALTER TABLE ONLY oauth_credentials
    ADD CONSTRAINT oauth_credentials_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_attachment_uploads
    ADD CONSTRAINT outbound_attachment_uploads_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_attachment_uploads
    ADD CONSTRAINT outbound_attachment_uploads_queue_id_fkey FOREIGN KEY (queue_id) REFERENCES outbound_queue(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_dispatch_attempts
    ADD CONSTRAINT outbound_dispatch_attempts_queue_id_fkey FOREIGN KEY (queue_id) REFERENCES outbound_queue(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_queue
    ADD CONSTRAINT outbound_queue_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_queue_audit
    ADD CONSTRAINT outbound_queue_audit_queue_id_fkey FOREIGN KEY (queue_id) REFERENCES outbound_queue(id) ON DELETE CASCADE;

ALTER TABLE ONLY outbound_queue
    ADD CONSTRAINT outbound_queue_in_reply_to_message_id_fkey FOREIGN KEY (in_reply_to_message_id) REFERENCES messages(id) ON DELETE SET NULL;

ALTER TABLE ONLY push_deliveries
    ADD CONSTRAINT push_deliveries_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY push_deliveries
    ADD CONSTRAINT push_deliveries_device_id_fkey FOREIGN KEY (device_id) REFERENCES push_devices(id) ON DELETE SET NULL;

ALTER TABLE ONLY push_devices
    ADD CONSTRAINT push_devices_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY sync_cursors
    ADD CONSTRAINT sync_cursors_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;

ALTER TABLE ONLY thread_labels
    ADD CONSTRAINT thread_labels_label_id_fkey FOREIGN KEY (label_id) REFERENCES labels(id) ON DELETE CASCADE;

ALTER TABLE ONLY thread_labels
    ADD CONSTRAINT thread_labels_thread_id_fkey FOREIGN KEY (thread_id) REFERENCES threads(id) ON DELETE CASCADE;

ALTER TABLE ONLY threads
    ADD CONSTRAINT threads_account_id_fkey FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE;
