# Working on Minus

These rules apply to every change in this repository, by a person or an agent.
[docs/CODE-STANDARDS.md](docs/CODE-STANDARDS.md) gives the reason for each one
and says how far the code is from it. The aim behind all of them: a person can
read the code and audit it. The README covers building and the layout.

The rules apply to code a change adds or edits. Code that already breaks them
is being moved over step by step; do not fix it in passing.

## Checks

Run these before handing work over, and quote their result:

- `just ci-rust`, when the change touches `server/` or `schema/`. Run it
  inside `nix develop`; it starts its own Postgres in Docker.
- `just ci-swift`, when the change touches `core/`, `ios/`, `swift/` or
  `schema/`. It needs Docker.
- both, when it touches both; neither, when it changes documentation only.

`just ci-swift` tests the apps' logic and only parses the screens
(`MinusEmailIOSUI`). The screens are compiled by CI's macOS jobs and nowhere
else: say so in the hand-over when a change touches them.

## Branches, pull requests and CI

- **Branch from a fetched `origin/main`**, and check the base again after a
  squash-merge. A pull request that conflicts runs no CI.
- **Push with an explicit refspec**: `git push origin HEAD:refs/heads/<branch>`.
- **A draft pull request runs no CI.** Keep it a draft until the local checks
  pass, then mark it ready once. macOS minutes cost ten times Linux ones.
- **TestFlight builds come from `main` only.**

## Changes

- **One purpose per change.** A change that moves or restructures code changes
  no behaviour. A change that adds behaviour does not move code around.
- **Keep files small.** Aim for a source file under 300 lines and never take
  one past 500, tests not counted. If your change would do that, or the file
  is already past 500, put the new code in a new file. Split by subject, never
  only to meet the number. `just source-check` fails on a Rust or Swift file
  past 500 lines of code; blank lines and comment lines are not counted.
- **Keep functions short.** A function stays under 100 lines. Clippy fails
  on a longer Rust function, `just source-check` on a longer Swift function,
  initializer or computed property.
- **What was already past a limit** is listed in
  `scripts/source-check-known.txt`, or marked `#[expect(clippy::too_many_lines)]`
  in Rust. A number there may only go down, and nothing is added.

## What must not change

- **A migration that has been merged is never edited**: the server refuses
  to start when an applied migration's text has changed. A change to the
  schema is a new file beside the others.
- **The labels in `crypto.rs` (`minus.*.v1`) never change.** Stored data is
  sealed under them, and changing one makes what is stored unreadable.
- **`schema/schema.graphql` is frozen.** A change to it is a change to every
  released app: it is decided first, then made on purpose.

## Server (Rust)

- **Database access lives in services.** All SQL belongs in
  `server/src/services/`, one module per domain (accounts, mail, labels, the
  outbound queue, uploads, push). GraphQL resolvers, sync, the queue worker
  and the HTTP handlers call a service; they contain no SQL. A service's
  methods are `impl Store` blocks, one file per subject, so a caller writes
  `backend.store.enqueue(…)` and the file that holds it is named for it.
- **Queries are sqlx**, written out. No ORM.
- **What a row says about mail is sealed.** A new column that holds a
  subject, a name, an address or any other words a person wrote is sealed
  with the account's key, never stored readable.
  [docs/at-rest-encryption.md](docs/at-rest-encryption.md) lists what stays
  readable and why.
- **A module is a directory once it has parts.** Split by what the code is
  about, not by kind. Nested modules are fine.
- **Tests sit in a `tests/` folder inside the module they test**, not at the
  bottom of the source file: `#[cfg(test)] mod tests;` is the form, and
  `just source-check` fails on a new `#[cfg(test)] mod … { … }` in a source
  file. Tests that go through the crate's public interface stay in
  `server/tests/`.
- **Import names; do not spell out paths in code.** Write
  `use crate::store::NewMessage;` at the top of the file and `NewMessage` in
  the code. A path in code has at most two parts, such as `fs::read` or
  `sqlx::query`. No `use` inside a function body. When two names clash,
  rename one in its import.

## Apps (Swift)

- **A screen talks to the model, and to nothing behind it.** Files in
  `MinusEmailIOSUI` do not call the network, the database or Gmail. The
  model calls the protocols in `MobileBackend`; SQLite stays in
  `core/…/Cache`, Gmail's HTTP in `ios/…/Google`.
- **Logic goes where Linux can test it.** What needs no UIKit, AppKit or
  SwiftUI belongs in `MinusEmailIOS` or `MinusEmailCore`, with a test.
- **A screen composes components.** Anything used twice, or likely to be, is
  a component of its own.
- **Use the tokens.** Sizes, spacing and colours come from `MinusEmailDesign`,
  never from literal values.
- **A type too large for one file is split by subject** into extensions,
  each in a file named for it: `MobileAppModel+Search.swift`. A member an
  extension in another file uses becomes internal, never public.
- **Screens sit in folders by subject** under `MinusEmailIOSUI`: `Inbox/`,
  `Thread/`, `Compose/`, `Calendar/`, `Settings/`, `SignIn/`, `Mac/`,
  `Components/`, `Model/`, `App/`.
- **Tests mirror the sources**: `Sources/MinusEmailIOS/RichText.swift` is
  tested in `Tests/MinusEmailIOSTests/RichTextTests.swift`.

## Comments

- **Say why, not what.** Write a comment when the code cannot show the reason:
  a rule of the product, a constraint from outside, a trap for the next reader.
- **No history.** What the code used to do, the task that asked for it and the
  bug it fixed belong in the commit message.
- **No narration.** Do not describe each step. If a block needs a heading, make
  it a function with a name.
- Every public item has a doc comment saying what it is for.
