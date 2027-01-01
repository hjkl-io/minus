# Notifications

Only a push can wake a closed app and put an alert on a locked screen, so a
server has to reach Apple's push service. Apple accepts a push for an app only
from whoever holds that app's key, and a server someone runs for themselves
does not hold it. So the server never speaks to Apple: it asks the
notification relay, which does.

## Flow

```
Gmail announces mail            POST /webhooks/gmail, or the poll
  -> the changes are fetched    sync
  -> the stored mail is updated
  -> open apps are told         GraphQL subscriptions
  -> the relay is asked         push::NotificationService
       silent push              wakes the app
       alert                    sealed for the device
```

- One silent push per device for each change. The app wakes and asks its
  server what is new.
- One alert per new unread message from someone else, at most five for one
  change. A later alert for the same thread replaces the earlier one.
- The alert's text (subject, sender, the first words) is sealed with a key
  the device made and gave the server when it registered. The relay and
  Apple carry it and cannot read it. The name under which alerts for a thread
  replace each other is a hash, so neither sees which thread it is.
- A device that gave no key gets the silent push only, and says what is new
  itself once it has asked.
- When the relay answers that it no longer knows a device, the server forgets
  the device. The app registers again at its next start.

## Setting

| Name | Purpose |
|---|---|
| `PUSH_RELAY_URL` | The relay to ask. Without it the server runs and tells no device of mail. |

The published app listens to the relay its build names, so a server that
wants to reach the published app names the same one.

## How long it takes

The aim is under five seconds, for 95 of 100 alerts, from Gmail's
announcement to the alert on the device with the app closed.

1. **The server's share**: from the announcement to the relay's answer. Every
   attempt is stored in `push_deliveries`. The numbers can be read at any
   time:

   ```graphql
   query { pushDeliveryStats(windowSeconds: 3600) {
     total accepted failed unregistered
     p50Milliseconds p95Milliseconds lastSentAt
   } }
   ```

   Only alerts are counted; a silent push has nothing a person waits for.
2. **The device's share**: the sealed alert carries the time of the
   announcement, and the app measures from it to the moment the alert is
   shown. Settings > Latency shows both.

## What leaves the server

A body never does. An alert's subject, sender and first words leave sealed,
readable only on the device they are for. The relay learns that a device
has news and the number for its icon, and nothing else.
