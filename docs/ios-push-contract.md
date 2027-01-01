# iPhone push contract (client side)

What a push to the app carries, and what the app does with it.
[notifications.md](./notifications.md) describes the path from Gmail to the
device.

## Registration

- The app registers with Apple and gets a device token.
- For an account on a server, the app asks the relay for a key for its
  device and hands the token, that key and its alert key (see "Sealed
  alerts") to the server with `registerDevice`, at sign-in and whenever the
  token changes. `unregisterDevice` ends it at sign-out.
- For an account the device reads itself, the app registers with the relay
  alone.

## Payload

All notifications carry a top-level `minus` dictionary. The `aps` dictionary
is standard APNs and is not interpreted by the app.

```json
{
  "aps": { "alert": { "title": "Maya Chen", "body": "Launch review: Tuesday 10:00" }, "sound": "default" },
  "minus": { "event": "thread", "threadId": "thread_01H..." }
}
```

| `minus.event` | Extra keys | Client behavior |
|---|---|---|
| `thread` | `threadId` (required) | Delta sync, then push the thread reader for that id. |
| `mailbox` | none | Delta sync; the open list updates in place. |
| `outbox` | `queueId` (optional) | Refresh the scheduled/retract state in the Scheduled list. |

Rules:

- Missing or empty `threadId` on a `thread` event drops the notification. The
  app never guesses an id.
- An unknown `event` is ignored, not treated as an error. A plain `aps`-only
  notification still shows and still triggers a refresh when tapped.
- The app measures the time from a notification's arrival to the new mail
  being in the open list, against a limit of 1.5 s (`LatencyRecorder`;
  shown under Settings, Latency).
- Foreground delivery refreshes quietly and shows the banner; it does not
  interrupt the reader.

## Sealed alerts (through the relay)

A server that reaches the app through the relay cannot let the relay read
an alert. The device makes a key pair, keeps the private half in a Keychain
group it shares with its notification extension (`AlertKeychain`), and
gives the public half to its server as `registerDevice`'s `alertKey`. The
alert then arrives as:

```json
{
  "aps": { "alert": { "title": "New mail" }, "sound": "default", "mutable-content": 1, "content-available": 1, "badge": 3 },
  "minus": { "event": "mailbox" },
  "sealed": "<base64url>"
}
```

The extension opens `sealed` (`AlertSeal`), which holds `title`, `body`,
`senderName`, `senderEmail`, `threadId`, `messageId`, `accountId`,
`cursor` and `eventAt`. It puts the title and body in the alert, copies the
rest beside `aps`, and removes `sealed` and `minus`: what the app is handed
is an ordinary alert, and a tap opens
the thread. An alert that does not open stays "New mail" and is a `mailbox`
event: a tap opens the app and refreshes.
