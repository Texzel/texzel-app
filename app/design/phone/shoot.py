"""Renders the phone mock to one PNG per screen.

    uv run --directory <texzel-server> python design/phone/shoot.py <out folder>

Uses the Playwright that texzel-server already depends on. The Texzel server is not public yet, so only its owner runs this.
"""

import sys
from pathlib import Path

from playwright.sync_api import sync_playwright

HERE = Path(__file__).parent


def main() -> None:
    out = Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as p:
        browser = p.chromium.launch()
        page = browser.new_page(viewport={"width": 1700, "height": 900}, device_scale_factor=1)
        errors: list[str] = []
        page.on("pageerror", lambda e: errors.append(str(e)))
        page.goto((HERE / "index.html").resolve().as_uri())
        for i, phone in enumerate(page.query_selector_all(".phone"), start=1):
            phone.screenshot(path=str(out / f"phone-{i:02d}.png"))
        page.screenshot(path=str(out / "wall.png"), full_page=True)
        browser.close()
    if errors:
        raise SystemExit("page errors: " + "; ".join(errors))


if __name__ == "__main__":
    main()
