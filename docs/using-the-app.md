# Using the app

This page shows how to pair the app with a recorder and with your server, how to use each part of the app, and what it does when something goes wrong.

## The five tabs

| Tab | What is in it |
|---|---|
| Home | What needs you, and the latest recordings |
| Recordings | Every recording by day, on the phone and on the server |
| Chats | Questions about your recordings, and the answers |
| Tasks | Open tasks, tasks to review and finished tasks |
| More | The recorder, the server, memo, watch folders, meetings, connectors, updates and help |

Chats, Tasks and the search button appear when a server is connected.

The recorder at the top of a page shows its battery. Tap it for the recorder page, with Sync, Mute and Device settings. 

## Pair with a recorder

Open Home and tap Connect a recorder. Switch the recorder on and pick it from the list. You do not need a server to do this. Without a server, the app can still sync, play, export and copy recordings to a folder.

The app works with recorders that run Texzel firmware. A recorder that still runs the stock Omi firmware is shown as incompatible. The app never sends it a command.

In More, the Recorders page shows what the phone holds and sees: the battery, the free space, the firmware, and whether a recorder is in range. Choose Pair a recorder to add one.

A recorder talks to one phone at a time. The server keeps an order of phones for each recorder. A phone that ranks higher takes the recorder over when it hears it at minus 75 dBm or stronger for 10 seconds. Connect here puts this phone first at once.

## Pair with your server

1. In your server's web app, open Devices, then Relays, then Add a phone. It shows a QR code and an 8 character code. The code works one time and ends after 10 minutes.
2. Scan the QR code with the phone camera. The app opens the Phone relay page with the address and the code filled in.
3. Tap Pair this phone.

The pairing link holds two certificate key pins. The app sends nothing to a server whose key matches neither pin.

## Recordings

The Recordings page lists recordings by day. You can:

* Play a recording.
* Crop it to a saved copy.
* Export it through the share sheet.
* Mark a moment with a button gesture on the recorder.
* Recover audio that processing dropped, within 48 hours.

A recorder keeps its audio on its own storage. When the phone is near, the app reads the audio over Bluetooth and turns it into dated recordings. It remembers the byte offset of each file, so a transfer that stops goes on where it stopped. The recorder deletes its copy only after every byte has arrived.

## Recording modes

In Session mode, you start and stop recording with the button. In Ambient mode, the recorder records hands free and splits the recording at pauses. [Recording modes](recording-modes.md) has the details. [Button gestures](button-mapping.md) and [lights](led-states.md) show what each press and colour means.

## Device Settings

Device Settings sets the LED, the microphone gain, the activity sensitivity and the button actions of a connected recorder. You can also install a firmware `.zip` over Bluetooth there.

## Memo

The Memo button is on Home and on Recordings. In More, under Memo, you choose how it works:

* Tap to talk: tap, speak, tap.
* Push to talk: hold the button while you speak.

A memo is 60 seconds at most. It waits on the phone, encrypted with AES-256-GCM, until the server confirms it.

## Meetings

When you start a meeting on the server, the phone can be one of its inputs. The app shows a reminder first. It records the microphone, or the sound that the phone plays, only after you tap Record.

## Watch folders

Watch folders send each audio file that lands in a folder you choose. Android checks the folders:

* every 30 minutes,
* when the phone charges,
* when you open the app,
* within seconds while the app is open.

The app takes a file 10 seconds after it stops changing. The originals stay in place.

## Your server

Chats, Tasks and search read from the server. A recording has four tabs: Summary, Transcript, Translation and Ask. Tap a transcript line to play from it. Press and hold a line to mark it.

## Saving and sending elsewhere

Each destination has its own queue. The destinations are Save to Folder, HeyPocket, Omi Cloud (unofficial) and your Texzel server. A destination sends a recording only after you turned it on and approved that recording. You approve it by tapping Upload or Save, or by turning on its automatic option. HeyPocket and Omi Cloud are off until you set them up. [Saving and sending elsewhere](connectors.md) has the details.

## Updates

The app checks a signed list of releases. It offers an update only when the list and the APK pass the checks. Android asks you before it installs. [Updates](../app/docs/update-app.md) explains the checks.

## Settings

[Settings](settings.md) lists every setting and its default.

## When something fails

* If the server is not reachable, recordings and memos stay on the phone. The app tries again after 2, 5, 10 and 30 seconds, then every 60 seconds. It also tries at once when the network changes.
* While the server is not reachable, Home and Recordings show the last recordings the app received from it, under the line "Offline. Last updated 14:05". The phone keeps only the title, time, length, state and kind of the newest 50, encrypted. It never keeps texts, tasks or chats. Disconnecting the server, a new server address or a refused token removes the list.
* If the server refuses a recording (401, 409, 415 or 422), that recording stops. Its audio stays on the phone until you send it again.
* If the server key matches no pin, the app sends nothing and says "This server's certificate changed. Pair again."

## Limits

* The app accepts `https://` addresses only. A debug build also accepts `http://` to the phone's own loopback address.
* Android does not let apps record the call audio of other apps. The microphone hears a meeting only when it runs on another device or in the room.
* The app runs on Android 8.0 or newer. There is no iOS app.
* The data of the app is excluded from Android cloud backup.
* Memos, meetings, watch folders and server review need a paired Texzel server.
