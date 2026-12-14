# Record meetings with the phone

The phone is a capture source for meetings. The server owns the meeting. The phone records only when the server tells it to. The protocol is in `docs/capture.md` of the Texzel server.

## What you see

Open the Texzel server page: tap the server icon at the top of the Recordings screen (it shows once the phone is connected to a server), then tap More. The Meetings section has four parts.

| Part | What it does |
|---|---|
| Call audio through Shizuku | You turn it on yourself. It is off until you do. A line under it tells you what Shizuku does now. |
| Media only | Records what the phone plays, not calls. Android asks you each time. On by default. |
| Reminder shown before a meeting records | The text of the meeting rules on your server. The phone shows this text before it records. |
| Import recordings that meeting apps save | A short guide. It helps you pick the folder where a meeting app saves its recordings. |

The Meetings section is only on Android phones.

## How a meeting starts on the phone

1. You start a meeting on the server and tick the inputs of the phone in the picker.
2. The phone shows the reminder. Open the app if it is closed. The phone waits 50 seconds for your answer.
3. You tap Record. The phone records. You tap Do not record, and the server shows that the phone refused.
4. Android shows a notice that the app records. It stays until the meeting ends.
5. You stop the meeting on the server. The phone sends what is left and closes each recording.

A start command that is older than 60 seconds is dropped. The phone does not record a meeting that you did not answer in time.

## The three inputs and their order

The phone tries the inputs in this order. It uses the next one when an input is not available or when an app blocks it.

1. Call audio through Shizuku. You turn it on yourself. It needs Android 14 or later and Shizuku running.
2. Media only. It uses Android's own prompt each time.
3. The microphone only.

When the phone uses another input, the track says so in plain words. The server shows the note in the meeting. For example: "Android does not let apps record call audio. Using the microphone."

### What Android does not allow

Android does not let apps record the call audio of other apps. The microphone only works when the meeting runs on another device or in the room. A meeting app on the same phone holds the microphone, and then Android gives this app silence. The app says this in the Meetings section.

The phone watches for silence. An input that gives only exact zeros for its first 5 seconds is dropped, and the phone moves to the next input. When the last input (the microphone) gives silence, the track keeps recording and says that another app may hold the microphone.

### Microphones that you plug in

The phone tells the server again when you plug in or remove a wired, USB or Bluetooth microphone. The picker follows. A microphone that you unplugged stays in the list as not present.

### Call audio through Shizuku

Shizuku is a separate app that lends the shell user's rights to other apps. The phone uses only the public Shizuku API (Apache-2.0). The phone does not copy any call recorder.

To use it:

1. Install Shizuku and start it. After each restart of the phone, start it again.
2. In the Meetings section, turn on Call audio through Shizuku. Shizuku asks you to allow the app.
3. Use Android 14 or later.

The far side of the call comes from an audio policy mix of the playback of voice communication. Your own voice comes from a microphone capture with the voice communication source. Both run as the shell user, in a small service that Shizuku starts.

**This part is not checked on a real phone.** It was written from Android's documented APIs and it builds. It was not run with Shizuku on a real phone, because the build machine has none. The parts that only a real phone can show are:

* The fake app context for the shell user. An audio recorder needs a package name that Android knows.
* The format of the mix that the audio policy of the phone accepts.
* Whether the calling app allows its voice stream to be captured.

Every failure in this path ends in a plain note, and the phone falls back to media only or to the microphone. A failure here never stops the meeting. Please check this on a real phone and tell us what you see.

### Media only

Android asks you each time, with its own prompt. The phone records the sound of media, games and apps that do not name a use. Meeting apps and calls are not in it. An app can also keep its sound out of this capture. When it does, the phone gets silence and moves to the microphone.

## Meeting apps that save recordings

Some meeting apps save a recording on the phone. Texzel can import it. Use the guide in the Meetings section:

1. Open your meeting app. Turn on its option to save recordings on this phone.
2. Find the folder where the app saves them. The settings or the help page of the app name this folder.
3. Choose that folder in the guide.

The guide uses the Watch folders of Texzel. It is the same code and the same rules as the Watch folders page.

## How the recordings are sent

One track is one input of the phone, as one mono Opus recording. The phone cuts it into pieces of 5 seconds and sends them with the ordinary resumable upload. It uses the recording ids of the start command.

* Every piece waits on the phone as cipher text (AES-256-GCM) until the server confirms the whole recording. This is the sealed queue of the memos. The meeting tracks have their own folder in it.
* When the server cannot be reached, the pieces wait. They are sent when the network comes back.
* When the app stops in the middle of a meeting, the next start closes each track with the pieces that it has.
* The close says `capture_mode: meeting`. The server lines up the tracks by the time of the first piece.
* All calls use the token of the pairing and the pinned TLS key check. The relay id of the phone goes in the `X-Relay` header.

## What the phone tells the server

| Call | When |
|---|---|
| `PUT /api/v1/capture/relays/{id}/inputs` | When the command stream connects, and when a microphone is plugged in or removed. |
| `GET /api/v1/capture/stream?relay={id}` | Always open while the phone is paired. The server ends it every 5 minutes, and the phone connects again. A broken stream is tried again after 2, 5, 10 and 30 seconds, then every 60 seconds. |
| `POST /api/v1/capture/state` | When the state changes, and every 5 seconds while the phone records. It carries the level of each track in whole dB. |

A repeat of a command does no harm. A second start for the same part of a meeting only sends the state again. A start after the stop for the same part is ignored.

## For builders

| File | What it holds |
|---|---|
| `lib/integrations/texzel/capture/capture_messages.dart` | The four capture messages. They read and write the shared fixtures byte for byte, and refuse an unknown field. |
| `lib/integrations/texzel/capture/capture_source_service.dart` | The command stream, the commands, the tracks, the fall back and the state reports. |
| `lib/integrations/texzel/capture/capture_input.dart` | The order of the inputs, the framing, the level and the silence check. |
| `lib/integrations/texzel/capture/capture_native.dart` | The inputs of the phone over the Kotlin layer, and the plain words of each reason. |
| `lib/integrations/texzel/capture/capture_host.dart` | The wiring for the life of the process. |
| `lib/integrations/texzel/memo_lane.dart` | The sealed queue. A capture can now be a meeting track, and several captures run at once. |
| `android/.../CaptureChannel.kt` | The microphone, media only and the event channel. |
| `android/.../CaptureForegroundService.kt` | The foreground service and the media projection. |
| `android/.../ShizukuCall.kt`, `CallCaptureUserService.kt` and the two `.aidl` files | Call audio through Shizuku. Not checked on a real phone. |

## Tests

Run the unit tests with `bash test.sh`. They do not open a microphone. A tone that the tests make in code stands in for the audio.

| Test | What it proves |
|---|---|
| `capture_messages_test.dart` | Every valid fixture is read and written back byte for byte. Every invalid fixture is refused. |
| `capture_input_test.dart` | The order of the inputs, the reasons, the framing, the level and the silence check. |
| `capture_source_service_test.dart` | The stream, the commands, the fall back, the reports and the sealed queue, against a server that speaks the capture calls. |
| `meetings_section_test.dart` | The Meetings section and the guide. |

The emulator test is `integration_test/capture_device_test.dart`. It runs on an Android emulator with the app installed (`adb install -g`). It uses the microphone of the emulator, which is virtual, and it proves the Kotlin layer, the foreground service, the real Opus encoder and the upload. It cannot prove the media prompt, Bluetooth microphones or Shizuku.

## What is not checked

* Call audio through Shizuku on a real phone.
* The media only prompt on a real phone with a meeting app.
* Bluetooth microphones.
* The reminder when the app is closed. The phone says "Open the app and try again". It does not wake the app.
