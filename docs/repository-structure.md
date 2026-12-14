# Repository structure

```
.
├── app/                    # Texzel app (Flutter, Android)
│   ├── lib/
│   │   ├── backend/        # Preferences, device schema
│   │   ├── capture/        # Capture policy (what each recording mode means)
│   │   ├── gen/            # Pigeon-generated platform channel code
│   │   ├── integrations/   # Connector boundary, sharing policy, upload engine
│   │   │   ├── connectors/ # Save to Folder, HeyPocket, Omi Cloud, Texzel server
│   │   │   └── texzel/     # Texzel server: memos, phone relay, watch folders, app updates, sealed audio
│   │   ├── models/
│   │   ├── pages/          # UI screens (recordings, settings, firmware update, Texzel server)
│   │   ├── providers/      # DeviceProvider
│   │   ├── services/
│   │   │   ├── devices/    # Device adapter boundary, transports, discovery
│   │   │   │   └── omi/    # The Omi adapter and its BLE protocol
│   │   │   ├── wals/       # Resumable storage sync
│   │   │   ├── recordings_manager.dart
│   │   │   ├── device_clock_anchor.dart
│   │   │   └── vad_audio_processor.dart
│   │   ├── utils/
│   │   └── widgets/
│   ├── android/            # Native BLE stack, foreground service, VAD runner, AAC encoder
│   ├── test/
│   ├── third_party/        # Vendored flutter_onnxruntime
│   └── assets/models/      # Silero VAD model (see its README for hashes)
├── docs/                   # Reference pages for the app, the recorder and the build
│   └── img/                # Pictures of the app, made by app/test/screenshots
├── omi/                    # Two files of the Omi firmware that a test reads (MIT)
├── releases/               # Local generated APK/firmware outputs (ignored)
├── CHANGELOG.md
└── THIRD_PARTY_NOTICES.md
```
