#!/usr/bin/env python3
"""Put the observatory's page into the desktop app: the same files, plus the ones that speak to the menu bar."""
from __future__ import annotations

import shutil
from pathlib import Path

DESKTOP = Path(__file__).resolve().parents[1]
PUBLIC = DESKTOP.parent / "portfolio" / "public"
DIST = DESKTOP / "dist"
PAGE = '<script type="module" src="observatory.js"></script>'


def main() -> None:
    shutil.rmtree(DIST, ignore_errors=True)
    DIST.mkdir()
    for source in [*PUBLIC.iterdir(), *(DESKTOP / "web").iterdir()]:
        if source.is_file() and source.name != "snapshot.json" and not source.name.startswith("."):
            shutil.copy2(source, DIST / source.name)
    page = (PUBLIC / "index.html").read_text(encoding="utf-8")
    if page.count(PAGE) != 1:
        raise SystemExit("the observatory's page no longer loads observatory.js the way this script expects")
    # Where chiefd answers comes first, then whoever listens to the page, then the page.
    ours = '<script src="api.js"></script>\n  <script type="module" src="desktop.js"></script>\n  '
    (DIST / "index.html").write_text(page.replace(PAGE, ours + PAGE), encoding="utf-8")
    print(DIST)


if __name__ == "__main__":
    main()
