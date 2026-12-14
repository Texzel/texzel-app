# BLE sync protocol

The firmware's custom services keep the Omi base UUID `19b100xx-e8f2-537e-4f6c-d104768a1214`, and the device still advertises the name `Omi` plus the Settings service (`0010`). The app matches on either. Neither changed with the Texzel name: they are what already-paired devices and installed apps recognise. Services marked (bonded) require a bonded/encrypted connection. There is no live audio-stream service in Texzel's firmware. Audio goes Mic → SD → storage-sync, never a BLE stream.

Handle stability matters here: Settings is registered early (third, behind only the button and haptic services), so a new characteristic on it shifts every later service's handles and costs a re-pair. New attributes belong on the last-registered service, which is why `0080` exists and why the unused Button service is kept rather than removed.

| Service | UUID suffix | Purpose |
|---------|-------------|---------|
| Settings (bonded) | `0010` / `0011` to `0016` | `0011` LED dim ratio, `0012` mic gain, `0013` AAD/VAD threshold, `0014` Priority Recording safety cap (u16 LE minutes, `0` = none), `0015` 6-byte gesture→action map, `0016` 6-byte gesture→haptic map |
| Features | `0020` / `0021` / `0022` | `0021` capability bitfield (the app hides UI the firmware can't honour: `recordToggle` gates the single-button option, `diagLog` the event-log toggle, `ledService` the two LED switches); `0022` codec ID |
| Time sync (bonded) | `0030` / `0031` / `0032` | `0031` write epoch (u32 LE); `0032` read it back |
| Battery detail | `0050` / `0051` | Notify 1 byte: uint8 charging 0/1 |
| Diagnostics | `0060` / `0061` / `0062` / `0063` / `0064` | `0061` reset cause + previous-session duration (8 B). `0062` 100 B of append-only u32 counters (SD/codec/BLE drops, marker-write drops, stack high-water marks, mic liveness, capture duty cycle, advertising mode, and the boot's device session id). `0063`/`0064` drain and gate the configuration/capability-gated event log; current production enables `CONFIG_OMI_DIAG_LOG=y`, with a separate runtime toggle. |
| Mute (bonded) | `0070` / `0071` | Read/Write/Notify 9 B: `[muted][since_utc_s LE][since_uptime_ms LE]` |
| LED (bonded) | `0080` / `0081` / `0082` | `0081` connected-LED indicator on/off (default on); `0082` boot value of the LED master gate (default off). Registered last, so adding to it moves no existing handle |
| Storage (bonded) | `30295780-…` | File list + read/delete, and the device-control commands below |
| Button | `23ba7924-…` / `23ba7925-…` | Registered but unused in both directions: the firmware notifies no tap events and the app never reads or subscribes. Button state reaches the app as inline markers in the audio stream instead, which is what a recorder built to run disconnected needs. Kept because it registers early, so removing it would shift every later handle and cost a re-pair |

The accelerometer service is compiled out (`CONFIG_OMI_ENABLE_ACCELEROMETER=n`); the IMU chip itself stays powered in low-power mode purely for its clock counter, which is what lets uptime bridge a restart.

**Storage commands** (write to `storageDataStreamCharacteristicUuid`):

| Command | Byte | Payload |
|---------|------|---------|
| STOP_SYNC | `0x03` | none |
| LIST_FILES | `0x10` | none (up to 150 entries; the segment currently being written is **not** listed) |
| READ_FILE | `0x11` | `[cmd, fileNum, offset_4B LE, timestamp_4B LE]` |
| DELETE_FILE | `0x12` | `[cmd, fileNum, timestamp_4B LE]` |
| ROTATE | `0x13` | none |
| CLEAR_STORAGE | `0x14` | none |
| UNPAIR | `0x15` | none (firmware calls `bt_unpair()` and drops the link) |
| REBOOT | `0x16` | none (ACKs, closes the SD log cleanly, then cold-reboots) |
| POWER_OFF | `0x17` | none (ACKs, then ship mode; wakes on button or charger) |
| *(retired)* | `0x18` | Was ARM_POST_DFU_UNPAIR. Answers `INVALID_COMMAND`; the opcode is not reused, because older app builds still emit it |
| KEEP_ALIVE | `0x32` | none (resets the firmware's 60 s idle-disconnect timer) |

File indices are cache positions (0-based, rebuilt after every LIST and every delete). Supplying the timestamp in READ and DELETE lets the firmware re-locate the file by timestamp if the index shifted.

**Post-DFU bond reset is requested regardless of version changes.** The device arms a next-boot wipe from `DFU_PENDING`; on flash success the app stops native reconnect, requests phone-side bond removal, and waits for a new advertising sighting before attempting to reconnect. Bond clearing can fail if firmware cannot persist its wipe flag or Android rejects the removal request. A successful flash therefore does not guarantee successful re-pairing: accept the phone's pairing prompt if shown, or use the success screen's search/manual-pairing options. The device's single occupied key slot can refuse a fresh pairing, so this reset policy also applies to same-version reflashes.
