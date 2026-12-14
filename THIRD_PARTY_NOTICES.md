# Third-party notices

Texzel contains software originally derived from the Based Hardware/Omi open-source
project. Texzel is an independent project and is not affiliated with or endorsed by
Based Hardware/Omi.

This file records where Texzel's code comes from and which third-party components it
contains or distributes. It is a record of provenance, not legal advice. Where a
component's own license file or header says something different from the summary
here, the component's own text governs.

"Omi" is used in this repository to identify the hardware Texzel supports (the Omi
wearable, whose firmware Texzel replaces) and the Omi Cloud service Texzel can
optionally upload to. It is Based Hardware's name, not Texzel's.

---

## 1. Upstream project: Based Hardware / Omi

- Source: <https://github.com/BasedHardware/omi>
- License: MIT
- Copyright (c) 2024 Based Hardware Contributors

The Texzel app (`app/`) began as a fork of that project, and the historical repository
<https://github.com/john-gitdev/omi-offline> records that ancestry. This repository
starts with a clean release snapshot of this project, named by the previous name at that time, exported from
<https://github.com/john-gitdev/omi-offline> at source commit
`647aaf93fb37e21c7ed63a60fc0bbcf211fa19d8` (version 0.1.1).
Much of the upstream code has since been rewritten or removed, but not all
of it, and Texzel does not claim that every line is independently authored. The
upstream MIT license text and Based Hardware's copyright notice are kept in
[`NOTICE`](NOTICE) (items 1 and 2), and continue to apply to the code
derived from it. The root `LICENSE` is the AGPL-3.0-or-later for Texzel's own code.

Two files of Omi's firmware stay in `omi/firmware/omi/` (`src/aad.c` and `omi.conf`), under the Omi MIT licence. A test of the app reads them.

---

## 2. Vendored in this repository

These are copied into the tree and ship in Texzel's builds. Each keeps its original
notice in place; do not strip those headers when editing the files.

### flutter_onnxruntime 1.7.1: app plugin

- Location: `app/third_party/flutter_onnxruntime/`
- License: MIT, Copyright (c) 2025 MASIC AI. The licence text is in
  [`app/third_party/flutter_onnxruntime/LICENSE`](app/third_party/flutter_onnxruntime/LICENSE).
- Modified: the iOS podspec's minimum platform was lowered (see `app/pubspec.yaml`).
  The plugin code is otherwise the pub.dev release.

### Silero VAD model v6.2.1

- Location: `app/assets/models/silero_vad.onnx` (identity and hashes in
  [`app/assets/models/README.md`](app/assets/models/README.md))
- Source: <https://github.com/snakers4/silero-vad>, distributed there under the MIT
  License (Silero Team). Bundled unmodified in the APK.

---

## 3. Distributed in builds, not vendored

### Android APK

Dart/Flutter packages are resolved from `app/pubspec.lock`, native Android libraries
from the Gradle graph in `app/android/app/build.gradle`. Flutter collects every Dart
package's LICENSE into the APK's `NOTICES` asset at build time. Components that
carry native code worth calling out:

| Component | Brought in by | License (as declared by the component) |
|---|---|---|
| libopus | `opus_flutter_android` (git, `mdmohsin7/opus_flutter`) | BSD (Opus license, above) + BSD 2-clause for the wrapper |
| opus_dart | git, `mdmohsin7/opus_dart` | BSD 2-clause |
| ONNX Runtime for Android 1.22.0 | `com.microsoft.onnxruntime:onnxruntime-android` | MIT (Microsoft) |
| mcumgr_flutter 0.4.2 | pub.dev | BSD 3-clause |
| nordic_dfu 6.2.0 | pub.dev | MIT |
| just_audio 0.9.46 | pub.dev | MIT |
| webview_flutter 4.13.0 | pub.dev | BSD 3-clause (The Flutter Authors) |
| talker_flutter 5.0.0 | pub.dev | MIT |
| OkHttp 4.12.0 | Gradle | Apache License 2.0 |
| AndroidX WorkManager 2.9.1 | Gradle | Apache License 2.0 |
| Flutter engine and framework | Flutter SDK | BSD 3-clause (The Flutter Authors) |

---

## 4. Notices for libraries that Flutter does not collect

Flutter collects the licences of Dart packages into the app's `NOTICES` asset. It does not collect the licences of Gradle libraries and native libraries. The notices of those are here. The full list, with a link for each one, is in [`CREDITS.md`](CREDITS.md).

### ONNX Runtime

* `com.microsoft.onnxruntime:onnxruntime-android` 1.22.0, MIT, Copyright (c) Microsoft Corporation. <https://github.com/microsoft/onnxruntime>.
* ONNX Runtime ships a `ThirdPartyNotices.txt` that lists its own parts (protobuf BSD-3-Clause, abseil Apache-2.0, Eigen MPL-2.0, re2 BSD-3-Clause, flatbuffers Apache-2.0 and others). It is at <https://github.com/microsoft/onnxruntime/blob/v1.22.0/ThirdPartyNotices.txt>. The MPL-2.0 files of Eigen stay under the MPL-2.0 (source: <https://gitlab.com/libeigen/eigen>).

### Nordic Semiconductor Android libraries (BSD-3-Clause)

* `no.nordicsemi.android:ble` 2.7.2 and `no.nordicsemi.android:dfu` 2.5.0, Copyright (c) Nordic Semiconductor ASA. <https://github.com/NordicSemiconductor/Android-BLE-Library>, <https://github.com/NordicSemiconductor/Android-DFU-Library>.
* `protobuf-kotlin-lite` and `protobuf-javalite` 3.25.1, Copyright 2008 Google Inc. <https://github.com/protocolbuffers/protobuf>.

```
Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.
2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.
3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

### Apache-2.0 libraries

These are under the Apache License 2.0 (`LICENSES/Apache-2.0.txt`). Their NOTICE texts, where they have one, are part of the notices of this file.

* mcumgr-android (`no.nordicsemi.android:mcumgr-ble`, `mcumgr-core`) 1.8.2, Copyright Nordic Semiconductor ASA and Runtime.io. <https://github.com/NordicSemiconductor/Android-nRF-Connect-Device-Manager>.
* Jackson (`jackson-core`, `jackson-databind`, `jackson-dataformat-cbor`) 2.14.2, Copyright FasterXML. <https://github.com/FasterXML/jackson>.
* OkHttp 4.12.0 and Okio, Copyright Square, Inc. <https://github.com/square/okhttp>.
* AndroidX (including WorkManager, DataStore, media3, security-crypto and others), Copyright The Android Open Source Project. <https://developer.android.com/jetpack/androidx>.
* Tink for Android 1.9.0, Copyright Google LLC. <https://github.com/tink-crypto/tink-java>.
* Kotlin and kotlinx.coroutines, Copyright JetBrains s.r.o. <https://github.com/JetBrains/kotlin>.

### Fonts and icons

* Font Awesome Free 7 (through `font_awesome_flutter`): fonts under SIL OFL 1.1, icons under CC-BY-4.0, code under MIT. Copyright Fonticons, Inc. <https://fontawesome.com/license/free>. The attribution is inside the font files. Brand icons are trademarks of their owners.
* Material Icons, Apache-2.0, Copyright Google LLC.
* Inter, Noto Sans Tamil and Texzel Sinhala (a Noto Sans Sinhala copy with its em size changed so it draws at 90 percent), bundled in `app/assets/fonts/`, under SIL OFL 1.1. The licence text sits next to each font as `*-OFL.txt`.

### Test libraries are not in the release app

JUnit 4 (EPL-1.0) and the other test libraries are used only to build debug and test variants. A release APK does not contain them. This was checked on a built release APK.

### Firmware images

Prebuilt Omi firmware images (`.hex`) are no longer stored in this repository. Get them from Based Hardware's releases: <https://github.com/BasedHardware/omi/releases>. Texzel's own firmware is in <https://github.com/Texzel/texzel-fw> (Apache-2.0).
