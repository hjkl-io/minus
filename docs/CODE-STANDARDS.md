# Code standards

The rules in [AGENTS.md](../AGENTS.md), each with its reason. `AGENTS.md` is
what an agent is given on every run, so it is kept short. This page is the
longer form, for a person deciding whether a rule still makes sense.

One aim sits behind all of them: **a person can read the code and audit it.**
Minus's code is mostly written by agents. That makes it cheap to write and
easy to let sprawl, and a mail client nobody can read cannot be trusted with
mail.

## Where the code stands

Some code is older than these rules. What still breaks one is written down
where a check can see it, and may only shrink:

- `core/…/GraphQL/Operations.swift` is one file past the limit. The script
  that checks every operation against the schema reads that one file.
- Some Rust functions are longer than 100 lines. Each carries
  `#[expect(clippy::too_many_lines)]`, which fails the build once the
  function is short enough to no longer need it.
- Some Swift functions are longer than 100 lines, most of them the `body` of
  a screen. They are in `scripts/source-check-known.txt`.
- The server keeps three statements outside its services, none of them about
  mail: the health check's `SELECT 1`, the `pg_notify` behind live updates,
  and the server version a self-hosted setup reports.
- `MobileAppModel` is split into extension files and is still one type. The
  parts of it that need no UI have yet to move to where Linux can test them.

## Who enforces what

| Rule | Checked by |
| --- | --- |
| File length, Rust and Swift | `just source-check`, in CI |
| Function length, Swift | `just source-check`, in CI |
| Function length, Rust | clippy (`too_many_lines`), in CI |
| Long paths in Rust code | clippy (`absolute_paths`), in CI |
| No new inline test module in Rust | `just source-check`, in CI |
| Formatting and clippy's defaults, Rust | `just fmt-check`, `just lint`, in CI |
| Everything else | the reviewer |

A breach in code a change adds or edits is a blocking finding in review. A
breach that was already there is not.

## Changes

### One purpose per change

A change that moves code must be reviewable as "nothing changed". That is only
possible when it contains nothing else. A reviewer can check a 3,000-line move
in minutes if every line is a move, and cannot check a 300-line move that
hides one changed condition.

- Moving, renaming and splitting: no behaviour change, and the tests pass
  unedited apart from their own location.
- New behaviour: touches only what it needs, and moves nothing.

### File size

Aim for a source file under 300 lines, and never take one past 500, tests not
counted. The numbers are a signal, not a goal: a file past them is usually
doing several jobs. Five small files that share one idea are harder to read
than one file of 450 lines, so split by subject and let the number tell you
when to look.

`scripts/source-check` counts every line that is neither blank nor a comment,
in the server's sources and the three Swift packages, leaving out generated
files and a Rust file's inline test module. The files already past 500 are in
`scripts/source-check-known.txt` with their count. The check fails when one of
them grows, and when one shrinks it asks for the number to be lowered, so the
list only ever gets shorter.

### Function length

A function stays under 100 lines. This matters more to a reader than file
size: a long file of short functions can be read one piece at a time, and a
function of 300 lines cannot.

Clippy counts a Rust function's lines. `scripts/source-check` counts the lines
of code inside a Swift function, initializer or computed property, so that a
screen's `body` is held to the same number as any other function.

## Server

### Database access lives in services

All SQL belongs in `server/src/services/`, one module per domain. Everything
else calls a service.

Why: a question such as "what can change a thread's labels?" or "where is a
subject written?" should not mean reading the whole server. With services
there is one place per domain to read, one place to check that a query is
scoped to the caller's account, and one place to check that what it stores is
sealed.

The services share one handle, `Store`, which holds the database and the
keys. Each subject is a file of `impl Store` methods: `services/accounts.rs`,
`services/threads.rs`, `services/queue/enqueue.rs`. A caller writes
`backend.store.enqueue(…)`; the file to read is the one named for the subject.
One handle, not a struct per subject, because the subjects share the sealing
of what they store and often one transaction.

A method of a service follows one shape:

- **It is named for what it does in the domain:** `enqueue`, not
  `insert_queue_row`.
- **A missing row is said in the return type.** A method that may find
  nothing returns an `Option`; one that must find its row returns an error
  when it does not. A caller picks the one that matches what a missing row
  means to it.
- **The rules live with the write.** That a subject is sealed before it is
  stored is the service's business, so every caller gets it.
- **Nothing about the caller.** A method takes plain arguments and returns
  plain values. It does not know whether GraphQL or sync called it.
- **Its tests sit beside it,** in `services/<domain>/tests/`.

Queries stay sqlx, written out. The server leans on what Postgres does (row
locks for the send queue, upserts, partial indexes) and its migrations are
frozen SQL; an ORM would hide the first and fight the second.

### Sealed text

A column that holds words a person wrote, or a name or address, is sealed
with the account's key. The database then cannot search, sort or count by it:
the service opens the rows and does that work itself.
[at-rest-encryption.md](at-rest-encryption.md) lists what is sealed, what
stays readable and why.

### Modules

A module becomes a directory when it has parts. Split by subject, such as
`gmail/sending.rs` and `gmail/calendar_api.rs`, not by kind, such as `helpers.rs`
or `types.rs`: a reader looks for what the code is about.

### Tests

Unit tests live in a `tests/` folder inside the module they test:

```
server/src/services/queue/
    mod.rs          # ends with: #[cfg(test)] mod tests;
    tests/
        mod.rs
        leases.rs
```

They are still part of the module, so they can reach private functions. The
source file then holds only the code. Tests that use the crate's public
interface alone, and every test that needs Postgres, stay in `server/tests/`.

### Imports

Names are imported at the top of the file and used bare in the code. This
holds for every name: our own modules, the standard library and other crates.

```rust
// Not this
let rows: Vec<crate::services::QueueRecord> =
    backend.store.claim_due(&worker, 30, 10).await?;
let wait = std::time::Duration::from_secs(60);

// This
use std::time::Duration;

use crate::services::QueueRecord;

let rows: Vec<QueueRecord> = backend.store.claim_due(&worker, 30, 10).await?;
let wait = Duration::from_secs(60);
```

Why: a long path repeated through a function hides what the line does, and
the list of imports at the top of a file is the quickest way to see what the
file depends on. For the same reason there is no `use` inside a function
body: an import a reader finds halfway down a file is one they did not know
about while reading the half above it.

- A path in code has at most two parts: `QueueRecord`, `fs::read`,
  `sqlx::query`. Calling a function through its module is ordinary Rust and
  stays.
- When two names clash, rename one where it is imported:
  `use a::Error as AError`.
- A type is named bare (`Duration`, `PathBuf`). `Result` and `Error` are the
  exception, because every crate has one: write `io::Result`.

## Apps

### A screen talks to the model

A file in `MinusEmailIOSUI` arranges views and asks the model for what it
shows. It does not open a URL session, run SQL or call Gmail. The model
reaches the outside through the protocols in `MobileBackend`
(`MobileMailboxSource`, `MobileOutboundSender`, `MobileCalendarSource`), which
is what lets the sample inbox and the tests stand in for a real account.

This is the server's services rule in the apps' terms: one place where mail
is fetched, one where it is stored, and screens that cannot bypass either.

### Logic goes where Linux can test it

`MinusEmailCore` and `MinusEmailIOS` build and test on Linux; `MinusEmailIOSUI`
compiles only on a Mac, in CI. So a rule written inside a screen or the UI
model is tested by nobody until a person tries the build. What needs no
UIKit, AppKit or SwiftUI goes in the logic packages, with a test.

### Screens, components and tokens

The screens sit in folders by subject under `MinusEmailIOSUI`: `Inbox/`,
`Thread/`, `Compose/`, `Calendar/`, `Settings/`, `SignIn/`, `Mac/`,
`Components/` for what several screens share, `Model/` for the state they
show and `App/` for the root view and the keys.

A screen composes components. Anything used twice, or likely to be, is a
component of its own, so a fix is made once. Sizes, spacing and colours come
from `MinusEmailDesign`; a literal point size or colour in a view is a
mistake.

### Splitting a large type

Swift lets a type's methods live in extensions, each in its own file. A type
past the file limit is split that way, by subject:
`MobileAppModel+Search.swift`, `MobileAppModel+Compose.swift`. Stored
properties have to stay in the type's own declaration, and a member an
extension in another file uses cannot be `private`; make it internal, not
public.

That is a cost: the screens are in the same module as the model, so a member
made internal for an extension file is one a screen could now reach. A screen
still does not write the model's state; it calls a method that does.

An extension file is a step, not the end: a subject with no need of the UI
moves out of the model altogether, into a type of its own in `MinusEmailIOS`.

### Tests

Swift packages already keep tests apart, in `Tests/`. A test file is named
for the source file it tests.

## Comments

A comment costs the reader time, so it has to tell them something the code
cannot.

Write one for:

- a rule of the product: why a scheduled message keeps a readable copy until
  it is sent;
- a constraint from outside: a Gmail limit, something Apple's push service
  requires;
- a trap: something that looks wrong and is right.

Do not write one for:

- what the next line does;
- what the code used to do, or the task or bug behind it. That is history, and
  it belongs in the commit message, where it stays attached to the change;
- a heading over a block of steps. Name a function instead.

Every public item has a doc comment saying what it is for.
