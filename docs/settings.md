# Settings reference

## Recording Settings

| Setting | Pref key | Default | Notes |
|---------|----------|---------|-------|
| Time format | `timeFormat` | automatic | Automatic follows your Texzel server, or the phone when no server is connected. You can also choose 24 hour (14:30) or 12 hour (2:30 PM). |
| VAD enabled (Ambient mode) | `auto_vadEnabled` | false | On = run Silero; off (default) = AAD, split on firmware timestamps only. Enabling prompts a one-time battery warning. |
| Speech sensitivity | `vadSpeechThreshold` | 0.5 | Silero cutoff (0 to 1). Lower = more sensitive. |
| Silence to split | `vadSplitSeconds` | 120 s | Silence duration triggering a new recording |
| Min length | `filterMinDurationSeconds` | 0 s | Recordings shorter than this are discarded |
| Max length | `auto_` / `manual_vadMaxConversationMinutes` | 0 (off) | Hard cap; forces a split even without silence. `0` = no cap. Persisted per mode; mirrored into the legacy `vadMaxConversationMinutes` key the processor reads. |
| AAD threshold | `autoVadThreshold` | 250 | Firmware audio-activity gate; mode-specific overrides persisted separately |
| Recording mode | `manualMode` | true | Session is the default. The app pushes this mode's button config and VAD threshold on connect and on every switch |

## App Settings

| Setting | Pref key | Default | Notes |
|---------|----------|---------|-------|
| Recording format | `audioSaveFormat` | wav | Output container: `wav` (PCM, default) or `m4a`. A legacy `ogg` value is coerced to `wav` |
| Recording Retention | `keepRecordingsDays` | -1 | -1 = forever, 0 = delete immediately after upload |
| Background sync interval | `backgroundSyncIntervalMinutes` | 30 | How often a background sync becomes due, measured from the last *completed* sync (a manual one counts). `-1` = Manual Only: no schedule, no exact alarm, and the foreground service falls back to connection-only |
| Show recording mode | `showRecordingMode` | true | Label recordings `Session` / `Ambient/VAD` / `Ambient/AAD` instead of a bare `VAD`/`AAD` |
| Single recording button | `combineRecordButton` | false | Swap the split Record Start/Stop picker options for one Record Toggle; flipping it normalizes both mode mappings |
| Debug menu | `showDebugMenu` | false | Shows Debug Tools in More |
