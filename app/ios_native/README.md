# iOS watch folders: not yet compiled

`WatchFoldersChannel.swift` is the iOS half of watch folders. **It has never been compiled or run.** There is no `ios/` project in this repository and no macOS or Xcode was available when it was written. Treat it as a draft that matches the Android channel, not as tested code.

It implements the `com.texzel.app/watchFolders` channel that `lib/integrations/texzel/watch/watch_source.dart` speaks: `pickFolder`, `list`, `stat`, `readRange`, `moveToImported`, `isCharging`, `schedule`, plus the `scanDue` call back to Dart from background refresh. A folder is a security scoped bookmark (the `ref` is its base64).

## Wiring it on a Mac

1. Restore the native iOS project (`flutter create --platforms=ios .`, then re-apply the flavor and signing setup the pubspec comment mentions).
2. Add `WatchFoldersChannel.swift` to the Runner target.
3. In `AppDelegate.swift`, inside `didFinishLaunchingWithOptions`, call `WatchFoldersChannel.registerRefreshTask()` before returning, and `WatchFoldersChannel.register(with: controller.binaryMessenger)` once the Flutter view controller exists.
4. In `Info.plist` add `BGTaskSchedulerPermittedIdentifiers` with `com.texzel.app.watchfolders.refresh`, and `fetch` under `UIBackgroundModes`.
5. Fix whatever the compiler finds. Expect small things (optional handling, the scene lookup in `pickFolder`).

## Testing it on a Mac

- Run the Dart suite first: `flutter test` (the page, the scanner and the service are shared with Android and are already tested).
- On a simulator or phone: add a folder from Files with Add folder, put an audio file in it, press Scan now, and check that it shows as Imported and that the throwaway server (`test/integration/serve_texzel_server.py`, reachable from the simulator at `127.0.0.1`) has the recording.
- Quit and reopen the app: the folder must still list and scan, which proves the bookmark persisted.
- Background refresh: in Xcode, pause the app and run `e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"com.texzel.app.watchfolders.refresh"]`. The scan should run and the file should import.
- Check the plain words note on the Watch folders page: iPhone cannot watch a folder in the background.

iOS gives no folder watching in the background, so a new file waits for the next app open or a background refresh that iOS grants. That limit is by design and is stated in the app.
