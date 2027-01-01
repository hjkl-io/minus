# Architecture: where mail lives, and who talks to the mail service

The app is complete on its own. A person installs it, signs in to their
mail, and their mail and their sign-in stay on the device. A server is
something a person may add, not something the app needs.

## Three setups

An account is in one of these. The choice is per account, made when it
signs in.

| Setup | Who runs what | Where mail and the sign-in are | What it adds |
|---|---|---|---|
| On this device (default) | Nobody runs anything | The device | — |
| Minus Sync | The publisher runs `minus-sync` | That server, and the device's copy | Send later on time with the device off, snoozed mail back on time, alerts with their text |
| Own server | The person runs `minus-sync` | Their server, and the device's copy | The same, on a machine of their own |

Push notifications are separate from all three: see "The relay".

Changing an account from one setup to another is signing out and in again:
the setups name threads differently, so the device's copy is not shared.

## Two layers

Two questions are independent: who does the mail work for an account, and
which mail service that work talks to. Each has its own interface.

```
Screens (lists, thread, composer, settings)
        |
   the app model
        |
   MobileMailbox              always on the device: its copy of the mail, changes
        |                     shown at once and undone if refused, the outbox
   MobileBackend              who does the mail work for this account
     |- ServerMobileBackend   a minus-sync server (GraphQL and HTTP)
     |- GoogleMobileBackend   the device itself, talking to Gmail
     `- SampleMobileBackend   the sample inbox
```

- `MobileBackend` (`ios/Sources/MinusEmailIOS/MobileBackend.swift`) is the
  only way the mailbox, the app model and the screens reach mail that is
  not on the device: what changed, one thread, search, triage, sending,
  files, images, the calendar, and registering for notifications. They do
  not know whether a server or the device answers.
- The server is the same shape in Rust: an engine, a `MailProvider` trait
  (`server/src/provider.rs`) and a database.
- `MobileServices.makeBackend` picks the backend from the account's setup
  (`MobileConfiguration.setup`).

Calendar follows the same split. A mail account may have no calendar, so a
backend may answer that it has none.

## Rules for the interfaces

These keep a second mail service from forcing a rewrite. Gmail is the only
one built.

1. **No mail-service search text above the backend.** Screens ask for
   "inbox, older than this date"; the backend turns that into its own query.
2. **The sync position is opaque.** The mailbox stores whatever "where I
   left off" value the backend returns.
3. **Credentials belong to the backend.** On the device they live in the
   Keychain.
4. **The interface is built around "what changed since I last looked"**,
   plus fetch, change, send and search. That one call is what keeps the
   device's copy correct.

## The device's copy

`MinusEmailCore` (`core/`) imports only Foundation and the system SQLite,
so it builds and is tested on Linux.

`LocalStore` is an actor over one SQLite connection:

- `thread_summary` keeps a row of a list, with its place (inbox, archive
  and so on), snooze time and sort columns.
- `thread_fts` is a full-text index (FTS5) over subject, preview line,
  people and cached message bodies.
- `thread_payload` caches whole threads, so opening one does not wait for
  the network.
- `outbox` holds messages on their way and scheduled sends.
- `sync_state` stores the sync position.

`SearchLatencyTests` holds search over 20,000 cached threads under 300 ms
and a cached thread's open under 50 ms. These are numbers for the store
alone, on a test machine with small rows; the app's own measurements are
under Settings, Latency.

**Changes shown first.** `OptimisticTriageController.apply` writes the
change to the store, remembers what was there, then asks the backend. If
the backend refuses, it puts back only the fields the action touched, and
only while the store still holds the value it wrote, so a later change or a
sync wins.

**Sending.** `OutboundController` keeps a message for five seconds before
it is released, during which it can be taken back. After release it cannot:
once Gmail has a message it is sent, and the app never says otherwise. A
row that was on its way when the app stopped is picked up at the next
start, with the same key, so it is not sent twice.

## Mail on the device

In `ios/Sources/MinusEmailIOS/Google/`:

- `GoogleSignIn.swift`: signing in from the device with an OAuth client of
  the iOS kind. There is no client secret; the proof is PKCE. The client id
  is the `GoogleClientID` entry of the app's `Info.plist`, empty in the
  repository and filled in when the app is built. The grant is kept
  in the Keychain, one per account.
- `GmailMapping`: Gmail's JSON read into the app's mail types, by the same
  rules as the server's. Ids are Gmail's own. An attachment's id is its
  message's id and the part's place in the message, because Gmail gives a
  new attachment id on every read.
- `GmailSource`: what changed, one thread, search and older mail.
  - A new mailbox is read a page of threads at a time, the inbox first and
    then the rest.
  - After that a sync asks Gmail's history what changed and fetches only
    those threads. When the history no longer reaches back, the mailbox is
    read again from the start.
  - The sync position is `GmailCursor` as JSON. Nothing above reads it.
- `GmailTriage`: archive, inbox, read, unread, star, trash and labels,
  changed in Gmail thread by thread.
- `GmailMIME` and `GmailOutbound`: a message written out and sent through
  Gmail. A reply carries the `Message-ID` and `References` of the message
  it answers. Each message carries an id made from its send's key in
  `X-Minus-Message-ID`; a second try first looks for that id in the newest
  sent mail, so a send whose answer was lost is not sent twice.
- `PhoneOutbox`: what a server would keep for messages on their way, as a
  folder per account in the app's data: a message's files until it is sent,
  and the messages scheduled for later. A scheduled message leaves when the
  app is next open at or after its time.
- `GoogleCalendar.swift`: the calendar read and changed through Google's
  API, by the same rules as the server's.
- `GoogleMobileBackend`: the above together.

Snoozing: Gmail has no snooze in its API, so a snoozed thread is archived in
Gmail and the time is kept in the device's store. When the time has come
and the app runs, the thread goes back to the inbox, unread. With
notifications allowed the device also sets itself a reminder for that time.
A snooze made on one device is known only to that device.

## What the device cannot do alone

| | On the device | With a server |
|---|---|---|
| New-mail alert | Usually within seconds; iOS decides | On time |
| Send later | Sent when the app is next open at or after the time | Sent on time |
| Snoozed mail | A local reminder at the time; the thread moves back when the app next runs | Back on time |

The app says so where it matters, for example beside a send-later time.

## Accounts

- More than one account, each with its own setup, its own credentials and
  its own store file.
- `MobileConfiguration`: each account has a key. The server address, the
  session, who is signed in and the sync time are kept per account.
- `MobileAccountsModel` (`ios/Sources/MinusEmailIOSUI/Model`): one
  `MobileAppModel` per account, all of them at work at once: mail arrives
  and the unread count moves for an account that is not on screen. It owns
  what the app has one of: the number on the icon, the notification
  callbacks, and what the widgets show.
- A notification names its account. It goes to that account's model, and a
  tap switches to it.

The combined inbox ("All Inboxes") is the same screens over the same
models:

- `CombinedInbox` (`ios/Sources/MinusEmailIOS`) merges the accounts'
  inboxes, newest first, and remembers whose each thread is.
- Archive, trash, star, snooze and read go to the account a thread belongs
  to. Opening a thread of another account brings that account on screen
  without leaving the list, so the thread, a reply and an undo are that
  account's.
- Only the inbox is combined. Search, the other mailboxes, labels, the
  calendar and settings are those of the account last worked in.

## The relay

Only the publisher of an App Store app can send notifications to it. So the
published app needs one small service run by its publisher, whatever setup
an account is in. It is a repository of its own,
[minus-push-relay](https://github.com/hjkl-io/minus-push-relay): a
Cloudflare Worker apart from any mail server, whose README says how it
works and how it is set up.

- It keeps device registrations and sends "this device has news" to Apple.
- It never holds mail or a sign-in that can read mail. A device proves its
  address with Google's signed statement of it (an id token), and the relay
  keeps a keyed hash of the address, not the address.
- The build names the relay in `MinusEmailRelayURL` (both `Info.plist`
  files). Empty, the app registers nowhere and mail shows when it is opened.

For an account the device reads itself, `RelayPush`
(`ios/Sources/MinusEmailIOS/Google`) registers with the relay, then asks
Gmail to announce the mailbox's changes to the topic the relay names. The
relay's push is silent: the app wakes, fetches, and announces what is new
itself. iOS decides when a silent push is delivered, and delivers none to
an app that was swiped away.

A server reaches devices through the relay and no other way; it holds no
Apple key. Its alerts are sealed for the device, so the relay cannot read
them. [notifications.md](./notifications.md) and
[ios-push-contract.md](./ios-push-contract.md) describe that path.

## Widgets

The widgets cannot reach the app's store. The app writes a small snapshot
(`WidgetSnapshot`: the newest inbox rows, the unread count, the coming
events) into a Keychain group it shares with the widget extension, and asks
the widgets to draw again when it changes. A widget shows what the app last
saw.

## Running your own server

[self-hosting.md](./self-hosting.md) is the guide. A person running their
own server uses their own Google project, so nobody else's limits or review
apply to it.

## Costs accepted

Each mail service is written twice: in Swift for the device, in Rust for
the server.
