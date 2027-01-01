# Releasing

Two things are released from this repository: the apps, to TestFlight, and
the server, to its host. Both are workflows started by hand, and both run
only from `main`. Secret values live in the repository's secrets, never in
the repository.

This page is for whoever publishes a build of their own. To run the
server for yourself without publishing an app, read
[self-hosting.md](./self-hosting.md) instead.

## The apps

The **testflight** workflow (`.github/workflows/testflight.yml`) archives
and uploads the iPhone and iPad app in one job and the Mac app in another:

```sh
gh workflow run testflight --ref main -f platforms=both   # or iphone, or mac
```

What it needs, once:

1. An App ID and an app in App Store Connect for the bundle identifier in
   `ios/App/project.yml`, with the macOS platform added to the same app. A
   build of your own needs its own bundle identifier, and its own relay
   address in the two `Info.plist` files.
2. An App Store Connect API key with the Admin role, which signing in the
   cloud requires.
3. The secrets `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_PRIVATE_KEY` (the
   contents of the `.p8` file), and the variable `APPLE_TEAM_ID`.
4. The variable `GOOGLE_CLIENT_ID`: an OAuth client of the iOS kind, from
   a Google Cloud project of yours, for the bundle identifier. Without it
   the build signs in through a server only.

How it works:

- `ios/scripts/archive.sh` and `ios/scripts/archive-mac.sh` generate the
  Xcode project with XcodeGen and build an archive with no Apple account.
  CI runs the same scripts, so an archive that breaks is found before a
  release.
- The export step signs with the API key and uploads. Apple creates the
  App IDs and profiles of the extensions (notifications, widgets) itself.
- The build number is the workflow's run number, so it rises by one each
  time. Start a new run instead of re-running an old one, which would
  reuse its number. In a repository whose run numbers start again from 1,
  raise the version in the `Info.plist` files first: App Store Connect
  wants the build number to rise within a version.

A new build reaches internal testers by itself. External testers get it
when the build is added to their group in App Store Connect.

## The server

The **deploy-server** workflow deploys `server/` to fly.io with the secret
`FLY_API_TOKEN` (`fly tokens create deploy -a <app>`):

```sh
gh workflow run deploy-server --ref main
```

Migrations run when the server starts. [infra/fly](../infra/fly/README.md)
and [infra/postgres](../infra/postgres/README.md) describe the app and its
database.

## The server's image

The **image** workflow publishes the container image the self-hosting kit
runs. A tag like `v0.3.0` publishes that version and moves `latest`. Each
name holds two images, one for Intel machines (`amd64`) and one for ARM
(`arm64`: a Mac with Apple silicon, a Raspberry Pi, an ARM server), and
Docker pulls the one for the machine it runs on.
