# Sealed audio in the phone app

This page says what the app does for sealed audio, which server calls it makes, and what it assumes. The format is in `texzel-fw/docs/sec10-protocol.md`. The server's own contract is `docs/sec10-server-api.md` in the server repo. The app follows it.

## 1. What the app does

1. **The phone key (Kv).** The phone makes one P-256 key pair. On Android 12 and later it lives in the Android key store, made for key agreement and signing, in the secure hardware where the phone has it (StrongBox first). The private half never leaves the key store. On Android 8 to 11 the key store can not do key agreement, so the pair is made in software and the private half is kept only as a ciphertext under an AES key in the key store. Code: `PhoneKeyChannel.kt`, `phone_signer.dart`.
2. **Enrollment (two steps, then the phone key).** After the bond in the pairing window the app runs: `enroll hello` (the recorder's key Kd), then `PUT .../security` (step 1: the server keeps Kd and answers with its key Ks), then `enroll set` with Ks and Kv, then `POST .../security/confirm` with the `kid` the recorder answered (step 2), then `PUT .../security/viewer` with Kv. The server never signs for a recorder that has not confirmed. Code: `Sec10Service.enroll`.
3. **Preview.** The app opens the viewer wrap of a segment header to get `Kseg`, then decrypts each block with AES-128-GCM. It checks the GCM tag, the block order and the packet lengths. It never checks a MAC, because it has no `Kmac`. A bad tag, a gap, a block after the final block or a record that is cut short refuses the whole segment. A segment with no final block (power was lost) opens, and says it is not complete. Code: `sec10_codec.dart`, `SealedPreview`.
4. **Playback.** Page "Sealed audio" (`SealedPlayerPage`, opened with "Play sealed audio" on a recorder this phone enrolled on). Stored: plays the last sealed segments (at most 20, in memory only) this phone read from the recorder. Live preview: plays each sealed segment as the phone reads it. Each segment is opened whole in memory and turned into an Ogg Opus file for the player (`JustSealedAudio`, one file after the other). A refused segment plays nothing and shows one line: "This audio was changed, so it was not played." (or "This phone can not open this audio." when the segment is for another phone or recorder). In live preview a refused segment is skipped and the next one plays. Code: `sealed_playback.dart`, `sealed_player_page.dart`.
5. **No forging.** The phone code has no function that seals or makes a MAC. A test reads the source and fails if one appears. The viewer wrap holds 16 bytes (`Kseg`), so the phone can not learn `Kmac`.
6. **Forwarding.** A sealed segment is sent to the server as the recorder stored it: the same bytes, the SHA-256 of those bytes in `X-Content-SHA256`, `X-Sealed: 1`, `X-Device` and `X-Segments`. The phone does not open it, re-encrypt it or cut it. A `422` or `409` is a refusal, not an error to retry. Code: `RelayUploader.pieceOf`.
7. **Signed commands.** The phone signs only `read_segment` and `forget_phone`, with `kid` `v`. The envelope has no `iat` and `exp` (the firmware vectors write it that way), and the preimage signs them as 0. The counter is per recorder, and it is saved to storage before the command is written. A command the viewer key may not sign throws. Code: `PhoneSigner`.
8. **Commands the server signs.** An enrolled recorder runs `capture`, `confirm`, `set_order`, `handover` and others only when the server key signed them. The relay writes the `wire` text of a reply `command` (`cmd: "signed"`) and of an `order` entry exactly as given (`BleLink.writeWire`: no parsing, no new spaces). It drops the entry when the recorder is gone. On a recorder where the server signs (this phone enrolled on it, or its capability says `enrolled`) the phone does not write its own `set_order` or `confirm`. A signed `handover` lets the recorder go, like a plain one.
9. **Forget this phone.** A confirm page. In range, the phone sends a signed `forget_phone` and waits for `ack`, then tells the server (`DELETE .../security/viewer`) so it stops sealing to the key. Out of range, it asks the server, and the holding relay delivers the signed command. After either, the phone forgets the recorder, and deletes its key when no recorder is left. Code: `ForgetPhonePage`, `Sec10Service.forget`.
10. **Status line.** The Recorders page shows "Audio sealed on the recorder" when the capability says `sealed: true`, or when this phone enrolled on it. Else it shows "Standard protection".

## 2. Server calls

All server calls are in `Sec10ServerClient`, except the signed texts the relay reads from its report reply. The routes are the owner's, so the app's API token must be an owner token.

| Step | Call | Used for |
|---|---|---|
| 1 | `PUT /api/v1/devices/{id}/security` with `{"pub": Kd}` | The answer holds `server.pub` (Ks). `409` with `code: kid_changed` means the server holds another Kd (the recorder was erased). The app stops and says so. It sends `"replace": true` only when told the owner erased the recorder. |
| 2 | `POST /api/v1/devices/{id}/security/confirm` with `{"server_kid": kid}` | The recorder accepted Ks. The state becomes `sealed`. |
| 3 | `PUT /api/v1/devices/{id}/security/viewer` with `{"pub": Kv, "relay_id": id}` | Which phone key new segments are sealed to |
| Forget | `DELETE /api/v1/devices/{id}/security/viewer` | The server stops sealing to the phone and queues a signed `forget_phone` |
| Upload | `PUT /api/v1/recordings/{id}/chunks/{n}` with `X-Sealed: 1` | The sealed segment, unchanged (scope `uploads:write`) |
| Report reply | `POST /api/v1/relays/{id}/report` | `commands[].command.wire` and `order[].wire` are written as they are |

## 3. Assumptions to check

* The relay link passes the `enroll` lines as JSON on the command characteristic, and the answers come back on the event characteristic. The `hello` answer is told apart by its `enrolled` key, the `set` answer by `"enroll":"set"`.
* The `set` answer carries `kid` (8 hex characters of the server key id).
* The recorder's capability record may say `enrolled: true` and `sealed: true`. Old records may still carry `protection` and `bootloader`. The app reads them without error and uses neither. If a recorder enrolled by another phone does not say `enrolled`, this phone would still send its own `set_order` or `confirm`, and the recorder would refuse it (the server then sends the signed one).
* After an enrolled recorder is read, the server sends the signed `confirm` after it stores the segment. The phone keeps its to-confirm list until the recorder's `ack`.
* The phone's `PUT .../security/viewer` after `enroll set` makes the server queue a `set_viewer` the recorder already holds. It is harmless.
* In range, "Forget this phone" calls `DELETE .../security/viewer` after the recorder's `ack`. The server may then queue a second `forget_phone`, which the recorder answers again.
* The stored preview holds only what this phone read since it started. Older sealed audio is on the server, not on the phone.

## 4. Not done here

* The Kotlin key store code compiles (section 6) but has not run on a phone. It needs the hardware check below.
* The server's `GET /api/v1/recordings/{id}/protection` label ("sealed", "partly sealed", "not sealed") is not shown in the app.
* Old audio that this phone could open stays open after it is forgotten. The recorder can not take a key back.
* `just_audio` playing an Ogg Opus file from memory is untested on a phone.

## 5. Hardware checks

1. Enroll a recorder on Android 12 or later. Check that `enroll set` answers `ok`, and that the Recorders page says "Audio sealed on the recorder".
2. Record, let the relay read a segment, and check that the server accepts the sealed upload.
3. Open "Play sealed audio". Play stored, then start live preview and record.
4. Do the same on Android 11 or earlier, if a phone is at hand.
5. "Forget this phone" in range and out of range. Check the recorder drops the bond and that new segments carry no viewer wrap.
6. Let the server send a signed `capture` and `handover`. Check the recorder runs them.

## 6. Build check

`flutter build apk --debug --flavor dev` (fvm Flutter 3.35.5) builds `app-dev-debug.apk`, including `PhoneKeyChannel.kt`. The debug build needs no signing file. It needs the Android SDK at `~/Android/Sdk` and a Gradle download on a cold cache (done). Run `./gradlew --stop` in `android/` afterwards.
