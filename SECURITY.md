# Security

Minus handles people's mail. A report of a weakness is welcome and is
answered.

## Reporting a problem

Please do not open a public issue for a security problem.

- Use GitHub's private report: on
  [github.com/hjkl-io/minus](https://github.com/hjkl-io/minus), **Security →
  Report a vulnerability**.
- Or write to [beta@minus.email](mailto:beta@minus.email) with "Security" in
  the subject.

Say what you found, how to reproduce it, and which part it concerns (the
app, `minus-sync`, or the relay). Leave out other people's mail and
credentials: a description is enough.

You will get an answer within a few days. We will tell you what we found,
fix what is confirmed, and name you in the fix's notes if you wish.

## What counts

- Anything that lets one account read or change another's mail, calendar
  or settings.
- Anything that exposes stored mail, sign-in tokens or keys: in the
  server's database, in logs, on the device outside the Keychain, or to the
  relay.
- A way around the server's sign-in or its limits.
- A way to run code or scripts through a message's content.

The relay has its own repository,
[minus-push-relay](https://github.com/hjkl-io/minus-push-relay); a report
about it is welcome through either.

## What is by design

- A `minus-sync` server holds the Google sign-in of its accounts and can
  fetch their mail. Encryption at rest protects a leaked database or backup,
  not against whoever holds the master key.
  [docs/at-rest-encryption.md](docs/at-rest-encryption.md) lists what is
  sealed and what stays readable.
- The Google OAuth client ID in the app is public, as it is in every
  installed app.

## Versions

Fixes go into `main` and the next build of the apps. Older builds are not
patched.
