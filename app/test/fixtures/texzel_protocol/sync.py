"""Copy the relay protocol's shared fixtures and JSON schemas from a texzel-proto checkout, so the app's tests run the same files the server and the firmware do.

    python3 test/fixtures/texzel_protocol/sync.py [--check] [<texzel-proto checkout>]

The tag that the copy must come from is in `PROTOCOL_VERSION` (next to this file). With a checkout, the script refuses one that is not at that tag. With no
checkout, it fetches the tag from the texzel-proto repository into a temporary folder (it needs access to the repository).

`--check` changes nothing: it exits 0 when the copy is the same files, byte for byte, and 1 when it is not.

Nothing here is edited by hand: run it again after the pin in PROTOCOL_VERSION moves, and the tests say what moved.
"""

import argparse
import filecmp
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = "https://github.com/Texzel/texzel-proto.git"
SOURCES = {"fixtures": Path("src/texzel_proto/fixtures"), "schemas": Path("src/texzel_proto/schemas")}


def pinned_tag() -> str:
    return (HERE / "PROTOCOL_VERSION").read_text().strip()


def git(*args: str) -> str:
    return subprocess.run(["git", *args], capture_output=True, text=True, check=True).stdout.strip()


def check_tag(checkout: Path, tag: str) -> None:
    """Fail unless the checkout is at the commit that the tag names."""
    head = git("-C", str(checkout), "rev-parse", "HEAD^{commit}")
    want = git("-C", str(checkout), "rev-parse", f"refs/tags/{tag}^{{commit}}")
    if head != want:
        sys.exit(f"{checkout} is at {head[:12]}, not at {tag} ({want[:12]}). Check out the tag, or move PROTOCOL_VERSION.")


def files_of(folder: Path) -> set[str]:
    return {p.relative_to(folder).as_posix() for p in folder.rglob("*") if p.is_file() and "__pycache__" not in p.parts}


def differences(src: Path, dest: Path) -> list[str]:
    """What a sync would change: a file the copy lacks, has too many of, or holds with other bytes."""
    found = []
    have = files_of(dest) if dest.exists() else set()
    want = files_of(src)
    found += [f"missing: {dest.name}/{f}" for f in sorted(want - have)]
    found += [f"extra: {dest.name}/{f}" for f in sorted(have - want)]
    found += [f"differs: {dest.name}/{f}" for f in sorted(want & have) if not filecmp.cmp(src / f, dest / f, shallow=False)]
    return found


def run(checkout: Path, check: bool) -> int:
    problems = []
    for name, sub in SOURCES.items():
        src = checkout / sub
        if not src.is_dir():
            sys.exit(f"no {name} at {src}")
        problems += differences(src, HERE / name)
        if not check:
            out = HERE / name
            if out.exists():
                shutil.rmtree(out)
            shutil.copytree(src, out, ignore=shutil.ignore_patterns("__pycache__"))
    if check:
        print("\n".join(problems) if problems else f"the copy is {pinned_tag()}, byte for byte")
        return 1 if problems else 0
    print("copied", sum(1 for _ in HERE.rglob("*.json")), "json files and", sum(1 for _ in HERE.rglob("*.tsv")), "tables from", pinned_tag())
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("checkout", nargs="?", type=Path, help="a texzel-proto checkout at the tag of PROTOCOL_VERSION (default: fetch the tag)")
    ap.add_argument("--check", action="store_true", help="change nothing; exit 1 when the copy differs from the tag")
    args = ap.parse_args()
    tag = pinned_tag()
    if args.checkout is not None:
        checkout = args.checkout.expanduser().resolve()
        check_tag(checkout, tag)
        return run(checkout, args.check)
    with tempfile.TemporaryDirectory() as tmp:
        checkout = Path(tmp) / "texzel-proto"
        subprocess.run(["git", "clone", "-q", "--depth", "1", "--branch", tag, REPO, str(checkout)], check=True)
        return run(checkout, args.check)


if __name__ == "__main__":
    sys.exit(main())
