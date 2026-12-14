# Update the phone app

Texzel can tell you when a new version of the app is ready. It never installs the update by itself. You tap Install, and Android asks you.

## What you see

Open the Texzel server page: tap the server icon at the top of the Recordings screen (it shows once the phone is connected to a server), then tap More. When an update is ready, a card named Update available is at the top of that page. The card shows the new version and what is new. It also shows two checks that passed:

- The checksum matches. The length and SHA-256 are the ones in the signed update list.
- The file has the same key as this app.

The Install button appears only after both checks pass.

## Install an update

1. Tap Install on the card.
2. The first time, Android needs your OK. Tap Open settings.
3. Turn on Allow from this source. Then go back to Texzel.
4. Tap Install again. Android opens its own installer.
5. Tap Install in the Android installer.

## When Texzel refuses a file

Texzel deletes the file and shows Update not installed. The card gives one reason in plain words.

| Reason | What it means |
|---|---|
| The file did not match its checksum | The file is damaged or was changed. The signed list gives its length and hash. |
| The file is signed with a different key | Another publisher made the file. |
| The file is for a different app | The file is not Texzel. |
| The file is not newer than this app | The file is the same version or older. |
| The file is not a valid app file | Android cannot read the file. |
| The signed update list is not signed by the keys this app trusts | The list was changed, or it comes from another publisher. Texzel did not use it. |
| The signed update list has run out of time | The list may be old. A frozen mirror looks like this. Texzel offers nothing until a fresh list is published. |
| The signed update list went back to an older version | Someone showed Texzel an old list. Texzel did not use it. |
| The signed update list does not agree with itself | The list is damaged. Texzel did not use it. |

Nothing changes on your phone when Texzel refuses a file or a list. A mirror that is down, or that sends something that is not an update list at all, shows nothing. Texzel tries the next mirror and checks again later.

## The signed update list

Every release is listed in a signed repository in the format of The Update Framework (TUF). Four roles sign it: root, targets, snapshot and timestamp. The app holds a copy of the root file that came with it. It follows later root versions by itself, as long as each one is signed by enough keys of the root before it and by enough of its own keys. It then reads the timestamp, the snapshot and the targets, and downloads the APK only if its length and SHA-256 equal the signed ones.

The app keeps the metadata it has seen, in its private folder, so that a list that goes back to an older version, or that stops being refreshed, is refused. The check follows the client workflow of the TUF specification step by step, and the tests run it against repositories written by the real release tool and checked by python-tuf.

The root in this build is the Texzel update root: version 1, made at the key ceremony of 11 December 2026 and signed by 2 of its 3 root keys. It is the same root as the tray's. The app moves past it through the chain of newer roots.

## When Texzel checks

Texzel asks the signed list once a day. Tap Check now on the App updates page to ask at once. If the network fails, Texzel shows nothing and tries again later. It never shows an error screen for a failed check.

The mirrors are tried in this order, and every one is checked the same way:

1. Your own Texzel server, at `<server address>/updates`, when a server is paired.
2. The address in the Update source field.

## Channels

The app takes `stable` releases. A release with a suffix such as `0.4.0-beta.1` is a beta and is never offered on `stable`. A phone set to `beta` takes the highest of stable and beta. Each release can also say which server API it needs (`requires.server_api`). A release that needs a newer server than the paired one is held back.

## Change where Texzel looks

Open the App updates page (on the Texzel server page, under App updates). The Update source field holds the address of the signed update repository. It is the folder that holds `metadata/` and `targets/`. The default is the public signed update repository on GitHub:

`https://raw.githubusercontent.com/Texzel/texzel-updater/main`

- Tap Save to use a new address.
- Tap Use the default to go back.
- Leave the field empty to turn update checks off. Then Texzel makes no network call for updates.

An address saved by an earlier version of the app, which pointed at a release list, finds no signed list. Tap Use the default.

## Make a release that Texzel accepts

The release tool of the Texzel project writes the signed list. The tool and the signing keys are not in this repository, and the list is never edited by hand. The root in `lib/integrations/texzel/update/tuf/update_root.dart` decides which list the app trusts.

1. Build the APK and sign it with the production key of the app.
2. Name it `texzel-0.3.0.apk` and add it to the signed list as an app target for the channel `stable` and the version `0.3.0`. Add the requirement `server_api=>=1.2` when the release needs a newer server.
3. Refresh the list, because it expires, then publish the folder to the mirrors.

The path of the target must be `app/<channel>/texzel-<version>.apk`, and the custom fields must say the same part, channel and version. A target that does not is passed over. Android still decides last: the file must have the same signing key and package as the installed app, and a higher version.

## Firmware through the phone relay

When your server asks this phone to put new firmware on a recorder, the phone checks the image before it sends one byte. The checks run in this order, and the first one that fails ends the update with a reason in plain words. The phone does not try that image again.

1. The signed Texzel release list. If the list names the image, it must name it for the board of the recorder, at the version your server says, with the same length and SHA-256. An image that the list names for another board is refused. So is a different file under a version number that the list has. An image that the list does not name at all (you uploaded it yourself) goes on to the next check. The same happens when no mirror can be read right now.
2. Your release key. The manifest that your server signed must verify with the release key this phone has pinned, and it must be for this board, a newer version than the recorder runs and above the floor the recorder names. The image must be the one the manifest describes.
3. The signed `update_mode` command must name the same image, and the cable must be in with the cell at 50 percent or more.

The recorder checks the signed command again by itself. It never reads the release list.

### What the server sends

The phone reads what the server really sends (`docs/sec14-server-api.md` of the Texzel server, section 5). Each entry of the firmware list has `manifest_text`, the exact text that was signed, and `manifest_sig`, an ECDSA P-256 signature of that text in DER, base64url. It also has `manifest` (the same manifest as an object, not read by the phone) and `update_mode`, an object with `name`, `ctr`, `exp` and `wire`. The phone sends `wire` to the recorder as it is. The release keys come from `GET /api/v1/release-keys`, as PEM, each with its id (the SHA-256 of the key as DER). Older shapes (a manifest as a string, a 64 byte signature, a bare string for `update_mode`) are not read, because no server sends them.

### The release key pin

The phone pins the release key of your server the first time it sees one: when you pair the phone, if the server has a key by then, or at the first firmware update. From then on the phone checks every manifest against the pin and asks the server only to notice a change.

If your server shows a key that is not the pinned one, no firmware goes on any recorder. The Recorders page says so and offers Review the new key. The dialog shows the fingerprint of the key the phone trusts and the fingerprint of the key the server shows now, in groups of four, so that you can compare them with the signing page of your server. Trust the new key only if you rotated the key yourself. Keep the old key leaves everything as it was. Trust the new key replaces the pin, and then you start the update again from your server. Pairing the phone with a server again starts a new pin. The tray keeps the same pin (`texzel-tray firmware trust`).

## Check the log

Texzel writes one line for each step to the diagnostics log when developer logs are on. The event names are `app_update.found`, `app_update.ready`, `app_update.refused`, `app_update.up_to_date`, `app_update.list_failed`, `app_update.download_failed` and `app_update.installer_opened`. `list_failed` carries the reason, one of unreachable, malformed, unsigned, expired, rollback, hash and inconsistent.

## Test the signed list

Run `flutter test test/unit/integrations/texzel_update`. The files `tuf_vectors_test.dart` and `tuf_client_test.dart` run the client against the repositories in `test/fixtures/tuf/`: a good one, a changed file, a rolled back targets and snapshot, an expired timestamp, a root chain of three versions with 2 of 3 keys, a root with one valid signature, other channels, and a mirror that is down.

`test/fixtures/tuf/make_vectors.py` writes them again. It needs a Python 3.12 environment with the `texzel-updates` package installed. Every key is made in memory and thrown away, and the script checks each case against python-tuf before it finishes.

## Test the firmware relay

Run `flutter test test/unit/integrations/texzel_relay`. Three files cover this part:

* `firmware_server_shape_test.dart` runs the gate on bytes that the Texzel server made with its own code (`test/fixtures/firmware/server_firmware.json`, once for the first release key and once after the owner rotated it). `make_server_vectors.py` writes the file. It is a pytest file that runs inside the server repository with the server's test helpers, in a Python 3.12 environment with `HOME` set to a scratch folder. The command is in its first lines.
* `firmware_target_test.dart` reads a signed release list written by the real release tool (`test/fixtures/firmware/tuf/`, from `make_target_vectors.py`) with the app's own TUF client. It lists the image of the server file for the board `xiao_sense` and two images for `cv1`.
* `firmware_pin_test.dart` covers the pin: first use, a server that swaps its key, and the confirm dialog.

Every key is made in memory by the generators and no private key is written.

## Test it on the emulator

Run `python3 integration_test/run_update_on_emulator.py` with the `texzel_w2` emulator started. The script makes two test APKs, one with the same key and one with another key. It serves a stub release list in the older plain form (the app falls back to that form only when no signed source is given, as in this script), and it checks four things:

1. A correct file is offered.
2. A file with a wrong checksum is refused.
3. A file with a different key is refused.
4. The installed version does not change until you tap.

The last tap in the Android installer is left to a person.
