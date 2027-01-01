# Encryption at rest

The server caches mailbox content so delivery stays fast and clients sync
through one private API. What it stores is private, so message bodies,
sign-in tokens and what the rows say about mail are **envelope-encrypted at
rest**.

## Threat model

- A leaked Postgres database, backup or read replica must not expose
  message bodies, OAuth tokens or what a row says about mail.
- A stolen application secret must not require re-encrypting every body.
- Logs, traces, and error paths must never contain plaintext bodies or tokens.
- Transport is already TLS; this design covers data at rest.

## Envelope scheme

1. On account creation, generate a random 256-bit **data encryption key (DEK)**
   per account.
2. Wrap the DEK with the deployment **master KEK** (`MASTER_ENCRYPTION_KEY`, a
   deployment secret; never in the repo) using an AEAD (AES-256-GCM).
   `MASTER_ENCRYPTION_KEY_ID` names the active KEK version.
3. Store only `dek_wrapped`, `dek_key_id`, `dek_version`, and `dek_rotated_at`
   on `accounts`.
4. Encrypt each payload with the account DEK using an AEAD with a fresh nonce:
   - message bodies, as `body_ciphertext` in Postgres;
   - composed and queued bodies the same way, until they are sent;
   - files a client uploads to send as attachments (`POST
     /attachments/uploads`), as `ciphertext` in
     `outbound_attachment_uploads` until their message is sent, cancelled,
     or a day passes with no message claiming them;
   - OAuth refresh/access tokens into `oauth_credentials.*_ciphertext`;
   - what the rows say about mail, as JSON in a `sealed` column beside the
     ids and dates: a thread's subject,
     preview line and people; a message's subject, preview line, sender and
     recipients; a label's name; an attachment's and an upload's file name and
     type; a queued message's subject, sender and recipients; and the
     account's own address, send-as addresses with their signatures, and
     picture address.
5. Decrypt in memory only at the authenticated read path or the just-in-time
   dispatch path; zero plaintext after use. Never log payload or key material.

A received attachment's content is not stored: its row says what it is, and
the file is read from Gmail when the app asks for it.

No object store is used.

Ciphertext wire format (everything sealed):

```text
"MNS1" | envelope_version (1 byte) | nonce (12 bytes) | AES-256-GCM ciphertext + tag
```

`body_sha256` is a keyed hash of the plaintext (HMAC-SHA256), and an uploaded
attachment's `sha256` is the same thing for the file. The key is derived from
the account's DEK, so a stored hash cannot be compared with the hash of a
guessed text or a known file. The column and field names date from when these
were plain SHA-256.

Each kind of payload is sealed under associated data of its own
(`minus.body.v1:`, `minus.attachment.v1:`, `minus.token.v1:` followed by
the account id, and `minus.text.v1:` followed by the column and the account
id), so one kind never opens as another, one column's text never opens as
another's, and nothing opens for another account.

## Finding an account by its address

Gmail's notifications name an account by its address, and the address is
sealed. `accounts.provider_account_id` therefore holds a keyed hash of the
lowercased address (HMAC-SHA256 under a key derived from the master KEK), and
an account is looked up by that. A new master key gives different hashes:
rotating the KEK must write them again, as it re-wraps the DEKs.

## Rotation

- **KEK rotation:** add the new KEK under a new `dek_key_id`, re-wrap each
  account DEK in a background job, bump `dek_version`/`dek_rotated_at`. No body
  re-encryption, no downtime, no migration.
- **DEK compromise:** per-account job decrypts, re-encrypts under a fresh DEK,
  and re-wraps; scoped to one account.
- `encryption_key_versions` records master-key versions (metadata only; key
  material never leaves the secret manager).

## What stays plaintext (explicit, reviewable)

What the database sorts, filters and joins by, and nothing a person wrote:

- Ids, Gmail's ids for threads, messages and labels, and which thread carries
  which label. A system label's Gmail id is its name (`INBOX`, `SENT`); a
  label the account made has an opaque one.
- Dates, counts, sizes and flags: when a message arrived, whether it is
  unread or starred, how many messages a thread has, how large a file is,
  when a message is scheduled, a label's colour and unread count.
- The outbound queue's state, attempts and audit trail, and the error text of
  a failed send, which is Gmail's answer and can name an address it refused.
- An attachment row's id is a plain hash of its message id, file name, type
  and size, kept because the apps hold these ids; someone holding the row can
  test a guess at the name.
- Device push tokens and the keys devices register for alerts.

Because the words are sealed, the database cannot search or count them. The
fallback search opens threads newest first until enough match, looking no
further back than 20,000 threads, and the contact list is counted from the
newest 50,000 messages.

None of this keeps the mail from whoever holds the master key, and the server
holds the Gmail sign-in: it can fetch the mail from Google. The sealing is
against a leaked database, backup or replica.

## GraphQL contract surface

- Clients send composed bodies as `MessageBodyInput { text, html }` over TLS.
  The server encrypts on receipt; clients never hold DEKs or KEKs.
- Cached bodies are returned as `bodyText`/`bodyHtml` plus `bodySha256`.
  No key ids, wrapped keys, nonces, or ciphertext are exposed, nor how a
  body is stored.
- Queue rows expose the same `bodySha256`, so the scheduled view can show
  state without fetching the body.

## The keys

`MASTER_ENCRYPTION_KEY` is the master KEK and `MASTER_ENCRYPTION_KEY_ID`
names its version. Both are deployment settings, never in the repository.
Losing the master key makes everything stored unreadable: keep a copy
somewhere safe. `minus-sync init` makes one for a new setup
([self-hosting.md](./self-hosting.md)).
