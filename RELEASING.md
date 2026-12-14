# Releasing texzel-app

## Version numbers

Texzel uses semantic versioning: `MAJOR.MINOR.PATCH`.

* PATCH: a fix that changes no behaviour that people rely on.
* MINOR: a new feature that does not break an old one.
* MAJOR: a change that breaks a setting, a stored format or the protocol with the server.

The first release is `0.1.0`. A `0.x` version can still change between minors.

## One source

The version is `version` in `app/pubspec.yaml`, as `NAME+BUILD`. The first release is `0.1.0+1`.

* `NAME` is the semantic version. It shows in Settings and in the label the app sends to the server ("Texzel app 0.1.0").
* `BUILD` is the Android `versionCode`. It must go up with every build that is published. The application id is `com.texzel.app`, so the build number started again at 1.

Flutter writes both into `android/local.properties` (`flutter.versionName` and `flutter.versionCode`). `android/app/build.gradle` reads them and holds no number of its own. Do not type a version in `build.gradle`.

`test/unit/version_test.dart` fails when `pubspec.yaml` or that wiring changes.

## Tags

* Release tags are `texzel-v<version>`, with the full version from `app/pubspec.yaml` including the build number, for example `texzel-v0.1.0+1`. The workflow `.github/workflows/release-apk.yml` also accepts `v<version>`, and refuses a tag that does not match the pubspec version.
* The in-app update check reads the signed update list (see `app/docs/update-app.md`), not these tags.
* Do not make a tag until the owner releases. The owner tags at release.

## To release

1. Change `version` in `app/pubspec.yaml`. Raise the build number by one.
2. Add the release to `CHANGELOG.md`.
3. Run `flutter analyze` and `flutter test` in `app/`.
4. Commit the change.
5. The owner makes the tag (`git tag texzel-v0.1.0+1`) and pushes it. The workflow builds the APK and its `.apk.sha256` file and attaches both to a draft release. The update check of the app needs both files.

## Firmware versions

The app compares firmware versions as whole numbers, so `4.0.0` is newer than every `3.x` version and an older image is never shown as an update.
