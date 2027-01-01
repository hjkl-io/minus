<p align="center">
  <img src="docs/images/icon.png" width="88" height="88" alt="">
</p>

<h1 align="center">Minus</h1>

<p align="center">
  A fast, keyboard-first mail app for Gmail, on iPhone, iPad and Mac.
</p>

<p align="center">
  <a href="https://minus.email">Website</a> ·
  <a href="#getting-the-app">Get the beta</a> ·
  <a href="docs/self-hosting.md">Host your own server</a> ·
  <a href="docs/architecture.md">How it works</a>
</p>

<p align="center">
  <a href="https://github.com/hjkl-io/minus/actions/workflows/ci.yml"><img src="https://github.com/hjkl-io/minus/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  &nbsp;
  <a href="LICENSE">MIT licence</a>
</p>

<p align="center">
  <img src="docs/images/mac-thread.webp" width="820" alt="Minus on a Mac: the list of mail on the left, an open conversation on the right.">
</p>

<p align="center">
  <img src="docs/images/iphone-inbox.webp" width="250" alt="The inbox on an iPhone.">
  &nbsp;
  <img src="docs/images/iphone-snooze.webp" width="250" alt="Choosing when a snoozed conversation comes back.">
  &nbsp;
  <img src="docs/images/iphone-calendar.webp" width="250" alt="The calendar, a month with the chosen day's events under it.">
</p>

I loved Sparrow, and Mailbox after it. Both were bought, and both are gone.
Minus is my attempt at that kind of mail app: small, simple and quick, so
you can act on what an email says without waiting for the app. I also think
we all deserve a good mail app that is free.
[Why I'm making Minus](https://minus.email/blog/why-minus/) is the longer
story. Here is what you get:

- **Your mail stays on your device.** The app signs in to Google itself and
  keeps your mail and your sign-in on the device. You don't need my server,
  or anyone's.
- **A server if you want one.** Some things need something that is always
  on: sending a scheduled message on time, bringing a snoozed thread back
  on time, alerting you the moment mail arrives. `minus-sync` does that. You
  can use the one I run, Minus Sync, or
  [run your own](docs/self-hosting.md).
- **One key for each thing.** With a keyboard you move through the list and
  archive, snooze, reply, label or search with a single key each. On an
  iPhone, a swipe archives or snoozes.
- **A calendar beside your mail**, read from Google Calendar, and widgets
  for your mail and the day's events.

## Getting the app

Minus is in beta, and you are welcome to try it. The builds go out through
TestFlight for iPhone, iPad and Mac. To join, write to
[beta@minus.email](mailto:beta@minus.email) with two addresses: the email of
your Apple Account, so I can invite you on TestFlight, and the Gmail address
you'll use in Minus, so I can let it sign in. Never send a password.

Minus will be on the App Store and the Mac App Store as **Minus Email**, and
it will be free.

## How it fits together

| Part | What it does |
|---|---|
| The app | Everything you see. One code base for iPhone, iPad and Mac. It keeps its own copy of your mail in SQLite, shows a change at once and undoes it if it is refused. |
| `minus-sync` (optional) | The server, if you want one: it holds the Google sign-in, stores the mail encrypted, sends, schedules and snoozes. Rust, one program, Postgres. |
| The relay | A small service that tells your device its mailbox has news, since only an app's publisher can send it a push. It holds no mail and no sign-in. It has its own repository: [minus-push-relay](https://github.com/hjkl-io/minus-push-relay). |

When you add an account you choose one of three setups for it: mail kept on
the device, Minus Sync, or a server of your own. I wrote up the three
setups, and how the parts talk to each other, in
[docs/architecture.md](docs/architecture.md).

## Layout

| Path | Purpose |
|---|---|
| `server/` | `minus-sync`: Rust (tokio, Axum, async-graphql, sqlx), a single program |
| `schema/` | The GraphQL contract between server and apps (`schema.graphql`), generated from the server and checked in. It is frozen |
| `core/` | `MinusEmailCore`, a Swift package: GraphQL client, the SQLite cache with full-text search, changes shown before they are confirmed, the outbox, the key map. Foundation and SQLite only |
| `swift/` | `MinusEmailDesign`, a Swift package: colours, type, spacing and sizes for every screen |
| `ios/` | The app, for all three devices. `Sources/MinusEmailIOS` is its logic, which builds and is tested on Linux; `Sources/MinusEmailIOSUI` is its screens |
| `ios/App/` | What Xcode needs to make the apps: `project.yml` (XcodeGen), the icon, the notification extension and the widgets (`Widgets/`) |
| `selfhost/` | The compose file and web server config for running `minus-sync` yourself |
| `infra/` | Notes and scripts for running `minus-sync` on fly.io with managed Postgres |
| `docs/` | How the parts work and why |
| `scripts/` | `source-check`, which holds files and functions to their length limits |

## Keys

These work with a keyboard on any of the three devices:

| Key | Does |
|---|---|
| `j` / `k`, or the arrows | Next and previous thread |
| Return | Open the thread |
| Escape | Back |
| `e` | Archive |
| `h` | Snooze |
| `s` | Star |
| `u` | Read or unread |
| `l` | Label |
| `x` | Select |
| `r` | Reply |
| `c` | New message |
| `/` | Search |
| `1` / `2` | Mail and calendar |
| Command and a number | Show that account; Command-0 shows all inboxes |
| Space, Page Down, Page Up | Read through an open thread |

If you want to change one, the keys are in
`core/Sources/MinusEmailCore/Palette/KeyboardMap.swift` and what each does
is in `ios/Sources/MinusEmailIOSUI/App/KeyboardShortcuts.swift`.

## Building

### Tools

I use [Nix](https://nixos.org): `nix develop` gives you Rust, `flyctl`,
`gh`, Postgres and Python at the versions in `flake.lock`. It does not
include Swift. To build the apps you need macOS with Xcode; their logic
also builds on Linux, and the checks below run it in Docker.

### The server

```sh
cd server
PORT=8080 DATABASE_URL=postgres://localhost/minus cargo run
```

Without `DATABASE_URL` the server starts, serves the schema and reports
`db: "unconfigured"` from `/health`. To do anything with mail it needs a
database, an encryption key and a Google OAuth client. You'll find every
setting in [docs/self-hosting.md](docs/self-hosting.md), and
`minus-sync check` tells you whether your setup will work.

What it serves:

- `GET /health`: whether it is up and can reach Postgres.
- `POST /graphql`: queries and mutations. `GET /graphql` is a playground.
- `/graphql/ws`: subscriptions, as GraphQL over WebSocket.
- `GET /oauth/google/start` and `/oauth/google/callback`: signing in.
- `POST /webhooks/gmail`: Gmail's announcements of new mail, through Cloud
  Pub/Sub. Without a topic the server asks Gmail at an interval instead.

You can give it settings through the environment or a config file,
`minus.toml` (the one `MINUS_CONFIG` names, else the one in the working
directory, else `/etc/minus/minus.toml`). The environment wins. Add `_FILE`
to any setting to have it read from a file instead.

### The apps

You can build for the simulator straight from the Swift package, with no
Xcode project:

```sh
cd ios
./scripts/build-app.sh          # assembles build/Minus.app for the simulator
xcrun simctl install booted build/Minus.app
xcrun simctl launch booted email.minus.app
```

You need macOS with Xcode and an iOS 17 simulator. On first launch, choose
**Explore the sample inbox** to look around without an account: nothing is
sent.

Device and Mac builds go through XcodeGen (`brew install xcodegen`):
`ios/scripts/archive.sh` makes the iPhone and iPad archive and
`ios/scripts/archive-mac.sh` the Mac one. Both build unsigned, so you don't
need an Apple account to try them. Signing and TestFlight are covered in
[docs/releasing.md](docs/releasing.md).

**Please use your own Google client.** This repository doesn't include
mine. To sign in to Google from your own build, make an OAuth client of the
iOS kind in your Google Cloud project and give the build its client ID as
`GOOGLE_CLIENT_ID`: the archive scripts read it from the environment, and
the `testflight` workflow from a repository variable of that name. A build
without one still signs in through a server; it just doesn't offer to keep
mail on the device. Give your build its own bundle identifier too.

## Checks

```sh
just ci-rust     # the server: format, Clippy, tests against Postgres, the schema
just ci-swift    # the apps' logic on Linux, and a parse of the screens
```

Run `just ci-rust` inside `nix develop`; it starts its own Postgres in
Docker. `just ci-swift` needs only Docker. `just` on its own lists every
recipe. The screens (`MinusEmailIOSUI`) and the design package's tests only
compile on macOS, so CI does that part.

A few things I hold the code to with tests:

- `core/` tests measure search over 20,000 cached threads (under 300 ms) and
  opening a cached thread (under 50 ms).
- `server/tests/kill9_harness.rs` kills the server process in the middle of
  a send, and before a scheduled one is due, and checks a new process
  carries on from the stored rows.
- `server/tests/event_fanout.rs` checks that an event reaches a client
  connected to a different copy of the server.

## Contributing

I'd be glad of your help. Start with [CONTRIBUTING.md](CONTRIBUTING.md),
which is short. [AGENTS.md](AGENTS.md) has the rules I ask every change to
follow, whether a person or an agent writes it, and
[docs/CODE-STANDARDS.md](docs/CODE-STANDARDS.md) gives my reason for each.
If you find a security problem, please report it the way
[SECURITY.md](SECURITY.md) describes, not in a public issue.

## More to read

- [docs/architecture.md](docs/architecture.md): where mail lives, and who
  talks to the mail service.
- [docs/self-hosting.md](docs/self-hosting.md): running your own server.
- [docs/at-rest-encryption.md](docs/at-rest-encryption.md): what the server
  stores sealed, and what stays readable.
- [docs/notifications.md](docs/notifications.md) and
  [docs/ios-push-contract.md](docs/ios-push-contract.md): how an alert
  reaches a device without the relay reading it.
- [docs/graphql-contract.md](docs/graphql-contract.md): the contract
  between server and apps, and how a send moves through the queue.
- [docs/design-tokens.md](docs/design-tokens.md): colours, type, spacing
  and sizes.
- [docs/releasing.md](docs/releasing.md): how a build gets to TestFlight
  and the server to its host.
- [infra/fly/README.md](infra/fly/README.md) and
  [infra/postgres/README.md](infra/postgres/README.md): the hosted
  server's setup.

## License

[MIT](LICENSE)

The apps use no third-party code. The server is built on the crates listed,
with their licences, in
[server/THIRD-PARTY-NOTICES.md](server/THIRD-PARTY-NOTICES.md); the
container image carries that file too.

Google, Gmail, Yahoo and Outlook, and their logos, are trademarks of their
owners. Minus is not affiliated with or endorsed by them.
