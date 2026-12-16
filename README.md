<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/readme-header-dark.png">
    <img alt="Texzel" src="docs/brand/readme-header-light.png" width="420">
  </picture>
</p>

<h1 align="center">The Texzel app for Android</h1>

<p align="center">Collects recordings from your recorder and your phone, and sends them to your own Texzel server.</p>

<p align="center">
  <a href="https://texzel.com">Website</a> &nbsp;&nbsp;
  <a href="docs/using-the-app.md">Using the app</a> &nbsp;&nbsp;
  <a href="docs/building.md">Build</a> &nbsp;&nbsp;
  <a href="https://texzel.com/docs/">Docs</a>
</p>

> [!NOTE]
> There is no public release yet, and the Texzel server is not public yet either. You can build the app from source today.

<table>
<tr>
<td align="center"><img src="docs/img/home-dark.png" width="200" alt="Home: two open tasks, the latest recordings with their time and length, the Memo button and the five tabs"></td>
<td align="center"><img src="docs/img/recording-dark.png" width="200" alt="One recording with its summary, key points and tasks, and tabs for the transcript, translation and questions"></td>
<td align="center"><img src="docs/img/chat-dark.png" width="200" alt="A chat with two questions about a recording and the answers"></td>
<td align="center"><img src="docs/img/tasks-dark.png" width="200" alt="The Tasks tab with four open tasks, their owners and due dates"></td>
</tr>
</table>

## What it does

| | |
|---|---|
| Recorders | Downloads recordings over Bluetooth from a recorder with [Texzel firmware](https://github.com/Texzel/texzel-fw), and carries on after a lost connection |
| Recordings | Lists them by day. Play, crop, export, or save them to a folder. Without a connection you still see the last 50 from your server |
| Memos | Records up to 60 seconds from the phone's microphone |
| Meetings | Records a meeting from the phone when your server asks and you tap Record |
| Watch folders | Sends each new audio file in the folders you choose |
| Chats and tasks | Answers questions about your recordings, and lists the tasks that came out of them |
| Your server | Shows summaries, transcripts and translations, and searches every word |
| Connection | HTTPS only. It sends nothing to a server whose key it does not know |
| Updates | Offered only when they match a signed list. Android asks before it installs |

## Build

You need Flutter 3.41.7, the Android SDK platform 36, JDK 21 and NDK 28.2.13676358. The app runs on Android 8.0 or newer. There is no iOS app.

```
cd app
flutter build apk --debug --flavor dev --target lib/main.dart
```

[Building](docs/building.md) explains release builds and signing.

## Tests

```
cd app
bash test.sh
```

## Documentation

| | |
|---|---|
| [Using the app](docs/using-the-app.md) | Pairing, and what happens when something fails |
| [Settings](docs/settings.md) | Every setting and its default |
| [Recording modes](docs/recording-modes.md) | Start by button, or record when someone speaks |
| [Button gestures](docs/button-mapping.md) and [lights](docs/led-states.md) | What each press and colour means |
| [Saving and sending elsewhere](docs/connectors.md) | Folders and other services |
| [Updates](app/docs/update-app.md) | How an update is checked |
| [Map of the code](docs/repository-structure.md) | Where to find things |

<!-- k0:licence:start -->
## Licence

Texzel app is free software under the **GNU AGPL-3.0-or-later** (see [LICENSE](LICENSE)). For another licence, write to licensing@texzel.com.

* Contributors sign a CLA first. See [CONTRIBUTING.md](CONTRIBUTING.md) and [CLA.md](CLA.md).
* The name Texzel and the logo are not open licensed. See [TRADEMARKS.md](TRADEMARKS.md).
* Upstream notices are in [NOTICE](NOTICE). Third party notices are in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The full list of credits is in [CREDITS.md](CREDITS.md).

**Licence of each file (REUSE note).** Source files here do not carry a header. Unless a file or a folder says otherwise, each file is `SPDX-License-Identifier: AGPL-3.0-or-later` and `SPDX-FileCopyrightText: 2026 Sajid Ahamed`. The exceptions are:

* `omi/firmware/omi/src/aad.c` and `omi/firmware/omi/omi.conf`: `MIT`, from the Omi firmware. A test reads them. See [NOTICE](NOTICE).
* `app/third_party/flutter_onnxruntime/`: `MIT`. The licence text is in that folder.
* `app/assets/models/silero_vad.onnx`: the Silero VAD model, `MIT`. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
* The fonts in `app/assets/fonts/`: `OFL-1.1`. The licence text sits next to each font.
* The Texzel logo, the app icon, the splash images and the other brand files: not open licensed (see [TRADEMARKS.md](TRADEMARKS.md)).
* The Omi product pictures `app/assets/images/omi-without-rope*.webp`: `MIT`. The Omi name stays with Based Hardware.

The AGPL and Apache texts are in `LICENSES/`. The MIT texts are in [NOTICE](NOTICE) and in the folders named above.
<!-- k0:licence:end -->

## Origins

The app started from two earlier projects: [Omi](https://github.com/BasedHardware/omi) and the [simplee-labs/memrii](https://github.com/simplee-labs/memrii) app, which was built on Omi. Their MIT notices are in [NOTICE](NOTICE). Texzel is not made by, and not endorsed by, Based Hardware.
