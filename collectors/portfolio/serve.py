#!/usr/bin/env python3
"""Collect the workspace once and serve the observatory: chiefd, without its rounds of collecting."""
from __future__ import annotations
import argparse
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))

from services.chiefd.server import main as chiefd  # noqa: E402 - found through the line above


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=4173)
    parser.add_argument("--no-collect", action="store_true")
    args = parser.parse_args()
    snapshot = str(ROOT / "apps" / "portfolio" / "public" / "snapshot.json")
    if not args.no_collect:
        subprocess.run([sys.executable, str(Path(__file__).with_name("collect.py")), "--output", snapshot], check=True)
    chiefd(["--host", "127.0.0.1", "--port", str(args.port), "--snapshot", snapshot, "--no-collect"])


if __name__ == "__main__":
    main()
