"""Starts a real Texzel server on 127.0.0.1 for the app's integration test.

The Texzel server is not public yet. This needs a checkout of it, and the tests that use it are skipped without it (`bash test.sh` runs `test/unit/` only).

Usage (from the texzel-server checkout, so its dependencies and package are found):

    uv run --directory <texzel server checkout> python <this file> <empty folder> <port> <token file>

It makes a database and data folder under the empty folder, creates one API token, writes the
token to the token file, and serves until it is killed. Nothing here touches a live server or
real data: every path is under the folder it is given.
"""

import sys
from pathlib import Path

import uvicorn

from texzel_server import auth
from texzel_server.app import create_app
from texzel_server.config import Config
from texzel_server.db import make_sessionmaker


def main() -> None:
    root, port, token_file = Path(sys.argv[1]), int(sys.argv[2]), Path(sys.argv[3])
    data = root / "data"
    data.mkdir(parents=True, exist_ok=True)
    vault = root / "vault"
    vault.mkdir(parents=True, exist_ok=True)
    cfg = Config(
        data_dir=str(data),
        database_url=f"sqlite:///{data}/app-integration.db",
        endpoints=[{"name": "speech", "protocol": "openai-audio", "url": "http://speech.invalid", "model": "auto", "pool": "gpu"}],
        stages={"transcribe": "speech"},
        obsidian={"vault": str(vault), "public_url": f"http://127.0.0.1:{port}"},
        auth={"secret": "app-integration-secret"},
        timezone="UTC",
    )
    sessions = make_sessionmaker(cfg.database_url)
    with sessions() as s:
        token = auth.create_token(s, "app integration test")
    token_file.write_text(token)
    # No workers: the test is about upload, resume and close, not about transcription.
    uvicorn.run(create_app(cfg, sessions, start_workers=False), host="127.0.0.1", port=port, log_level="warning")


if __name__ == "__main__":
    main()
