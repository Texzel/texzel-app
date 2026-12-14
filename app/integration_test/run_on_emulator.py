"""Runs integration_test/watch_folders_device_test.dart on a booted Android emulator.

    python3 integration_test/run_on_emulator.py <texzel-server checkout> [emulator serial]

The Texzel server is not public yet. This needs a checkout of it, and the tests that use it are skipped without it (`bash test.sh` runs `test/unit/` only).

What it does, in order (the Dart test prints STAGE: lines and this follows them):
  1. starts a throwaway texzel-server on the host (127.0.0.1, an empty temp folder under
     ~/.cache); the emulator reaches it as http://10.0.2.2:<port>.
  2. STAGE:PICK  The app opens the system folder picker (ACTION_OPEN_DOCUMENT_TREE) and waits.
     This script drives DocumentsUI with `adb shell input tap`: Recordings, USE THIS FOLDER, ALLOW.
     That is how the tree permission is granted: the same screens a person taps, no test hook
     in the app and no `pm grant` (a SAF grant cannot be given by pm).
  3. STAGE:OBSERVER_READY  `adb push` of Observer*.wav; only the content observer can notice it.
  4. STAGE:WORKER_READY  the observer is off; `adb push` of Worker*.wav and
     `cmd jobscheduler run -f` on the app's WorkManager jobs; the worker asks Dart to scan.
     logcat must then say the worker's Dart scan finished.
  5. A second `flutter test` run (a new process, the app reinstalled in place): the folder list and
     the persisted tree permission must have survived, and the scan on open imports Restart*.wav.
"""

import os
import re
import shutil
import socket
import subprocess
import sys
import threading
import time
import wave
import math
import struct
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import ui  # noqa: E402

APP = Path(__file__).resolve().parent.parent
FLUTTER = os.environ.get("FLUTTER", "flutter")
PKG = "com.texzel.app.dev"
DEVICE_DIR = "/sdcard/Recordings"
CACHE = Path.home() / ".cache/texzel-w2-device"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def make_wav(path: Path, hz: float, seconds: float = 2.0) -> None:
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(16000)
        w.writeframes(b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * hz * i / 16000))) for i in range(int(16000 * seconds))))


def push(name: str, hz: float) -> None:
    local = CACHE / name
    make_wav(local, hz)
    # Pushed to a private spot, then copied by a shell on the device, so the write goes through the
    # storage service like an app's would (adb push writes behind it and raises no change event).
    ui.adb("push", str(local), "/data/local/tmp/push.wav")
    ui.adb("shell", f"cp /data/local/tmp/push.wav '{DEVICE_DIR}/{name}'")
    # Five minutes old, so the 10 second wait is over: adb push gives the file the time of the push.
    old = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(time.time() - 300))
    ui.adb("shell", f"touch -m -d {old} '{DEVICE_DIR}/{name}'")


def grant_through_picker() -> None:
    ui.tap("Recordings")
    ui.tap("USE THIS FOLDER")
    ui.tap("ALLOW")


def run_jobs() -> None:
    """Fires the app's WorkManager jobs now, ignoring their network and charging constraints."""
    ids: set[str] = set()
    for _ in range(20):
        dump = ui.adb("shell", "dumpsys", "jobscheduler")
        ids = set(re.findall(rf"JOB #u\d+a\d+/(\d+): [^\n]*{re.escape(PKG)}", dump)) or set(re.findall(rf"\(\)?(\d+):{re.escape(PKG)}", dump))
        if ids:
            break
        time.sleep(1)
    if not ids:
        raise SystemExit("no WorkManager job is registered for the app")
    for job in sorted(ids):
        print(ui.adb("shell", "cmd", "jobscheduler", "run", "-f", PKG, job, check=False).strip(), flush=True)


def flutter_test(stage: str, url: str, token: str, serial: str, on_stage) -> int:
    proc = subprocess.Popen(
        [
            FLUTTER, "drive", "--driver=test_driver/integration_test.dart", "--target=integration_test/watch_folders_device_test.dart", "-d", serial, "--flavor", "dev", "--no-pub", "--keep-app-running",
            f"--dart-define=STAGE={stage}", f"--dart-define=SERVER_URL={url}", f"--dart-define=TOKEN={token}",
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
                threading.Thread(target=on_stage, args=(m.group(1),), daemon=True).start()
            elif "Some tests failed" in line or "[E]" in line or "timed out" in line:
                print(line.rstrip(), flush=True)

    t = threading.Thread(target=read, daemon=True)
    t.start()
    code = proc.wait()
    t.join(5)
    if code != 0:
        print("".join(tail[-60:]))
    return code


LINK = "texzel://pair?s=http%3A%2F%2F10.0.2.2%3A8123&c=K7M2-QXRT"
LINK_WARM = "texzel://pair?s=https%3A%2F%2Fwarm.example.com&c=ABCD-2345"


def screen_text() -> str:
    nodes = ui.nodes()  # Flutter puts labels in the content description, and typed text in text
    deny = next((n for n in nodes if n["rid"].endswith("button2") and n["pkg"] == "com.android.settings"), None)
    if deny:  # the "always run in the background?" question of the first launch
        ui.adb("shell", "input", "tap", str(deny["center"][0]), str(deny["center"][1]))
    return " | ".join(n["text"] or n["desc"] for n in nodes if n["text"] or n["desc"])


def wait_for_text(*wanted: str, wait: float = 60.0) -> str:
    end = time.time() + wait
    seen = ""
    while time.time() < end:
        seen = screen_text()
        if all(w in seen for w in wanted):
            return seen
        time.sleep(2)
    raise SystemExit(f"the screen never showed {wanted}; it showed: {seen}")


def pair_link() -> None:
    """A texzel://pair link opens the Phone relay page filled in, from a cold start and from a warm one (an adb VIEW intent, as a camera app sends it).

        python3 integration_test/run_on_emulator.py pair-link [emulator serial]   (the dev apk is built first: flutter build apk --debug --flavor dev)
    """
    apk = APP / "build/app/outputs/flutter-apk/app-dev-debug.apk"
    ui.adb("uninstall", PKG, check=False)
    ui.adb("install", "-g", str(apk))
    view = ["shell", "am", "start", "-a", "android.intent.action.VIEW", "-c", "android.intent.category.BROWSABLE", "-d"]
    resolved = ui.adb("shell", "cmd", "package", "query-activities", "-a", "android.intent.action.VIEW", "-c", "android.intent.category.BROWSABLE", "-d", LINK)
    assert PKG in resolved, f"no activity of {PKG} takes the link: {resolved}"
    print("manifest: the VIEW intent filter resolves to the app", flush=True)

    ui.adb("shell", "am", "force-stop", PKG)  # cold: no process, no engine
    ui.adb(*view, f"'{LINK}'")
    wait_for_text("Phone relay", "Pair this phone")
    typed = screen_text()
    assert "http://10.0.2.2:8123" in typed and "K7M2QXRT" in typed, f"the cold start link did not fill the address and the code: {typed}"
    print("COLD START: the Phone relay page opened with the address and the code filled in", flush=True)

    ui.adb("shell", "input", "keyevent", "KEYCODE_BACK")
    ui.adb("shell", "input", "keyevent", "KEYCODE_HOME")  # warm: the app is alive in the background
    time.sleep(2)
    ui.adb(*view, f"'{LINK_WARM}'")
    wait_for_text("Phone relay", "Pair this phone", wait=30)
    typed = screen_text()
    assert "https://warm.example.com" in typed and "ABCD2345" in typed, f"the warm start link did not fill the address and the code: {typed}"
    print("WARM START: the Phone relay page opened with the new address and code", flush=True)
    ui.adb("uninstall", PKG, check=False)
    print("PAIR LINK PASSED", flush=True)


def main() -> None:
    if sys.argv[1] == "pair-link":
        pair_link()
        return
    server_dir = sys.argv[1]
    serial = sys.argv[2] if len(sys.argv) > 2 else "emulator-5554"
    CACHE.mkdir(parents=True, exist_ok=True)
    work = CACHE / "server"
    shutil.rmtree(work, ignore_errors=True)  # an empty server: the same tones would otherwise be already_imported
    port = free_port()
    token_file = CACHE / "token"
    token_file.unlink(missing_ok=True)
    server = subprocess.Popen(
        ["uv", "run", "--directory", server_dir, "python", str(APP / "test/integration/serve_texzel_server.py"), str(work), str(port), str(token_file)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    try:
        for _ in range(120):
            if token_file.exists():
                break
            time.sleep(1)
        token = token_file.read_text().strip()
        url = f"http://10.0.2.2:{port}"

        ui.adb("uninstall", PKG, check=False)  # a clean install: no data, no grant
        ui.adb("shell", "input", "keyevent", "KEYCODE_BACK", check=False)
        ui.adb("shell", f"rm -rf {DEVICE_DIR}; mkdir -p {DEVICE_DIR}")
        ui.adb("logcat", "-c")

        def first(stage: str) -> None:
            if stage == "PICK":
                grant_through_picker()
            elif stage == "OBSERVER_READY":
                push("Observer 20261124_100000.wav", 440)
            elif stage == "WORKER_READY":
                push("Worker 20261124_110000.wav", 523)
                run_jobs()

        if flutter_test("first", url, token, serial, first) != 0:
            print(ui.adb("logcat", "-d", "-s", "OmiWatchFolders:*"))
            raise SystemExit("first run failed")
        log = ui.adb("logcat", "-d", "-s", "OmiWatchFolders:*")
        if "Dart scanned the watch folders" not in log:
            raise SystemExit("logcat has no 'Dart scanned the watch folders': the worker did not do the scan")
        print("logcat: the WorkManager worker ran the Dart scan", flush=True)

        # A real restart: the process dies, the installation (its data and its tree grant) stays.
        ui.adb("shell", "am", "force-stop", PKG)
        push("Restart 20261124_120000.wav", 659)
        if flutter_test("restart", url, token, serial, lambda s: None) != 0:
            raise SystemExit("restart run failed")
        print("ALL STAGES PASSED", flush=True)
    finally:
        server.kill()
        ui.adb("uninstall", PKG, check=False)


if __name__ == "__main__":
    os.environ.setdefault("TMPDIR", str(Path.home() / ".cache/texzel-w2-tmp"))
    main()
