# Sharing and connectors

| Destination | Leaves the phone? | What it receives |
|---|---|---|
| Save to Folder | Depends on the selected document provider (local, SD or network-backed) | The finished audio file |
| HeyPocket | Yes | The finished audio file, its start time and duration |
| Omi Cloud | Yes | The recording's Opus frames, in 3-minute chunks |
| Texzel server | Yes, over HTTPS | The recording's Opus frames as numbered Ogg Opus pieces. The recording counts as delivered only when the server answers the close call with `complete: true` |

Every destination is off by default and configured in Settings, Connectors.
Normal builds support manual upload/save, selection export, retries and local retention.
Configure and enable HeyPocket or Omi Cloud to upload recordings, or choose a folder
to save copies. Enabling a destination does not send recordings by itself. Manual
network uploads can use cellular.

**Omi Cloud is unofficial; it may stop working without notice.** Recordings without
the processing-time Opus sidecar cannot be uploaded.

Each destination has its own sequential queue; destinations send concurrently.
A document provider chosen for Save to Folder may itself use a network. Passthrough
deletes local audio only after all available enabled destinations confirm delivery
and never authorizes sending by itself.

There is no paid version. Every feature works for everyone, in every build, and
`app/test/unit/integrations/no_pro_gating_test.dart` checks it.

Under the hood each destination is a **connector**, and a connector can only send a
recording it holds a grant for. Grants come from one place, the sharing policy: your tap
is a grant for that recording and that destination.
A connector is shown one normalized recording at a time, never the library, and nothing
of how the audio was captured or synced. A third mode, a review queue where each
recording waits for approval, exists in the sharing policy but has no screen yet.

Automatic sending has rules for each destination, Wi-Fi conditions, archive backfill
and Omi Cloud Auto-Upload. AutomationPolicy checks the rules above connector
transport. SharingPolicy authorizes each recording, and queued work rechecks its
grant.

Credentials (the HeyPocket API key, Omi Cloud tokens) live in Android's encrypted secure
storage, never in plain preferences.
