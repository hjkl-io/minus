# fly.io provisioning

How the hosted server, Minus Sync, runs on fly.io. `server/fly.toml` is the
committed source of truth; this page is the procedure around it. To run a
server of your own on any machine, [`docs/self-hosting.md`](../../docs/self-hosting.md)
is the shorter way.

## Create the app

```sh
cd server
flyctl apps create minus-sync
flyctl deploy --remote-only
```

The app is **stateless by rule**:

- no `[mounts]` in `fly.toml`, no `flyctl volumes` for this app;
- Postgres is managed, never a single Fly volume;
- any machine can serve any request or WebSocket.

`infra/scripts/check-stateless.sh` (and CI) rejects a `[mounts]` block or a
`volumes` reference in the app config.

## Secrets

Set these with `flyctl secrets set` (values come from deployment secrets, never
from the repo):

| Secret | Purpose |
|---|---|
| `DATABASE_URL` | Managed Postgres connection string (see `../postgres`) |
| `GMAIL_OAUTH_CLIENT_ID` | Google OAuth client id |
| `GMAIL_OAUTH_CLIENT_SECRET` | Google OAuth client secret (if the client type issues one) |
| `GMAIL_PUBSUB_TOPIC` | Full Pub/Sub topic resource for `users.watch` |
| `GMAIL_PUBSUB_VERIFICATION_TOKEN` | Shared secret/OIDC audience for the Pub/Sub push webhook |
| `MASTER_ENCRYPTION_KEY` | Master KEK wrapping per-account DEKs for cached bodies and OAuth tokens (envelope encryption; see `docs/at-rest-encryption.md`) |
| `MASTER_ENCRYPTION_KEY_ID` | Version label for the active master KEK (e.g. `kek-2026-11`) |

`PUSH_RELAY_URL`, the notification relay, is an ordinary `[env]` setting, not a secret. So is `CLIENT_ADDRESS_HEADER`, set to `Fly-Client-IP`: the header Fly's proxy writes a caller's address in, which the server's limits go by.

`GRACE_HOLD_SECONDS` is an ordinary `[env]` setting, not a secret. It defaults
to `0` (no server hold); set it to at most `30` only if telemetry justifies a
server-side grace window. The 5s retract window is client-side.

`GOOGLE_OAUTH_REDIRECT_URI` (registered callback, e.g.
`https://<api-host>/oauth/google/callback`), `PUBLIC_BASE_URL`, and
`MINUS_APP_REDIRECT_URI` are public config, not secrets. `RUN_WORKERS=0`
disables the outbound queue and watch re-arm workers for one-off jobs.

[`docs/self-hosting.md`](../../docs/self-hosting.md) lists every setting and
says how to make the Google client and the Pub/Sub topic.

## Deploy and scale

The **deploy-server** workflow deploys `main`, started by hand
([`docs/releasing.md`](../../docs/releasing.md)). Do not deploy from a
feature branch.

```sh
flyctl scale count 2 --region fra
flyctl logs
```

Horizontal scaling is safe: due-row leasing in Postgres serializes queue
dispatch, and clients reconnect subscriptions to any machine. Events reach
every machine's clients through Postgres `LISTEN/NOTIFY`. Mind the
database's connection limit when adding a machine.

## Health

`GET /health` returns JSON and a non-2xx status when Postgres is configured but
unreachable. fly.io uses it as the HTTP check.
