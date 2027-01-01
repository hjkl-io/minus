# Contributing

Thank you for looking. Issues and pull requests are both welcome. For
anything larger than a fix, open an issue first so the direction can be
agreed before the work is done.

To report a security problem, see [SECURITY.md](SECURITY.md); please do not
open a public issue for it.

## The rules

[AGENTS.md](AGENTS.md) holds the rules for a change, whether a person or
an agent writes it, and [docs/CODE-STANDARDS.md](docs/CODE-STANDARDS.md)
the reason for each. The ones that matter most:

- **One purpose per change.** A change that moves or restructures code
  changes no behaviour. A change that adds behaviour moves nothing.
- **Small files, short functions.** A source file stays under 500 lines of
  code and a function under 100. `just source-check` holds both.
- **Use the design tokens** in screens: no literal sizes or colours.
- **Comments say why**, not what, and carry no history.

## What must not change

- A migration that is in `main` is never edited. A change to the database
  is a new file beside the others.
- The labels in `server/src/crypto.rs` (`minus.*.v1`) never change: stored
  data is sealed under them.
- `schema/schema.graphql` is frozen. Every released app speaks it, so a
  change to it is discussed in an issue first.

## Checks

Run what applies before opening a pull request, and say in it what you ran:

```sh
just ci-rust     # a change to server/ or schema/. Run inside `nix develop`.
just ci-swift    # a change to core/, ios/, swift/ or schema/. Needs Docker.
```

`just ci-swift` tests the apps' logic and only parses the screens. The
screens (`ios/Sources/MinusEmailIOSUI`) are compiled by CI's macOS jobs and
nowhere else, so say so in the pull request when a change touches them, and
say on which devices you tried it if you could.

## Pull requests

- Branch from the newest `main`.
- Keep a pull request a draft until the checks pass here; a draft runs no
  CI.
- Describe what changes for a person using the app or running the server,
  and how you checked it.

## Building with your own accounts

A build of the app that signs in to Google needs a Google OAuth client of
your own, and a server needs its own too. The README's "Building" section
and [docs/self-hosting.md](docs/self-hosting.md) say how. Never put a
secret, a key or real mail in an issue, a pull request or the repository.

## Licence

Minus is under the [MIT licence](LICENSE). What you contribute is offered
under the same.
