# Building and publishing

Android is the only supported app platform (iOS support was removed).

Before you install the renamed Texzel app (`com.texzel.app`): open the old app and let it finish uploading. Then install the new app and pair your recorder again. Android sees the new app as a different app, so it does not copy the old settings. The server keeps your recordings.

```bash
cd app && bash setup.sh android   # first-time setup and run (dev flavor)
cd app && flutter run --flavor dev # run on a connected phone
cd app && bash test.sh            # unit tests (runs pub get + code generation first)
cd app && dart analyze            # static analysis
```

Build an APK using the public entry point:

```bash
cd app
flutter build apk --debug --flavor dev --target lib/main.dart
# Production, after configuring your own signing key:
flutter build apk --release --flavor prod --target lib/main.dart
```

The APKs are written to `app/build/app/outputs/flutter-apk/`. Production signing
reads `TEXZEL_STORE_FILE`, `TEXZEL_KEY_ALIAS`, `TEXZEL_STORE_PASSWORD`, and
`TEXZEL_KEY_PASSWORD`, or local `app/android/key.properties`. Keep keys and
passwords outside Git. The Windows helper `app/scripts/build-release.ps1` can
load your key and Windows-encrypted password from `$HOME/.Texzel/keys/`.
CI builds directly with Flutter and uses repository signing secrets.

The firmware of Texzel is in <https://github.com/Texzel/texzel-fw>.

To publish an APK, push the tag `texzel-v<pubspec-version>` (including the Android build number, e.g.
`texzel-v0.1.0+1`). The Release APK workflow builds the APK, writes its `.apk.sha256` file (the update check of the app needs both), and creates a draft release for the release notes. The workflow needs your own signing secrets: `TEXZEL_KEYSTORE_BASE64`, `TEXZEL_STORE_PASSWORD`, `TEXZEL_KEY_PASSWORD` and the variable `TEXZEL_CERT_SHA256`.
Format before committing. There is no pre-commit hook:

```bash
dart format --line-length 120 <files>   # Dart (skip *.g.dart / *.gen.dart)
clang-format -i <files>                  # firmware C
```

## iOS and macOS

The app is Android only for now, and the desktop tray is tested on Linux. iOS and macOS builds need a Mac with Xcode, and I don't have one to build or test on. If you would like to sponsor a Mac or an iOS device, I'm happy to consider adding iOS and macOS support. Open an issue to get in touch.
