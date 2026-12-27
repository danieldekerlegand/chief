"""In-process, read-only portfolio refresh used by the desktop sidecar."""
from __future__ import annotations

import glob
import json
import os
import threading
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from collectors.portfolio.collect import collect


# Where people keep repositories. Documents and Desktop are left out: a Mac asks before anything looks in them.
PLACES = ("Development", "Developer", "Projects", "projects", "Code", "code", "src", "dev", "repos", "git", "workspace", "work")


def default_config(path: Path) -> dict[str, Any]:
    """What a first start reads. Only places that exist are written in, so one that is missing later is a fault."""
    home, sites = Path.home(), Path.home() / "vibe-trackers"
    # The place that holds the most repositories, and the first name when none holds any.
    held = {name: len(glob.glob(f"{glob.escape(str(home / name))}/*/.git")) for name in PLACES}
    development = home / max(PLACES, key=held.__getitem__)
    rosetta = development / "rosetta"
    trackers = [root for root in (home / "insimul-loops" / "trackers", sites) if root.is_dir()]
    config: dict[str, Any] = {
        "workspace": {"name": development.name, "root": str(development)},
        "trackers": [{"kind": "vibe-trackers", "root": str(sites)}] if sites in trackers else [],
        "observers": {
            "claude": True,
            "claudeHome": "~/.claude",
            "codexHome": "~/.codex",
            "opencodeHome": "~/.local/share/opencode",
            "chiefRuns": "~/.chief/runs",
            "trackerRoots": [str(root) for root in trackers],
            "git": True,
        },
        "scan": {"exclude": [], "roadmap_names": ["ROADMAP.md", "roadmap.md", "Roadmap.md"]},
    }
    if rosetta.is_dir():
        config["private"] = {
            "root": str(rosetta),
            "competitors": "strategy/COMPETITORS.md",
            "ideas": "portfolio/ideas.json",
            "gauntlets": "docs/reference/gauntlet-loops/" + "README.md",
            "runs": "portfolio/runs/*.json",
            "loopRuns": "portfolio/loop-runs/*.json",
            "research": "portfolio/sources/*.json",
        }
    return config


PARTS = ("projects", "roadmap", "trackers", "competitors", "ideas", "runs", "loopRuns", "nativeSessions", "observations", "events", "research", "gauntlets", "sources")


class PortfolioRefresher:
    def __init__(self, config_path: Path, snapshot_path: Path, bootstrap: bool = False):
        self.config_path = config_path.resolve()
        self.snapshot_path = snapshot_path.resolve()
        self._lock = threading.Lock()
        self.last_error: str | None = None
        if bootstrap and not self.config_path.exists():
            self.config_path.parent.mkdir(parents=True, exist_ok=True)
            self.config_path.write_text(json.dumps(default_config(self.config_path), indent=2) + "\n")

    def refresh(self) -> bool:
        with self._lock:
            try:
                document = collect(self.config_path)
                broken = next((source for source in document["sources"] if source["kind"] == "market-record" and document["market"] is None), None)
                if broken:
                    # One wrong entry must not hide the whole market, and must not be guessed around: the last whole record stays.
                    try:
                        last = json.loads(self.snapshot_path.read_text())
                        before = next(source for source in last["sources"] if source["kind"] == "market-record" and source["location"] == broken["location"])
                        if last["market"]:
                            broken["heldFrom"] = before.get("heldFrom") or last["generatedAt"]
                            document.update(market=last["market"], competitors=last["competitors"])
                    except (OSError, ValueError, TypeError, LookupError, AttributeError, StopIteration):
                        pass  # there is no earlier reading of this record
                self._write(document)
                self.last_error = None
                return True
            # Any fault: a configuration of the wrong shape must leave the service up to say so.
            except Exception as exc:  # noqa: BLE001
                name = self.config_path.name
                self.last_error = f"{type(exc).__name__}: {exc}"
                if isinstance(exc, (KeyError, TypeError, AttributeError)):
                    self.last_error = f"{name} may not have the shape Chief expects: {self.last_error}"
                try:
                    json.loads(self.config_path.read_text())
                except (OSError, ValueError) as broken:
                    self.last_error = f"{name} could not be read: {broken}"
                # The last reading stays as it was, with its age, and one more source says why there is no newer one.
                document = {"schemaVersion": "chief.portfolio/v1", "generatedAt": datetime.now(timezone.utc).isoformat(), "workspace": {"name": "Workspace", "root": ""}, **{part: [] for part in PARTS}}
                try:
                    document.update(json.loads(self.snapshot_path.read_text()))
                except (OSError, ValueError, TypeError):
                    pass  # there is none yet, or it is damaged
                failed = {"id": "reading", "kind": "reading", "location": str(self.config_path), "status": "failed", "message": self.last_error}
                document["sources"] = [failed, *(source for source in document["sources"] or [] if source.get("id") != "reading")]
                try:
                    self._write(document)
                except Exception as unwritten:  # noqa: BLE001 - the next reading must still come
                    self.last_error += f"; {unwritten}"
                return False

    def _write(self, document: dict[str, Any]) -> None:
        self.snapshot_path.parent.mkdir(parents=True, exist_ok=True)
        body = json.dumps(document, indent=2) + "\n"
        if self.snapshot_path.is_file() and self.snapshot_path.read_bytes() == body.encode():
            return
        temporary = self.snapshot_path.with_suffix(self.snapshot_path.suffix + ".tmp")
        temporary.write_text(body)
        os.replace(temporary, self.snapshot_path)
