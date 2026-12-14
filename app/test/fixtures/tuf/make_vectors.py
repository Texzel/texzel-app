#!/usr/bin/env python3
"""Makes the TUF test vectors for the app's update verifier.

    python3 test/fixtures/tuf/make_vectors.py [OUT_DIR]

Every repository here is written by the real release tool (texzel-updates, `texzel_updates.repo.Repository`) and, where the tool refuses to make a bad state
on purpose, edited with python-tuf's own Metadata API and signed again. Every key is made fresh in memory and is never written: only public metadata and
tiny target files reach OUT_DIR. After writing, each vector is also run through the reference client (`tuf.ngclient`) over the same mirrors, in the same
order, with the same clock. The script stops if python-tuf and the vector disagree, so what the Dart tests expect is what the reference client does.

Needs a Python 3.12 venv with `texzel-updates` installed (`uv pip install <path to texzel-updates>`). Set HOME to a scratch folder so nothing lands in a
real home. Output:

    OUT_DIR/root.json                the root that a client starts from (root version 1 of the base repository)
    OUT_DIR/repos/<name>/metadata/   N.root.json, N.snapshot.json, N.targets.json, timestamp.json
    OUT_DIR/repos/<name>/targets/    <dir>/<sha256>.<file name>
    OUT_DIR/vectors.json             the cases: steps (mirrors, clock, expected result), see the Dart test
    OUT_DIR/canonical.json           canonical JSON cases, written by securesystemslib

The keys are random, so a new run writes new bytes. The cases and what they expect do not change.
"""

from __future__ import annotations

import copy
import hashlib
import json
import shutil
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

from securesystemslib.formats import encode_canonical
from securesystemslib.signer import CryptoSigner
from tuf.api.exceptions import (
    BadVersionNumberError,
    DownloadError,
    DownloadLengthMismatchError,
    ExpiredMetadataError,
    LengthOrHashMismatchError,
    RepositoryError,
    UnsignedMetadataError,
)
from tuf.api.metadata import Key, MetaFile, Metadata, Role, Snapshot, Targets, Timestamp
from texzel_updates.config import Expiry
from texzel_updates.custom import TargetSpec
from texzel_updates.repo import Repository
from texzel_updates.verify import make_updater

T0 = datetime(2026, 12, 1, tzinfo=timezone.utc)
COMMIT = "0123456789abcdef0123456789abcdef01234567"


def days(n: float) -> timedelta:
    return timedelta(days=n)


def iso(t: datetime) -> str:
    return t.strftime("%Y-%m-%dT%H:%M:%SZ")


class Keys:
    """Every key of the vectors. Made in memory, never written."""

    def __init__(self) -> None:
        make = CryptoSigner.generate_ed25519
        self.root_a, self.root_b, self.root_c, self.root_d, self.root_e, self.root_f = (make() for _ in range(6))
        self.targets, self.spare, self.online, self.online2, self.stranger = (make() for _ in range(5))


class Maker:
    def __init__(self, out: Path) -> None:
        self.out = out
        self.keys = Keys()
        self.repos_dir = out / "repos"
        self.scratch = Path(tempfile.mkdtemp(prefix="tufvectors-"))
        self.vectors: list[dict] = []

    # ---------------------------------------------------------------- repositories

    def repo(self, name: str) -> Repository:
        return Repository(self.repos_dir / name, Expiry())

    def fork(self, source: str, name: str) -> Repository:
        shutil.copytree(self.repos_dir / source, self.repos_dir / name)
        return self.repo(name)

    def base_init(self, name: str) -> Repository:
        k = self.keys
        repo = self.repo(name)
        repo.init(
            root_keys=[k.root_a.public_key, k.root_b.public_key, k.root_c.public_key], root_threshold=2,
            targets_keys=[k.targets.public_key, k.spare.public_key], online_key=k.online.public_key,
            signers=[k.root_a, k.root_b, k.targets, k.online], now=T0,
        )
        return repo

    def release(self, repo: Repository, part: str, version: str, *, channel: str = "stable", board: str | None = None, requires: dict | None = None,
                security: bool = False, floor: str | None = None, file_name: str | None = None, content: bytes | None = None,
                signer: CryptoSigner | None = None, at: datetime = T0) -> str:
        """List one release. The file is tiny and says what it is. Returns the target path."""
        name = file_name or {
            "app": f"texzel-{version}.apk", "fw": f"texzel-fw-{version}.bin", "tray": f"texzel_tray-{version}-py3-none-any.whl",
        }[part]
        local = self.scratch / f"{part}-{version}" / name
        local.parent.mkdir(parents=True, exist_ok=True)
        local.write_bytes(content if content is not None else f"pretend {part} {version} bytes\n".encode() * 5)
        spec = TargetSpec(part=part, version=version, channel=channel, commit=COMMIT, board=board, requires=requires or {}, security=security, floor=floor,
                          released=at.date().isoformat(), notes=f"https://example.invalid/rel/{version}")
        staged = repo.stage(spec, local)
        repo.add_target(spec, local, target_base_url=None, check_url=staged.as_uri(), signers=[signer or self.keys.targets], now=at)
        return Repository.target_path(spec, local)

    def refresh(self, repo: Repository, at: datetime = T0) -> None:
        repo.refresh([self.keys.online], at)

    # ---------------------------------------------------------------- crafting what the tool refuses to make

    def forge_targets(self, repo: Repository, mutate, *, at: datetime = T0, signer: CryptoSigner | None = None, version: int | None = None) -> int:
        """A new targets.json with `mutate` applied, signed (by default) with the targets key. No checks. Returns its version."""
        current = repo.load("targets")
        md = Metadata[Targets].from_dict(copy.deepcopy(current.to_dict()))
        mutate(md.signed)
        md.signed.version = version if version is not None else current.signed.version + 1
        md.signed.expires = at + days(90)
        md.signatures.clear()
        md.sign(signer or self.keys.targets)
        md.to_file(str(repo.metadata_dir / f"{md.signed.version}.targets.json"))
        return md.signed.version

    def craft_top(self, repo: Repository, *, targets_version: int, snapshot_version: int, timestamp_version: int, at: datetime = T0,
                  snapshot_expires: datetime | None = None, timestamp_expires: datetime | None = None, signer: CryptoSigner | None = None,
                  snapshot_signer: CryptoSigner | None = None, timestamp_meta_snapshot_version: int | None = None, pin_snapshot: bool = False,
                  meta_extra: dict | None = None, snapshot_file_version: int | None = None) -> None:
        """Write a snapshot and a timestamp with whatever versions and times a test needs, signed with the online key (or `signer`)."""
        online = signer or self.keys.online
        meta = {"targets.json": MetaFile(version=targets_version)}
        if meta_extra is not None:
            meta = meta_extra
        snap = Metadata(Snapshot(version=snapshot_version, expires=snapshot_expires or at + days(30), meta=meta))
        snap.sign(snapshot_signer or online)
        file_version = snapshot_file_version if snapshot_file_version is not None else snapshot_version
        snap_path = repo.metadata_dir / f"{file_version}.snapshot.json"
        snap.to_file(str(snap_path))
        data = snap_path.read_bytes()
        ts_meta = MetaFile(version=timestamp_meta_snapshot_version if timestamp_meta_snapshot_version is not None else snapshot_version)
        if pin_snapshot:
            ts_meta = MetaFile(version=ts_meta.version, length=len(data), hashes={"sha256": hashlib.sha256(data).hexdigest()})
        ts = Metadata(Timestamp(version=timestamp_version, expires=timestamp_expires or at + days(7), snapshot_meta=ts_meta))
        ts.sign(online)
        ts.to_file(str(repo.metadata_dir / "timestamp.json"))

    def next_versions(self, repo: Repository) -> tuple[int, int, int]:
        return repo.load("targets").signed.version, repo.load("snapshot").signed.version, repo.load("timestamp").signed.version

    # ---------------------------------------------------------------- vectors

    def add(self, name: str, about: str, steps: list[dict], *, root: str = "root.json") -> None:
        self.vectors.append({"name": name, "about": about, "root": root, "steps": steps})

    @staticmethod
    def step(mirrors: list, now: datetime, expect: dict, **more) -> dict:
        out = {"mirrors": [m if isinstance(m, dict) else {"repo": m} for m in mirrors], "now": iso(now), "expect": expect}
        out.update(more)
        return out

    def listed(self, repo_name: str) -> list[str]:
        """The target paths the repository lists now (the newest targets.json that the newest snapshot names)."""
        return sorted(self.latest_targets(repo_name).signed.targets)

    def latest_targets(self, repo_name: str) -> Metadata:
        repo = self.repo(repo_name)
        snap = repo.load("snapshot", repo.load("timestamp").signed.snapshot_meta.version)
        return repo.load("targets", snap.signed.meta["targets.json"].version)


def build(out: Path) -> None:
    m = Maker(out)
    k = m.keys
    (out / "repos").mkdir(parents=True, exist_ok=True)

    # ---- the timeline of the base repository --------------------------------------------------------------------------------------------------------------
    old = m.base_init("old")  # targets v2, snapshot v2, timestamp v2: one stable release
    m.release(old, "app", "0.2.0", requires={"server_api": ">=1.0"})
    m.refresh(old)
    shutil.copyfile(old.metadata_dir / "1.root.json", out / "root.json")

    good = m.fork("old", "good")  # targets v6, snapshot v3, timestamp v3
    m.release(good, "app", "0.3.0", requires={"server_api": ">=1.2"})
    m.release(good, "app", "0.4.0-beta.1", channel="beta", requires={"server_api": ">=1.2"})
    m.release(good, "fw", "4.1.0", board="cv1", security=True, floor="4.1.0", requires={"proto": 1, "server_api": ">=1.2"})
    m.release(good, "tray", "0.2.0")
    m.refresh(good)
    good_paths = m.listed("good")
    good_versions = {"targets": 6, "snapshot": 3, "timestamp": 3}
    assert m.next_versions(good) == (6, 3, 3), m.next_versions(good)

    app_path = "app/stable/texzel-0.3.0.apk"
    app_hash = hashlib.sha256(("pretend app 0.3.0 bytes\n" * 5).encode()).hexdigest()
    ok_good = {"ok": True, "root_version": 1, "targets": good_paths}

    # ---- good, and the plain refusals ---------------------------------------------------------------------------------------------------------------------
    m.add("good", "A repository with all four roles: refresh works and the app file downloads and matches its signed hash and length.", [
        m.step(["good"], T0 + days(1), {**ok_good, "downloaded": {app_path: app_hash}}, download=[app_path]),
    ])
    m.add("good_twice", "The same timestamp seen twice is kept, not an error (TUF 5.4: an equal version means nothing new).", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["good"], T0 + days(2), ok_good),
    ])

    forged = m.fork("good", "forged_target")
    f = forged.targets_dir / "app/stable" / f"{app_hash}.texzel-0.3.0.apk"
    raw = bytearray(f.read_bytes())
    raw[3] ^= 0x01
    f.write_bytes(bytes(raw))
    longer = m.fork("good", "forged_target_longer")
    g = longer.targets_dir / "app/stable" / f"{app_hash}.texzel-0.3.0.apk"
    g.write_bytes(g.read_bytes() + b"x")
    m.add("forged_target_byte", "One byte of the app file changed on the mirror, same length: the hash does not match.", [
        m.step(["forged_target"], T0 + days(1), {"error": "hash"}, download=[app_path], refresh_ok=True),
    ])
    m.add("forged_target_longer", "The app file on the mirror is one byte longer than the signed length.", [
        m.step(["forged_target_longer"], T0 + days(1), {"error": "hash"}, download=[app_path], refresh_ok=True),
    ])

    # ---- rollback: targets and snapshot, and the timestamp ------------------------------------------------------------------------------------------------
    m.add("rollback_whole_repository", "The mirror goes back to an older complete signed state: timestamp v2 after the client saw v3.", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["old"], T0 + days(2), {"error": "rollback"}),
    ])
    old_snapshot_version = old.load("timestamp").signed.snapshot_meta.version
    rb_snap = m.fork("good", "rollback_snapshot_version")
    shutil.copyfile(old.metadata_dir / f"{old_snapshot_version}.snapshot.json", rb_snap.metadata_dir / f"{old_snapshot_version}.snapshot.json")
    m.craft_top(rb_snap, targets_version=2, snapshot_version=old_snapshot_version, timestamp_version=4, snapshot_file_version=old_snapshot_version)
    shutil.copyfile(old.metadata_dir / "2.targets.json", rb_snap.metadata_dir / "2.targets.json")
    m.add("rollback_snapshot_version", "A new signed timestamp (v4) names an older snapshot (v2) than the client trusts (v3).", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["rollback_snapshot_version"], T0 + days(2), {"error": "rollback"}),
    ])
    rb_tg = m.fork("good", "rollback_targets_version")
    m.craft_top(rb_tg, targets_version=2, snapshot_version=4, timestamp_version=4)
    shutil.copyfile(old.metadata_dir / "2.targets.json", rb_tg.metadata_dir / "2.targets.json")
    m.add("rollback_targets_version", "A new signed snapshot (v4) lists targets v2 where the client trusts targets v6.", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["rollback_targets_version"], T0 + days(2), {"error": "rollback"}),
    ])
    m.add("rollback_ignored_by_next_mirror", "The first mirror serves the old state, the second is current: the client uses the second.", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["old", "good"], T0 + days(2), ok_good),
    ])

    # ---- expiry: all four roles ---------------------------------------------------------------------------------------------------------------------------
    m.add("expired_timestamp", "The timestamp lives 7 days: fine on day 6, expired on day 8.", [
        m.step(["good"], T0 + days(6), ok_good),
        m.step(["good"], T0 + days(8), {"error": "expired"}),
    ])
    m.add("expired_timestamp_first_contact", "A client with no earlier state also refuses an expired timestamp.", [m.step(["good"], T0 + days(8), {"error": "expired"})])
    exp_snap = m.fork("good", "expired_snapshot")
    m.craft_top(exp_snap, targets_version=6, snapshot_version=3, timestamp_version=4, at=T0 + days(31), snapshot_expires=T0 + days(30), snapshot_file_version=3)
    m.add("expired_snapshot", "A fresh timestamp points at a snapshot that expired a day ago.", [m.step(["expired_snapshot"], T0 + days(31), {"error": "expired"})])
    exp_tg = m.fork("good", "expired_targets")
    m.craft_top(exp_tg, targets_version=6, snapshot_version=4, timestamp_version=4, at=T0 + days(91))
    m.add("expired_targets", "Fresh snapshot and timestamp over a targets.json that expired after 90 days.", [m.step(["expired_targets"], T0 + days(91), {"error": "expired"})])
    m.add("expired_root", "The root lives a year: a client refuses everything after it, even with a fresh timestamp.", [
        m.step(["good"], T0 + days(366), {"error": "expired"}),
    ])

    # ---- root rotation chain v1 -> v2 -> v3 with 2 of 3 ---------------------------------------------------------------------------------------------------
    rot = m.fork("good", "rotation_chain")
    rot.rotate("root", [k.root_a, k.root_b], T0, add=k.root_d.public_key, remove=k.root_c.public_key.keyid)  # v2: A, B, D

    def v3(root) -> None:  # B, D, E for root, and the old targets key is gone: only the spare signs targets
        root.add_key(k.root_e.public_key, "root")
        root.revoke_key(k.root_a.public_key.keyid, "root")
        root.revoke_key(k.targets.public_key.keyid, "targets")
        root.keys.pop(k.root_a.public_key.keyid, None)
        root.keys.pop(k.targets.public_key.keyid, None)

    rot._next_root(v3, [k.root_b, k.root_d], T0)  # v3 needs 2 of (A, B, D) and 2 of (B, D, E): B and D
    m.release(rot, "app", "0.5.0", signer=k.spare, requires={"server_api": ">=1.2"})
    m.refresh(rot)
    rot_paths = m.listed("rotation_chain")
    ok_rot = {"ok": True, "root_version": 3, "targets": rot_paths}
    assert "app/stable/texzel-0.5.0.apk" in rot_paths
    m.add("rotation_chain", "The client has root v1 only. It follows v2 (C swapped for D, signed by A and B) and v3 (A swapped for E and the old targets key removed, signed by B and D).", [
        m.step(["rotation_chain"], T0 + days(1), ok_rot),
    ])
    m.add("rotation_progressive", "A client that already trusts the good repository (root v1) later meets the repository at root v3.", [
        m.step(["good"], T0 + days(1), ok_good),
        m.step(["rotation_chain"], T0 + days(2), ok_rot),
    ])
    stale = m.fork("rotation_chain", "rotation_old_targets_key")
    tv = m.forge_targets(stale, lambda t: t.targets.pop("app/stable/texzel-0.5.0.apk", None), at=T0, signer=k.targets)
    m.craft_top(stale, targets_version=tv, snapshot_version=4, timestamp_version=5, snapshot_file_version=4)
    m.add("rotation_old_targets_key_refused", "After v3 the old targets key is no longer trusted: a targets.json it signs is refused.", [
        m.step(["rotation_old_targets_key"], T0 + days(1), {"error": "unsigned"}),
    ])

    # root v2 that must be refused
    def pending_to_live(repo: Repository, rename_to: str | None = None) -> Metadata:
        pending = repo.pending_dir / "root.json"
        md = Metadata.from_file(str(pending))
        shutil.copyfile(pending, repo.metadata_dir / (rename_to or f"{md.signed.version}.root.json"))
        pending.unlink()
        repo.pending_dir.rmdir()
        return md

    one = m.fork("good", "root_v2_one_signature")
    one.renew_root([k.root_a], T0)  # only root key A signs: 1 of 2 (the tool keeps it as pending)
    pending_to_live(one)
    m.add("root_v2_one_signature", "Root v2 carries one valid signature of the 2 that the threshold needs: refused.", [
        m.step(["root_v2_one_signature"], T0 + days(1), {"error": "unsigned"}),
    ])
    dup = m.fork("good", "root_v2_duplicate_signature")
    dup.renew_root([k.root_a], T0)
    md = pending_to_live(dup)
    raw = json.loads((dup.metadata_dir / "2.root.json").read_text())
    raw["signatures"].append(copy.deepcopy(raw["signatures"][0]))
    (dup.metadata_dir / "2.root.json").write_text(json.dumps(raw))
    m.add("root_v2_duplicate_signature", "Root v2 repeats the one signature of key A to look like two: refused.", [
        m.step(["root_v2_duplicate_signature"], T0 + days(1), {"error": "malformed"}),
    ])
    selfless = m.fork("good", "root_v2_not_signed_by_new_keys")

    def new_root_keys(root) -> None:
        for key in (k.root_d, k.root_e, k.root_f):
            root.keys[key.public_key.keyid] = key.public_key
        root.roles["root"] = Role([k.root_d.public_key.keyid, k.root_e.public_key.keyid, k.root_f.public_key.keyid], 2)

    selfless._next_root(new_root_keys, [k.root_a, k.root_b], T0)  # old keys sign, the new keys do not
    pending_to_live(selfless)
    m.add("root_v2_not_signed_by_new_keys", "Root v2 names new root keys D, E and F and is signed by the old keys only (not by itself): refused.", [
        m.step(["root_v2_not_signed_by_new_keys"], T0 + days(1), {"error": "unsigned"}),
    ])
    skip = m.fork("good", "root_version_skip")
    skip.renew_root([k.root_a, k.root_b], T0)  # v2 and v3, both signed by the real root keys
    skip.renew_root([k.root_a, k.root_b], T0)
    shutil.copyfile(skip.metadata_dir / "3.root.json", skip.metadata_dir / "2.root.json")
    (skip.metadata_dir / "3.root.json").unlink()
    m.add("root_version_skip", "The file 2.root.json holds root v3: root versions must go up by exactly one.", [
        m.step(["root_version_skip"], T0 + days(1), {"error": "rollback"}),
    ])
    exp_mid = m.fork("good", "root_expired_intermediate")
    exp_mid.rotate("root", [k.root_a, k.root_b], T0 - days(400), add=k.root_d.public_key, remove=k.root_c.public_key.keyid)  # v2 expired 35 days before T0
    exp_mid._next_root(lambda r: None, [k.root_a, k.root_b], T0)  # v3 valid
    m.refresh(exp_mid)
    m.add("root_expired_intermediate_ok", "Root v2 has expired but v3 has not: only the final root's expiry counts (TUF 5.3.10).", [
        m.step(["root_expired_intermediate"], T0 + days(1), {"ok": True, "root_version": 3, "targets": good_paths}),
    ])

    # fast forward attack recovery (TUF 5.3.11): the online key is replaced, so old timestamp and snapshot versions are forgotten
    ff = m.fork("good", "fast_forward_recovery")
    for _ in range(4):
        m.refresh(ff)  # timestamp v7, snapshot v7
    assert m.next_versions(ff) == (6, 7, 7), m.next_versions(ff)

    def new_online(root) -> None:
        for role in ("snapshot", "timestamp"):
            root.roles[role] = Role([k.online2.public_key.keyid], 1)
        root.keys[k.online2.public_key.keyid] = k.online2.public_key
        root.keys.pop(k.online.public_key.keyid, None)

    ff._next_root(new_online, [k.root_a, k.root_b], T0)
    m.craft_top(ff, targets_version=6, snapshot_version=1, timestamp_version=1, signer=k.online2)  # the new key starts again at 1
    ff_old = m.fork("good", "fast_forward_before")
    for _ in range(4):
        m.refresh(ff_old)
    m.add("fast_forward_recovery", "The client saw timestamp v7. Root v2 then replaces the online key, and the new timestamp and snapshot start again at v1: accepted.", [
        m.step(["fast_forward_before"], T0 + days(1), {"ok": True, "root_version": 1, "targets": good_paths}),
        m.step(["fast_forward_recovery"], T0 + days(2), {"ok": True, "root_version": 2, "targets": good_paths}),
    ])

    # ---- timestamp, snapshot and targets faults -----------------------------------------------------------------------------------------------------------
    bad_ts = m.fork("good", "timestamp_other_key")
    m.craft_top(bad_ts, targets_version=6, snapshot_version=3, timestamp_version=4, signer=k.stranger, snapshot_file_version=3)
    bad_ts_sig = m.fork("good", "snapshot_other_key")
    m.craft_top(bad_ts_sig, targets_version=6, snapshot_version=3, timestamp_version=4, snapshot_signer=k.stranger, snapshot_file_version=3)
    m.add("timestamp_signed_by_other_key", "The timestamp is signed by a key that root does not list.", [m.step(["timestamp_other_key"], T0 + days(1), {"error": "unsigned"})])
    m.add("snapshot_signed_by_other_key", "The snapshot is signed by a key that root does not list.", [m.step(["snapshot_other_key"], T0 + days(1), {"error": "unsigned"})])
    wrong_type = m.fork("good", "timestamp_wrong_type")
    shutil.copyfile(wrong_type.metadata_dir / "3.snapshot.json", wrong_type.metadata_dir / "timestamp.json")
    m.add("timestamp_wrong_type", "timestamp.json holds a snapshot: the role type does not match.", [m.step(["timestamp_wrong_type"], T0 + days(1), {"error": "malformed"})])
    snap_ver = m.fork("good", "snapshot_version_mismatch")
    m.craft_top(snap_ver, targets_version=6, snapshot_version=9, timestamp_version=4, snapshot_file_version=3, timestamp_meta_snapshot_version=3)
    m.add("snapshot_version_mismatch", "The timestamp names snapshot v3 but the file 3.snapshot.json is v9.", [m.step(["snapshot_version_mismatch"], T0 + days(1), {"error": "rollback"})])
    snap_no_t = m.fork("good", "snapshot_without_targets")
    m.craft_top(snap_no_t, targets_version=6, snapshot_version=4, timestamp_version=4, meta_extra={"other.json": MetaFile(version=1)})
    m.add("snapshot_without_targets", "The snapshot has no entry for targets.json.", [m.step(["snapshot_without_targets"], T0 + days(1), {"error": "inconsistent"})])
    pinned = m.fork("good", "snapshot_pinned_by_timestamp")
    m.craft_top(pinned, targets_version=6, snapshot_version=4, timestamp_version=4, pin_snapshot=True)
    m.add("snapshot_hash_in_timestamp_ok", "The timestamp carries the length and SHA-256 of the snapshot and they match.", [
        m.step(["snapshot_pinned_by_timestamp"], T0 + days(1), {"ok": True, "root_version": 1, "targets": good_paths}),
    ])
    pinned_bad = m.fork("snapshot_pinned_by_timestamp", "snapshot_pinned_wrong")
    p = pinned_bad.metadata_dir / "4.snapshot.json"
    p.write_bytes(p.read_bytes().replace(b"1", b"1", 1) + b" ")  # same JSON, one byte longer: the pinned length and hash no longer match
    m.add("snapshot_hash_in_timestamp_bad", "The timestamp pins the snapshot by hash and length and the mirror's file differs.", [
        m.step(["snapshot_pinned_wrong"], T0 + days(1), {"error": "hash"}),
    ])
    tg_ver = m.fork("good", "targets_version_mismatch")
    wrong = m.forge_targets(tg_ver, lambda t: None, version=7)
    m.craft_top(tg_ver, targets_version=6, snapshot_version=4, timestamp_version=4)
    shutil.copyfile(tg_ver.metadata_dir / "7.targets.json", tg_ver.metadata_dir / "6.targets.json")
    m.add("targets_version_mismatch", "The snapshot lists targets v6 but the file 6.targets.json is v7.", [m.step(["targets_version_mismatch"], T0 + days(1), {"error": "rollback"})])
    tg_key = m.fork("good", "targets_signed_by_online_key")
    m.forge_targets(tg_key, lambda t: None, signer=k.online)
    m.craft_top(tg_key, targets_version=7, snapshot_version=4, timestamp_version=4)
    m.add("targets_signed_by_online_key", "targets.json is signed with the online key, which only snapshot and timestamp may use.", [
        m.step(["targets_signed_by_online_key"], T0 + days(1), {"error": "unsigned"}),
    ])

    # ---- the Texzel custom fields and channels ------------------------------------------------------------------------------------------------------------
    sel = m.fork("good", "custom_fields")

    def odd(targets: Targets) -> None:
        def put(path: str, texzel: dict, content: bytes = b"odd file\n") -> None:
            info = copy.deepcopy(targets.targets["app/stable/texzel-0.3.0.apk"])
            info.path = path
            sha = hashlib.sha256(content).hexdigest()
            info.length, info.hashes = len(content), {"sha256": sha}
            info.unrecognized_fields["custom"] = {"texzel": texzel}
            targets.targets[path] = info
            staged = sel.targets_dir / path.rpartition("/")[0] / f"{sha}.{path.rpartition('/')[2]}"
            staged.parent.mkdir(parents=True, exist_ok=True)
            staged.write_bytes(content)

        base = {"part": "app", "released": "2026-12-01", "security": False, "requires": {}, "commit": COMMIT}
        put("app/stable/texzel-0.6.0-beta.1.apk", {**base, "version": "0.6.0-beta.1", "channel": "stable"})  # a beta in the stable folder
        put("app/stable/texzel-0.7.0.apk", {**base, "version": "0.7.0", "channel": "beta"})  # custom says beta, folder says stable
        put("app/stable/texzel-0.8.0.apk", {**base, "version": "0.8.0", "channel": "stable", "requires": {"server_api": ">=9.0"}})
        put("app/stable/texzel-0.9.1.apk", {**base, "version": "0.9.0", "channel": "stable"})  # the file name says another version
        put("app/stable/texzel-1.0.0.apk", {**base, "part": "tray", "version": "1.0.0", "channel": "stable"})  # another part in an app path
        put("app/dev/texzel-1.1.0-dev.1.apk", {**base, "version": "1.1.0-dev.1", "channel": "dev"})

    m.forge_targets(sel, odd)
    m.refresh(sel)
    sel_paths = m.listed("custom_fields")
    selects = [
        {"channel": "stable", "installed": "0.2.0", "server_api": "1.2", "expect": {"version": "0.3.0", "path": app_path}},
        {"channel": "stable", "installed": "0.2.0", "server_api": None, "expect": {"version": "0.8.0", "path": "app/stable/texzel-0.8.0.apk"}},
        {"channel": "stable", "installed": "0.3.0", "server_api": "1.2", "expect": {"version": None, "held": "0.8.0"}},
        {"channel": "beta", "installed": "0.2.0", "server_api": "1.2", "expect": {"version": "0.4.0-beta.1", "path": "app/beta/texzel-0.4.0-beta.1.apk"}},
        {"channel": "beta", "installed": "0.4.0-beta.1", "server_api": "1.2", "expect": {"version": None, "held": "0.8.0"}},
    ]
    m.add("custom_fields_and_channels", "Targets of other parts, other channels, wrong labels and a release that needs a newer server: stable never takes a suffixed version, beta takes the highest of both.", [
        m.step(["custom_fields"], T0 + days(1), {"ok": True, "root_version": 1, "targets": sel_paths}, select=selects),
    ])
    only_beta = m.base_init("only_beta")
    m.release(only_beta, "app", "0.4.0-beta.1", channel="beta")
    m.refresh(only_beta)
    m.add("only_a_beta_exists", "The repository has a beta release and nothing stable: a stable client is offered nothing, a beta client is offered the beta.", [
        m.step(["only_beta"], T0 + days(1), {"ok": True, "root_version": 1, "targets": m.listed("only_beta")}, select=[
            {"channel": "stable", "installed": "0.2.0", "server_api": None, "expect": {"version": None}},
            {"channel": "beta", "installed": "0.2.0", "server_api": None, "expect": {"version": "0.4.0-beta.1", "path": "app/beta/texzel-0.4.0-beta.1.apk"}},
            {"channel": "beta", "installed": "0.4.0-beta.1", "server_api": None, "expect": {"version": None}},
        ]),
    ])

    # ---- mirrors ------------------------------------------------------------------------------------------------------------------------------------------
    m.add("mirror_one_down", "The first mirror is down: the second one answers and everything verifies.", [
        m.step([{"repo": "good", "down": True}, "good"], T0 + days(1), {**ok_good, "downloaded": {app_path: app_hash}}, download=[app_path]),
    ])
    m.add("mirror_all_down", "Every mirror is down: no answer, and the reason is that nothing could be reached.", [
        m.step([{"repo": "good", "down": True}, {"repo": "good", "down": True}], T0 + days(1), {"error": "unreachable"}),
    ])
    m.add("mirror_forges_file_next_is_true", "The first mirror serves a changed app file, the second the real one: the file comes from the second.", [
        m.step(["forged_target", "good"], T0 + days(1), {**ok_good, "downloaded": {app_path: app_hash}}, download=[app_path]),
    ])
    m.add("mirror_missing_metadata_then_good", "The first mirror has an empty repository folder (404 everywhere): the second one answers.", [
        m.step([{"repo": None}, "good"], T0 + days(1), ok_good),
    ])

    # ---- write the manifest, check every vector with python-tuf, clean up ----------------------------------------------------------------------------------
    (out / "vectors.json").write_text(json.dumps({"format": 1, "t0": iso(T0), "vectors": m.vectors}, indent=1) + "\n")
    write_canonical(out / "canonical.json")
    check_with_reference(m)
    shutil.rmtree(m.scratch, ignore_errors=True)
    sizes = sum(p.stat().st_size for p in out.rglob("*") if p.is_file())
    print(f"wrote {len(m.vectors)} vectors, {len(list((out / 'repos').iterdir()))} repositories, {sizes // 1024} KiB to {out}")


# ---------------------------------------------------------------------------------------------------------------------------------------------------------
# canonical JSON, as securesystemslib writes it (python-tuf signs exactly these bytes)


def write_canonical(path: Path) -> None:
    cases = [
        {"a": 1},
        {"b": [1, 2, {"z": None, "y": True, "x": False}], "a": "text"},
        {},
        [],
        {"k": [], "j": {}},
        "plain",
        'quote " and backslash \\ and slash / and tab \t and newline \n',
        "café € ü \U0001f600",
        {"é": 1, "e": 2, "￿": 3, "\U00010000": 4, "ﬁ": 5},
        {"B": 1, "a": 2, "A": 3, "_": 4, "0": 5},
        [0, -1, 9007199254740993, -9007199254740993],
        {"nested": {"deep": {"deeper": [[], [[]], {"a": []}]}}},
        "\u0000\u001f\u007f\u0080",
    ]
    out = []
    for value in cases:
        text = json.dumps(value, ensure_ascii=True)
        out.append({"json": text, "canonical_hex": encode_canonical(value).encode("utf-8").hex()})
    path.write_text(json.dumps({"cases": out}, indent=1) + "\n")


# ---------------------------------------------------------------------------------------------------------------------------------------------------------
# the reference client


def kind_of(exc: Exception) -> str:
    if isinstance(exc, ExpiredMetadataError):
        return "expired"
    if isinstance(exc, BadVersionNumberError):
        return "rollback"
    if isinstance(exc, UnsignedMetadataError):
        return "unsigned"
    if isinstance(exc, (LengthOrHashMismatchError, DownloadLengthMismatchError)):
        return "hash"
    if isinstance(exc, DownloadError):
        return "unreachable"
    if isinstance(exc, RepositoryError):
        text = str(exc)
        listed_gone = "does not contain information" in text or "missing info" in text or "not part of snapshot" in text
        return "inconsistent" if listed_gone else "malformed"
    raise exc


class ReferenceFetcher:
    """Serves a repository folder as the mirror would: 404 for a missing file, 503 for a mirror that is down."""

    def __new__(cls, base: Path | None, down: bool):
        from tuf.api.exceptions import DownloadHTTPError
        from tuf.ngclient import FetcherInterface

        class F(FetcherInterface):
            def _fetch(self, url: str):
                if down:
                    raise DownloadHTTPError(f"{url} answered 503", 503)
                rel = url.partition("mirror/")[2]
                path = None if base is None else base / rel
                if path is None or not path.is_file():
                    raise DownloadHTTPError(f"{url} not found", 404)
                yield path.read_bytes()

        return F()


def reference_step(m: Maker, vector: dict, step: dict, cache: Path, root: Path) -> dict:
    """What python-tuf makes of one step: the first mirror that works wins. Errors rank as in the Dart client: unreachable, then unreadable, then refusals."""
    worst = None
    rank = {"unreachable": 0, "malformed": 1}
    for index, mirror in enumerate(step["mirrors"]):
        base = None if mirror.get("repo") is None else m.repos_dir / mirror["repo"]
        updater = make_updater_for(base, bool(mirror.get("down")), root, cache)
        try:
            now = datetime.strptime(step["now"], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
            updater._trusted_set.reference_time = now
            updater.refresh()
            listed = Metadata.from_file(str(cache / "metadata" / "targets.json")).signed.targets
            downloaded = {}
            for path in step.get("download", []):
                info = updater.get_targetinfo(path)
                if info is None:
                    raise RepositoryError(f"{path} is not listed")
                dest = cache / "dl" / Path(path).name
                dest.parent.mkdir(parents=True, exist_ok=True)
                updater.download_target(info, filepath=str(dest))
                downloaded[path] = hashlib.sha256(dest.read_bytes()).hexdigest()
            root_md = Metadata.from_file(str(cache / "metadata" / "root.json"))
            result = {"ok": True, "root_version": root_md.signed.version, "targets": sorted(listed)}
            if downloaded:
                result["downloaded"] = downloaded
            return result
        except (RepositoryError, DownloadError) as exc:
            err = kind_of(exc)
            if worst is None or rank.get(err, 2) > rank.get(worst, 2):
                worst = err
    return {"error": worst}


def make_updater_for(base: Path | None, down: bool, root: Path, cache: Path):
    from tuf.ngclient import Updater

    metadata_dir = cache / "metadata"
    metadata_dir.mkdir(parents=True, exist_ok=True)
    return Updater(
        metadata_dir=str(metadata_dir), metadata_base_url="http://mirror/metadata/", target_dir=str(cache / "targets"),
        target_base_url="http://mirror/targets/", fetcher=ReferenceFetcher(base, down), bootstrap=Path(root).read_bytes(),
    )


def check_with_reference(m: Maker) -> None:
    bad = []
    for vector in m.vectors:
        cache = m.scratch / "ref" / vector["name"]
        cache.mkdir(parents=True)
        root = m.out / vector["root"]
        for number, step in enumerate(vector["steps"], 1):
            got = reference_step(m, vector, step, cache, root)
            ok = got.get("error") == step["expect"].get("error") if "error" in step["expect"] else (
                got.get("ok") and all(got.get(key) == step["expect"][key] for key in ("root_version", "targets")) and
                all(got.get("downloaded", {}).get(p) == h for p, h in step["expect"].get("downloaded", {}).items())
            )
            if not ok:
                bad.append(f"{vector['name']} step {number}: python-tuf gave {got}, the vector says {step['expect']}")
    if bad:
        print("\n".join(bad), file=sys.stderr)
        raise SystemExit("python-tuf and the vectors disagree. Fix make_vectors.py, not the Dart test.")
    print(f"python-tuf agrees with all {sum(len(v['steps']) for v in m.vectors)} steps")


if __name__ == "__main__":
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(__file__).resolve().parent
    for stale in ("repos", "root.json", "vectors.json", "canonical.json"):
        path = target / stale
        shutil.rmtree(path) if path.is_dir() else path.unlink(missing_ok=True)
    build(target)
