# Button mapping

Most tap gestures are remappable from **Device Settings → Button Configuration**. Each of six gestures can be assigned one of seven actions and its own vibration pattern; both are written to the device live over encrypted characteristics and persisted in the firmware's flash, so they survive reboots and reconnects.

## Actions

| # | Action | Effect |
|---|--------|--------|
| 0 | None | No-op |
| 1 | Mute | Toggle mic mute. Solid red LED, mic paused (ignored by the firmware in Session mode) |
| 2 | Marker | White-flash + timestamped bookmark written inline into the audio stream. In Ambient mode it also forces ~60 s of capture from the tap; in Session standby there is nothing to bookmark, so nothing is written |
| 3 | Toggle LED | Toggle the LED master gate for this session (the persisted boot default is unchanged) |
| 4 | Record Start | Session: green-flash, start a recording. Ambient: open a Priority Recording |
| 5 | Record Stop | Red-flash, stop the recording and emit a `0xFFFFFFFC` session-end marker |
| 6 | Record Toggle | Stop if anything is recording, else start. This is the "Single recording button" option. Requires firmware advertising the `recordToggle` capability bit |

## Gestures & default mapping

The firmware holds one active mapping; the app owns one per mode and pushes the active one on connect and on every mode switch.

| Gesture | Session default | Ambient default |
|---------|----------------|-------------------|
| Single tap | None | None |
| Single tap + hold (1 s) | Marker | Record Start |
| Double tap | Record Start | Marker |
| Double tap + hold (1 s) | Toggle LED | Mute |
| Triple tap | Record Stop | Toggle LED |
| Triple tap + hold (1 s) | None | Record Stop |

The mapping is a 6-byte array (one action index per gesture, in the order above), read and written on the Settings service (`19b10010-…` / char `19b10015-…`); the parallel haptic map (`…0016`, `0` off, `1` single, `2` double, `3` triple buzz) sits beside it. Both require a bonded/encrypted connection, and the firmware validates every value before applying it. These moved here from the retired `23ba7926-…` service in app 0.26.x. The byte layouts are unchanged, but the move required a re-pair. The settings page only allows edits while the Omi is connected, and a change that can't reach the device is reverted so the UI always mirrors what's actually on the firmware.

## Reserved gestures (not remappable)

Two long-hold gestures are hardware-enforced and bypass the custom mapping:

| Gesture | Action |
|---------|--------|
| 4-tap + hold (3 s) | **Power off**: shuts the device down |
| 5-tap + hold (10 s) | **Unpair**: wipes all BLE bonds (3× red blink + 1 s vibration) |

Over-tapping past 5 is a harmless no-op.
