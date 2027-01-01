# Managed Postgres

Postgres is the only durable store. It must be **managed** (Neon or
managed Fly Postgres), never an unmanaged single-node fly volume: the outbound
queue's durability guarantees depend on it.

## Recommended shape

- **Fly Managed Postgres**, Developer plan (`dev-256`, $4/month) for the beta.
  It allows 20 connections and 5 GB, and keeps one daily backup for one day, so
  take your own `pg_dump` copies. Move to Basic for point-in-time restore.
- **Neon** also works. Use the direct connection string (the pooler does not
  support `LISTEN`) and turn scale-to-zero off. The send queue polls every
  second, so the compute never sleeps and is billed all month.
- Same region as the app: Frankfurt (`fra`). It is one of the two European
  regions fly.io keeps after its 2027 consolidation, and it is in the EU.
- TLS required; store the connection string as the `DATABASE_URL` deployment
  secret, injected into the Fly app with `flyctl secrets set`.
- Before charging customers: point-in-time recovery enabled, at least 7 days
  retained, and a tested restore.

## Schema

The schema is versioned with `sqlx` migrations in `server/migrations/`:

```sh
cd server
DATABASE_URL=postgres://... sqlx migrate run
```

The service applies migrations when it starts with `RUN_MIGRATIONS=1`, which
`server/fly.toml` sets. `sqlx` takes an advisory lock, so concurrent
replicas will not apply the same migration twice.

## Connection rules

- Set a modest pool size (`max_connections = 10` per machine, so one machine on
  the Developer plan) and keep
  `DATABASE_URL` out of logs.
- The app treats Postgres as the single source of truth for queue rows, sync
  cursors, and normalized threads/messages. Account DEK wraps are stored on
  `accounts`; master-key material stays in the secret manager.
- Due-row leasing (`lease_owner`, `lease_expires_at`) makes queue sweeps safe
  across replicas. A startup sweep re-arms anything a restart missed.

## Do not

- Do not attach a Fly volume for data.
- Do not run Postgres on the app machine.
- Do not store plaintext bodies or tokens in Postgres. Bodies are
  ciphertext; beside them Postgres stores keyed hashes and encryption
  metadata. See `docs/at-rest-encryption.md`.
