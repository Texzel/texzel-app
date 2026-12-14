"""Runs integration_test/update_device_test.dart on a booted Android emulator (the app update check).

    python3 integration_test/run_update_on_emulator.py [emulator serial]

What it does, in order (the Dart test prints STAGE: lines and this follows them):
  1. makes two tiny test APKs for the dev app (package com.texzel.app.dev, version 0.3.0, build 900) with aapt2: one signed with the same key as the
     installed app (the debug key that `flutter drive` signs with), one signed with a new key made by keytool. It checks the certificates with apksigner.
  2. serves a stub release feed and the files from the host (the emulator reaches the host as 10.0.2.2). Four feeds:
       ok       the same key file, and its right checksum          -> must be OFFERED
       badsum   the same key file, and a wrong checksum            -> must be REFUSED
       badkey   the other key file, and its right checksum         -> must be REFUSED
       same     a release older than the app                       -> nothing to show
  3. `flutter drive` builds and installs the real dev app and runs the test. At each STAGE this script does what a person does or checks the device:
       OFFERED            screenshot of the card; the installed versionName is read and must not change.
       PERMISSION_DIALOG  screenshot of the "Android needs your OK first" words.
       SETTINGS_OPENED    the system "Install unknown apps" screen is in front; this script taps Allow from this source, then Back.
       INSTALLER_OPENED   Android's package installer is in front with the update file. This script taps Cancel: the last system tap (Install) is left
                          to a person, so the proof stops at the installer. The installed versionName must still be the old one.
       REFUSED_*          screenshots of the refusal words.
  4. After the run: the installed versionName is read again and must be the one from before.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import ui  # noqa: E402

APP = Path(__file__).resolve().parent.parent
FLUTTER = os.environ.get("FLUTTER", "flutter")
SDK = Path(os.environ.get("ANDROID_HOME") or Path.home() / "Android/Sdk")
BT = SDK / "build-tools/35.0.0"
ANDROID_JAR = SDK / "platforms/android-35/android.jar"
DEBUG_KEYSTORE = Path.home() / ".android/debug.keystore"
CACHE = Path.home() / ".cache/texzel-wpu3-device"
SHOTS = Path.home() / ".cache/texzel-shots"
PKG = "com.texzel.app.dev"
ACTIVITY = f"{PKG}/com.texzel.app.MainActivity"

MANIFEST = """<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="{pkg}" android:versionCode="900" android:versionName="0.3.0">
    <uses-sdk android:minSdkVersion="26" android:targetSdkVersion="35" />
    <application android:label="texzel test update" />
</manifest>
"""


def run(*args: str) -> str:
    done = subprocess.run(args, capture_output=True, text=True)
    if done.returncode != 0:
        raise SystemExit(f"{args[0]} failed: {done.stdout}{done.stderr}")
    return done.stdout


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def sha256_file(path: Path) -> str:
    import hashlib

    return hashlib.sha256(path.read_bytes()).hexdigest()


def cert_of(apk: Path) -> str:
    out = run(str(BT / "apksigner"), "verify", "--print-certs", str(apk))
    return re.search(r"certificate SHA-256 digest: ([0-9a-f]{64})", out).group(1)  # type: ignore[union-attr]


def make_apks() -> dict[str, Path]:
    shutil.rmtree(CACHE, ignore_errors=True)
    (CACHE / "files").mkdir(parents=True)
    manifest = CACHE / "AndroidManifest.xml"
    manifest.write_text(MANIFEST.format(pkg=PKG))
    base = CACHE / "base.apk"
    run(str(BT / "aapt2"), "link", "-o", str(base), "--manifest", str(manifest), "-I", str(ANDROID_JAR), "--min-sdk-version", "26", "--target-sdk-version", "35")
    other_ks = CACHE / "other.jks"
    run("keytool", "-genkeypair", "-keystore", str(other_ks), "-storepass", "android", "-keypass", "android", "-alias", "other", "-dname", "CN=Another Publisher", "-keyalg", "RSA", "-keysize", "2048", "-validity", "3650")
    same = CACHE / "files/texzel-0.3.0.apk"
    other = CACHE / "files/texzel-0.3.0-otherkey.apk"
    run(str(BT / "apksigner"), "sign", "--ks", str(DEBUG_KEYSTORE), "--ks-pass", "pass:android", "--ks-key-alias", "androiddebugkey", "--out", str(same), str(base))
    run(str(BT / "apksigner"), "sign", "--ks", str(other_ks), "--ks-pass", "pass:android", "--ks-key-alias", "other", "--out", str(other), str(base))
    return {"same": same, "other": other}


class Stub:
    """The feeds and the files of the four scenarios, and the flags the Dart test waits on."""

    def __init__(self, apks: dict[str, Path]):
        self.apks = apks
        self.flags: set[str] = set()
        self.requests: list[str] = []
        self.port = free_port()
        stub = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *a):  # quiet
                pass

            def send(self, code: int, body: bytes, kind: str = "text/plain") -> None:
                self.send_response(code)
                self.send_header("Content-Type", kind)
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def do_GET(self):
                stub.requests.append(self.path)
                parts = self.path.strip("/").split("/")
                if parts[0] == "flag":
                    return self.send(200 if parts[1] in stub.flags else 404, b"")
                if parts[0] == "files":
                    f = CACHE / "files" / parts[1]
                    return self.send(200, f.read_bytes(), "application/octet-stream") if f.is_file() else self.send(404, b"")
                if parts[0] == "sums":
                    return self.send(200, stub.sum_text(parts[1]).encode())
                if len(parts) == 2 and parts[1] == "releases":
                    return self.send(200, json.dumps(stub.feed(parts[0])).encode(), "application/json")
                self.send(404, b"")

        self.server = ThreadingHTTPServer(("0.0.0.0", self.port), Handler)

    @property
    def base(self) -> str:
        return f"http://10.0.2.2:{self.port}"

    def sum_text(self, which: str) -> str:
        if which == "ok":
            return f"{sha256_file(self.apks['same'])}  texzel-0.3.0.apk\n"
        if which == "badsum":
            return "0" * 63 + "1\n"  # a right looking checksum that is not the file's
        return f"{sha256_file(self.apks['other'])}  texzel-0.3.0.apk\n"

    def feed(self, scenario: str) -> list[dict]:
        if scenario == "same":  # an old release: nothing to offer
            assets = [
                {"name": "texzel-0.1.0.apk", "size": 1, "browser_download_url": f"{self.base}/files/texzel-0.3.0.apk"},
                {"name": "texzel-0.1.0.apk.sha256", "size": 80, "browser_download_url": f"{self.base}/sums/ok"},
            ]
            return [{"tag_name": "v0.1.0", "html_url": "x", "draft": False, "prerelease": False, "body": "Old.", "assets": assets}]
        apk = "texzel-0.3.0-otherkey.apk" if scenario == "badkey" else "texzel-0.3.0.apk"
        notes = "Memos reach the server faster.\n* Phone relay reports are smaller."
        return [
            {"tag_name": "v0.2.9", "html_url": "x", "draft": False, "prerelease": False, "body": "Older.", "assets": []},
            {"tag_name": "v0.4.0", "html_url": "x", "draft": True, "prerelease": False, "body": "A draft: ignored.", "assets": []},
            {
                "tag_name": "v0.3.0", "html_url": f"{self.base}/release", "draft": False, "prerelease": False, "body": notes,
                "assets": [
                    {"name": "texzel-0.3.0.apk", "size": (CACHE / "files" / apk).stat().st_size, "browser_download_url": f"{self.base}/files/{apk}"},
                    {"name": "texzel-0.3.0.apk.sha256", "size": 80, "browser_download_url": f"{self.base}/sums/{scenario}"},
                ],
            },
        ]


def installed_version() -> str:
    out = ui.adb("shell", "dumpsys", "package", PKG)
    m = re.search(r"versionName=(\S+)", out)
    return m.group(1) if m else ""


def focus() -> str:
    return ui.adb("shell", "dumpsys", "window", "windows", check=False)


def top_window() -> str:
    m = re.search(r"topResumedActivity=ActivityRecord\{\S+ \S+ (\S+)", ui.adb("shell", "dumpsys", "activity", "activities", check=False))
    return m.group(1) if m else ""


def wait_window(*wanted: str, wait: float = 40.0) -> str:
    end = time.time() + wait
    seen = ""
    while time.time() < end:
        seen = top_window()
        if any(w in seen for w in wanted):
            return seen
        time.sleep(1)
    raise SystemExit(f"the window in front never matched {wanted}; it was {seen!r}")


def shot(name: str) -> Path:
    SHOTS.mkdir(parents=True, exist_ok=True)
    path = SHOTS / f"update-{name}.png"
    with path.open("wb") as f:
        subprocess.run([ui.ADB, "exec-out", "screencap", "-p"], stdout=f, check=True)
    print("screenshot:", path, flush=True)
    return path


def wait_boot() -> None:
    ui.adb("wait-for-device")
    for _ in range(120):
        if ui.adb("shell", "getprop", "sys.boot_completed").strip() == "1":
            return
        time.sleep(2)
    raise SystemExit("the emulator did not finish booting")


class Proof:
    def __init__(self, stub: Stub):
        self.stub = stub
        self.before = ""
        self.facts: list[str] = []
        self.lock = threading.Lock()
        self.errors: list[str] = []

    def ok(self, text: str) -> None:
        print("PROOF:", text, flush=True)
        self.facts.append(text)

    def stage(self, name: str) -> None:
        try:
            with self.lock:
                getattr(self, "on_" + name.lower(), lambda: None)()
        except BaseException as e:  # noqa: BLE001 - a failed check is reported at the end
            self.errors.append(f"{name}: {e!r}")
            print("CHECK FAILED at", name, repr(e), flush=True)
            raise

    def on_start(self) -> None:
        self.before = installed_version()
        assert self.before, "the dev app is not installed"
        ui.adb("shell", "appops", "set", PKG, "REQUEST_INSTALL_PACKAGES", "default")
        print("installed versionName before:", self.before, flush=True)
        self.stub.flags.add("start")

    def on_offered(self) -> None:
        shot("card-offered")
        after = installed_version()
        assert after == self.before, f"the installed version changed from {self.before} to {after} while the card showed"
        self.ok(f"(1) the correctly signed file with the right checksum is OFFERED (Update available card, Install button); installed versionName still {after}")
        self.ok("(4) nothing was installed before a tap: versionName unchanged while the card showed")
        self.stub.flags.add("offered_seen")

    def on_permission_dialog(self) -> None:
        shot("permission-words")

    def on_settings_opened(self) -> None:
        win = wait_window("Settings", "settings", "ManageAppExternalSources", "ExternalSources")
        print("system screen in front:", win, flush=True)
        shot("install-unknown-apps-settings")
        ui.tap("Allow from this source", wait=20)
        time.sleep(1)
        ui.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        self.ok(f"Install unknown apps screen of Android opened for the app ({win}); the owner's tap there allowed it")
        for _ in range(20):  # back in the app?
            if PKG in top_window():
                break
            time.sleep(1)
        else:
            ui.adb("shell", "am", "start", "-n", ACTIVITY)
        time.sleep(2)
        self.stub.flags.add("permission_granted")

    def on_installer_opened(self) -> None:
        win = wait_window("packageinstaller", "PackageInstaller", "InstallStart", "InstallStaging", "InstallInstalling")
        time.sleep(3)
        shot("android-installer")
        after = installed_version()
        assert after == self.before, f"the installed version changed to {after} before the owner tapped Install in the installer"
        self.ok(f"after Install in the card, Android's own installer ({win}) opened with the update; versionName still {after}. The last system tap (Install in the installer) is left to a person")
        if ui.find("Cancel"):
            ui.tap("Cancel", wait=10)
        else:
            ui.adb("shell", "input", "keyevent", "KEYCODE_BACK")
        time.sleep(2)
        if PKG not in top_window():
            ui.adb("shell", "am", "start", "-n", ACTIVITY)
        time.sleep(2)
        self.stub.flags.add("installer_seen")

    def on_refused_checksum(self) -> None:
        shot("card-refused-checksum")
        self.ok("(2) the same file with a wrong checksum is REFUSED (Update not installed, checksum words) and the file is deleted from the cache")
        self.stub.flags.add("refused_checksum_seen")

    def on_refused_key(self) -> None:
        shot("card-refused-key")
        self.ok("(3) the file with the right checksum but a different signing key is REFUSED (different key words) and the file is deleted")
        self.stub.flags.add("refused_key_seen")


def drive(stub: Stub, proof: Proof, serial: str) -> int:
    proc = subprocess.Popen(
        [
            FLUTTER, "drive", "--driver=test_driver/integration_test.dart", "--target=integration_test/update_device_test.dart", "-d", serial, "--flavor", "dev", "--no-pub", "--keep-app-running",
            f"--dart-define=STUB_URL={stub.base}",
        ],
        cwd=APP, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    tail: list[str] = []

    def read() -> None:
        for line in proc.stdout:  # type: ignore[union-attr]
            tail.append(line)
            m = re.search(r"STAGE:(\w+)", line)
            if m:
                print("STAGE", m.group(1), flush=True)
                threading.Thread(target=lambda n=m.group(1): proof.stage(n), daemon=True).start()
            elif "INSTALLED:" in line:
                print(line.strip(), flush=True)
                proof.installed_line = line.strip()  # type: ignore[attr-defined]
            elif "Some tests failed" in line or "[E]" in line or "Expected:" in line or "Actual:" in line or "reason" in line.lower() and "expect" in line.lower():
                print(line.rstrip(), flush=True)

    t = threading.Thread(target=read, daemon=True)
    t.start()
    code = proc.wait()
    t.join(10)
    if code != 0:
        print("".join(tail[-80:]))
    return code


def main() -> None:
    serial = sys.argv[1] if len(sys.argv) > 1 else "emulator-5554"
    wait_boot()
    apks = make_apks()
    same_cert, other_cert = cert_of(apks["same"]), cert_of(apks["other"])
    assert same_cert != other_cert
    print("test APK signed with the app's debug key :", same_cert)
    print("test APK signed with a different key     :", other_cert)
    ui.adb("uninstall", PKG, check=False)
    stub = Stub(apks)
    threading.Thread(target=stub.server.serve_forever, daemon=True).start()
    proof = Proof(stub)
    try:
        code = drive(stub, proof, serial)
        if code != 0 or proof.errors:
            raise SystemExit(f"the emulator run failed (exit {code}) {proof.errors}")
        installed_cert = re.search(r"([0-9a-f]{64})", getattr(proof, "installed_line", "")).group(1)  # type: ignore[union-attr]
        assert installed_cert == same_cert, "the installed app's certificate is not the debug key"
        assert installed_cert != other_cert
        proof.ok(f"the installed app's certificate {installed_cert[:16]}... equals the same-key test APK and differs from the other-key one")
        after = installed_version()
        assert after == proof.before, f"the installed version changed to {after}"
        proof.ok(f"after the whole run the installed versionName is still {after}: nothing was installed")
        needed = {"/ok/releases", "/badsum/releases", "/badkey/releases", "/same/releases"}
        assert needed <= set(stub.requests), "a feed was never asked"
        print("\n".join("PROOF: " + f for f in proof.facts))
        print("ALL STAGES PASSED", flush=True)
    finally:
        stub.server.shutdown()


if __name__ == "__main__":
    main()
