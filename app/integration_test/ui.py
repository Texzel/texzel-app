"""Tiny uiautomator helpers for driving the system folder picker over adb (no Appium)."""

import os
import re
import subprocess
import time
import xml.etree.ElementTree as ET

ADB = os.environ.get("ADB", "adb")


def adb(*args: str, check: bool = True) -> str:
    return subprocess.run([ADB, *args], capture_output=True, text=True, check=check).stdout


def nodes() -> list[dict]:
    xml = adb("exec-out", "uiautomator", "dump", "/dev/tty", check=False)
    start = xml.find("<?xml")
    end = xml.rfind("</hierarchy>")
    if start < 0 or end < 0:
        return []
    out = []
    for n in ET.fromstring(xml[start : end + len("</hierarchy>")]).iter("node"):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get("bounds", ""))
        if not m:
            continue
        x1, y1, x2, y2 = map(int, m.groups())
        out.append(
            {
                "text": n.get("text", ""),
                "desc": n.get("content-desc", ""),
                "rid": n.get("resource-id", ""),
                "pkg": n.get("package", ""),
                "center": ((x1 + x2) // 2, (y1 + y2) // 2),
                "clickable": n.get("clickable") == "true",
            }
        )
    return out


def find(label: str) -> dict | None:
    """A node whose text, content description or resource id ends with [label]."""
    for n in nodes():
        if label in (n["text"], n["desc"]) or n["rid"].endswith(label):
            return n
    return None


def tap(label: str, wait: float = 20.0) -> None:
    end = time.time() + wait
    while time.time() < end:
        n = find(label)
        if n:
            x, y = n["center"]
            adb("shell", "input", "tap", str(x), str(y))
            return
        time.sleep(1)
    raise SystemExit(f"UI: could not find {label!r}; on screen: {[(n['text'], n['desc'], n['rid']) for n in nodes() if n['text'] or n['desc']]}")


if __name__ == "__main__":
    for n in nodes():
        if n["text"] or n["desc"] or n["rid"]:
            print(n["pkg"], repr(n["text"]), repr(n["desc"]), n["rid"], n["center"])
