"""Runs integration_test/relay_device_test.dart on a booted Android emulator.

    python3 integration_test/run_relay_on_emulator.py <texzel-server checkout> [emulator serial]

The Texzel server is not public yet. This needs a checkout of it, and the tests that use it are skipped without it (`bash test.sh` runs `test/unit/` only).

It starts a throwaway texzel-server on the host (an empty temp folder under ~/.cache), asks it for a pairing code the way the Add a phone dialog does
(POST /api/v1/relays/pair-code with the owner token), and runs the test with the address (10.0.2.2 is the host as the emulator sees it) and the code.
The test pairs over a real socket, reports, uploads a memo and a segment from a simulated wearable, and checks the server's answers. Afterwards this
script checks the same facts on the server side: the relay is registered, the recording is closed.
"""

import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

APP = Path(__file__).resolve().parent.parent
FLUTTER = os.environ.get("FLUTTER", "flutter")
CACHE = Path.home() / ".cache/texzel-wp29-device"


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def call(url: str, token: str, method: str = "GET", body: dict | None = None) -> dict:
    req = urllib.request.Request(url, method=method, data=None if body is None else json.dumps(body).encode(), headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as r:
        return json.loads(r.read())


def main() -> None:
    server_dir = sys.argv[1]
    serial = sys.argv[2] if len(sys.argv) > 2 else "emulator-5554"
    CACHE.mkdir(parents=True, exist_ok=True)
    work = CACHE / "server"
    shutil.rmtree(work, ignore_errors=True)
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
        host = f"http://127.0.0.1:{port}"
        for _ in range(120):  # the token is written before the server listens
            try:
                urllib.request.urlopen(f"{host}/healthz", timeout=2).read()
                break
            except OSError:
                time.sleep(1)
        code = call(f"{host}/api/v1/relays/pair-code", token, "POST")["code"]
        call(f"{host}/api/v1/recording-rules", token, "PUT", {"silence_s": 300, "min_speech_s": 5})  # the owner changed the rules on the server before the phone reported
        print("pairing code made:", code, flush=True)
        proc = subprocess.run(
            [
                FLUTTER, "drive", "--driver=test_driver/integration_test.dart", "--target=integration_test/relay_device_test.dart", "-d", serial, "--flavor", "dev", "--no-pub",
                f"--dart-define=SERVER_URL=http://10.0.2.2:{port}", f"--dart-define=PAIR_CODE={code}", f"--dart-define=OWNER_TOKEN={token}",
            ],
            cwd=APP, capture_output=True, text=True,
        )
        for line in proc.stdout.splitlines():
            if re.search(r"STAGE:|\[E\]|Some tests failed|All tests passed", line):
                print(line.rstrip(), flush=True)
        if proc.returncode != 0:
            print("\n".join((proc.stdout + proc.stderr).splitlines()[-80:]))
            raise SystemExit("the emulator run failed")
        devices = call(f"{host}/api/v1/devices", token)
        assert "dk2-emu" in json.dumps(devices), "the server device list has no dk2-emu"
        chunks = call(f"{host}/api/v1/recordings/dk2-emu-m1/chunks", token)
        assert chunks.get("complete") is True, chunks
        print("server side: the recorder is listed and the memo recording is complete", flush=True)
        print("ALL STAGES PASSED", flush=True)
    finally:
        server.kill()


if __name__ == "__main__":
    os.environ.setdefault("TMPDIR", str(Path.home() / ".cache/texzel-w2-tmp"))
    main()
