# Changelog

The app started from an earlier project. The README names it under Origins. This list starts with the first Texzel version.

## Unreleased

- **The app checks that it talks to your server.** The pairing link from your server holds two keys, `k` and `k2`. The app keeps both and talks only to a server whose key matches one of them, so a copy of your server or a person between you and your server fails the check. Nothing is sent to a server that fails it. The app then says: "This server's certificate changed. Pair again." Both keys are accepted during a key rotation.
- **The app refuses `http://` addresses.** Only `https://` works. A debug build also allows `http://` to this phone's own loopback address, for development.
- **No cloud backup.** Android no longer copies the app's data to a cloud backup or to a new phone.
- **App updates come from a signed list.** The app checks every update against a signed list of releases (The Update Framework) before it offers it: who signed the list, that it is not old, that it did not go back to an older version, and that the file has the signed length and hash. The check tries your own server first, then the public mirror. This build ships the project's update root (version 1).
- **The recordings list shows when the server cannot be reached.** The phone keeps an encrypted list of the last 50 recordings (title, time, length, state and kind) under the line "Offline. Last updated 14:05". Texts, tasks and chats are never kept. Disconnecting the server, a new server address or a refused token removes the list.
- **Voice memos wait on the phone as cipher text.** The memo queue is encrypted at rest with a key kept in the phone's secure storage.

## Texzel 0.1.0 (build 1)

- **First release under the Texzel name.** The version number and the build number start again, because the application id is new. The app reports its version to the server ("Texzel app 0.1.0"). Firmware versions are compared as whole numbers, so 4.0.0 is an update for every 3.x recorder.
- **Firmware:** version 4.0.0.
