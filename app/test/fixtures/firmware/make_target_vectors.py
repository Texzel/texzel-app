#!/usr/bin/env python3
"""Makes the signed release list that the firmware relay tests read.

    python3 test/fixtures/firmware/make_target_vectors.py [OUT_DIR]

The list is written by the real release tool (texzel-updates), through the same `Maker` as the TUF vectors (`test/fixtures/tuf/make_vectors.py`, which has
the notes on the Python 3.12 venv, `HOME` and the keys: every key is made fresh in memory and is never written). It lists three firmware images:

    fw/xiao_sense/stable/texzel-fw-0.2.0.bin   the very image of `server_firmware.json` (so the TUF hash, the owner manifest and the hash in `update_mode`
                                               are the same bytes), for the board that the relay tests use
    fw/cv1/stable/texzel-fw-4.1.0.bin          an image for another board
    fw/cv1/stable/texzel-fw-4.2.0.bin          a second image of that board

Needs `server_firmware.json` next to this file (see `make_server_vectors.py`). Output:

    OUT_DIR/root.json                the root a client starts from
    OUT_DIR/repos/fw/metadata/       N.root.json, N.snapshot.json, N.targets.json, timestamp.json
    OUT_DIR/repos/fw/targets/        <dir>/<sha256>.<file name>
"""

from __future__ import annotations

import json
import shutil
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "tuf"))

from make_vectors import Maker  # noqa: E402

CV1_A = b"texzel firmware image for the board cv1, version 4.1.0\n" * 4
CV1_B = b"texzel firmware image for the board cv1, version 4.2.0\n" * 4


def build(out: Path) -> None:
    server = json.loads((HERE / "server_firmware.json").read_text())
    image = bytes.fromhex(server["image_hex"])
    m = Maker(out)
    repo = m.base_init("fw")
    m.release(repo, "fw", server["version"], board=server["board"], content=image)
    m.release(repo, "fw", "4.1.0", board="cv1", content=CV1_A)
    m.release(repo, "fw", "4.2.0", board="cv1", content=CV1_B)
    m.refresh(repo)
    shutil.copyfile(repo.metadata_dir / "1.root.json", out / "root.json")
    print("listed:", ", ".join(m.listed("fw")))


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "tuf"
    for stale in ("repos", "root.json"):
        path = target / stale
        shutil.rmtree(path) if path.is_dir() else path.unlink(missing_ok=True)
    build(target)
