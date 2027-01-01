# Running your own server

Minus's app can keep an account's mail on the device, or connect to a
server (`minus-sync`) that keeps the mail in step and sends it: scheduled
sends, snoozes that return on time, notifications. This is how to run that
server yourself and point the published app at it.

What you need:

- A machine that is always on, with Docker, reachable from the internet on
  ports 80 and 443. A small one is enough: 1 CPU and 1 GB of memory.
- A domain name pointing at it, for example `mail.example.com`.
- A Google account that can make a project in Google Cloud. It costs
  nothing at this size.

Set aside about an hour, most of it in Google's console.

## What you are trusting

Your mail is copied to your machine and encrypted there with a key only you
have. Nothing of it goes to Minus's publisher. Two things outside your
machine take part:

- **Google**, whose mail it is, through a project that is yours.
- **The notification relay**, which the publisher runs because only the
  publisher's key can reach the published app through Apple. Your server
  hands it each alert sealed for the one device it is going to: the device
  made a key pair, kept the private half and gave your server the other.
  The relay and Apple pass on what they cannot read: no address, no
  sender, no subject. The server the publisher hosts sends its alerts the
  same way. [minus-push-relay](https://github.com/hjkl-io/minus-push-relay) has the details. You can leave the relay
  out; then new mail shows when you open the app.

## 1. A Google project

Your server signs in to Gmail as an app of your own, so nobody else's
limits or review apply to it.

1. In [Google Cloud](https://console.cloud.google.com/), make a project.
2. Under **APIs & Services → Library**, enable the **Gmail API** and the
   **Google Calendar API**.
3. Under **Google Auth Platform**, set up the consent screen: any name,
   your address for support, audience **External**.
4. Under **Data access**, add these scopes:
   - `https://www.googleapis.com/auth/gmail.modify`
   - `https://www.googleapis.com/auth/gmail.send`
   - `https://www.googleapis.com/auth/gmail.readonly`
   - `https://www.googleapis.com/auth/calendar.readonly`
   - `https://www.googleapis.com/auth/calendar.events`
   - `https://www.googleapis.com/auth/userinfo.profile` (the account's
     picture, shown beside it in the app; nothing breaks without it)
5. Under **Audience**, add the Google accounts that will use the server as
   test users.
6. Under **Clients**, create a client of the type **Web application**.
   Under **Authorised redirect URIs** add
   `https://mail.example.com/oauth/google/callback`, with your own domain.
   Keep the client id and the client secret for step 3.

**The weekly sign-in.** While the consent screen's status is *Testing*,
Google ends every sign-in after seven days, and the app asks you to sign in
again. To stop that, set the status to *In production* (**Audience →
Publish app**). You do not have to send it for verification for your own
use: Google then shows a warning that the app is unverified when you sign
in, which you pass with **Advanced**, and allows up to 100 accounts.

## 2. The files

```sh
mkdir minus && cd minus
curl -fsSLO https://raw.githubusercontent.com/hjkl-io/minus/main/selfhost/docker-compose.yml
curl -fsSLO https://raw.githubusercontent.com/hjkl-io/minus/main/selfhost/Caddyfile

docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/out" \
  ghcr.io/hjkl-io/minus-sync:latest init --domain mail.example.com --out /out
```

`init` writes two files, readable only by you, and never writes over one
that is there:

- `minus.toml`: the settings, with a new encryption key.
- `.env`: the domain, a new database password, and the user the server
  runs as.

**Copy `minus.toml` somewhere safe now.** The encryption key in it is the
only way to read what the server stores. If it is lost, the stored mail and
sign-ins are lost with it; you would start again with an empty database and
sign in afresh. Nothing in Gmail itself is affected.

## 3. The Google client

Open `minus.toml` and fill in the two lines under `[gmail]`:

```toml
[gmail]
oauth_client_id = "…apps.googleusercontent.com"
oauth_client_secret = "…"
```

## 4. Check, then start

```sh
docker compose run --rm server check
```

`check` reads the settings, reaches the database, tries the Google client
and the relay, and says what is wrong in words. When it ends with "The
setup is ready":

```sh
docker compose up -d
```

The first start asks for the domain's certificate, which takes a few
seconds. `https://mail.example.com/health` then answers with
`"status":"ok"`.

## 5. The app

On the sign-in screen of Minus, choose **Your server**, type your domain,
and sign in with Google. With an account already in the app, it is **Add
account** in the mailbox menu.

The first sign-in indexes the newest mail, the inbox first; older mail
arrives as you scroll or search.

## How new mail arrives

Out of the box the server asks Gmail once a minute whether anything
changed, which costs next to nothing (`poll_seconds` under `[gmail]`, from
15 seconds up). New mail therefore shows within about a minute.

To have it arrive at once, Gmail can announce changes through Pub/Sub. It
is optional, and more of Google's console:

1. In the same project, enable the **Cloud Pub/Sub API** and create a
   topic, for example `gmail-watch`.
2. On the topic, grant the role **Pub/Sub Publisher** to
   `gmail-api-push@system.gserviceaccount.com`.
3. Create a subscription on it with delivery type **Push** and the
   endpoint `https://mail.example.com/webhooks/gmail?token=…`, with the
   token from the commented line in your `minus.toml`.
4. Uncomment `pubsub_topic` and `pubsub_verification_token` in
   `minus.toml`, set the topic's full name
   (`projects/<project>/topics/gmail-watch`), and run
   `docker compose up -d --force-recreate server`.

## Settings

`minus.toml` is the place for them. Every setting can also be given in
the environment, in capitals, and the environment wins: `database_url` is
`DATABASE_URL`, and `oauth_client_id` under `[gmail]` is
`GMAIL_OAUTH_CLIENT_ID`. Any setting can name a file that holds it by
adding `_file` (`master_encryption_key_file = "/run/secrets/key"`), for
setups that keep secrets apart.

| Setting | What it is |
| --- | --- |
| `public_base_url` | The address the app is given. |
| `database_url` | Postgres. |
| `run_migrations` | Make and update the tables at start. Leave it on. |
| `master_encryption_key` | 32 bytes in base64. Encrypts what is stored. |
| `push_relay_url` | The notification relay. Remove it for no notifications. |
| `client_address_header` | The header your proxy writes a caller's address in (`X-Forwarded-For` behind the kit's Caddy). The limits on how much one caller may ask go by it. Without it every caller behind the proxy shares one allowance. Leave it out when there is no proxy. |
| `[gmail] oauth_client_id`, `oauth_client_secret` | Your Google client. |
| `[gmail] poll_seconds` | How often Gmail is asked, without Pub/Sub. |
| `[gmail] pubsub_topic`, `pubsub_verification_token` | Optional: instant arrival. |
| `sync_initial_message_limit` | Messages indexed at sign-in (1000; up to 5000). |
| `log_format` | `json`, or leave out for plain lines. |

## Looking after it

**Logs:** `docker compose logs -f server`.

**Updating:**

```sh
docker compose pull && docker compose up -d
```

The tables are brought up to date at start. When the app and the server
are both to be updated, update the server first.

**Backing up.** Two things: the database, and `minus.toml` for its key.

```sh
docker compose exec -T postgres pg_dump -U minus minus | gzip > minus-$(date +%F).sql.gz
```

Everything in the database can also be had again from Gmail by signing in
afresh, except what Gmail does not hold: messages scheduled and not yet
sent, and snoozes.

**Moving or restoring:** set up the files on the new machine with the old
`minus.toml` and `.env`, start Postgres alone
(`docker compose up -d postgres`), load the dump
(`gunzip -c minus-….sql.gz | docker compose exec -T postgres psql -U minus minus`),
then `docker compose up -d`.

## Other ways to run it

**Behind a web server or tunnel you already have.** Remove the `caddy`
service from `docker-compose.yml`, give `server` a port
(`ports: ["127.0.0.1:8080:8080"]`), and send your domain to it. It must
arrive as HTTPS at the address in `public_base_url`, and WebSocket
connections must be let through.

**Built from source,** for a machine the published image is not made for
(it is made for x86-64), or to run a change of your own. In a clone of the
repository:

```sh
cd selfhost
docker build -t minus-sync:local ../server
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD:/out" \
  minus-sync:local init --domain mail.example.com --out /out
docker compose -f docker-compose.yml -f docker-compose.build.yml up -d
```

**Without Docker.** `minus-sync` is one program that needs Postgres (17
is what it is tested with). It reads `minus.toml` from where it is started,
`/etc/minus/minus.toml`, or the file `MINUS_CONFIG` names.

## When something is wrong

Start with `docker compose run --rm server check`.

- **Google says "redirect_uri_mismatch".** The client's authorised
  redirect URI is not exactly `https://<your domain>/oauth/google/callback`.
- **Google says "Access blocked".** The account is not among the consent
  screen's test users, or a scope from step 1 is missing.
- **The app asks to sign in again every week.** The consent screen is
  still in *Testing*: see "The weekly sign-in".
- **No certificate.** The domain does not point at the machine yet, or
  ports 80 and 443 are closed. `docker compose logs caddy` says which.
- **No notifications.** Notifications must be on in the app's settings,
  and `push_relay_url` set. An alert that says only "New mail" reached the
  device but could not be opened there: turn notifications off and on in
  the app, which hands your server the device's key again. An app from
  before sealed alerts is sent a silent push instead, which iOS holds back
  in Low Power Mode and does not deliver to an app that was swiped away.
