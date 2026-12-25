#!/usr/bin/env python3
"""Collect normalized telemetry from native tools without controlling them."""
from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
from typing import Sequence

from .base import BATCH_SCHEMA, ObservationBatch, ObserverAdapter, iso, utc_now
from .chief import ChiefAdapter
from .claude import ClaudeAdapter
from .claude_files import ClaudeFilesAdapter
from .codex import CodexAdapter
from .git import GitAdapter
from .opencode import OpenCodeAdapter
from .tracker import TrackerAdapter


def collect(adapters: Sequence[ObserverAdapter]) -> dict:
    now = utc_now()
    batches = []
    for adapter in adapters:
        try:
            batches.append(adapter.collect(now))
        except Exception as exc:  # one tool's surprise must not cost the others their sessions
            batches.append(ObservationBatch(adapter.name, now, "failed", issues=[f"the adapter failed: {type(exc).__name__}: {exc}"]))
    observations = [item for batch in batches for item in batch.observations]
    # Two adapters may know one session. The first keeps its say, and the next fills in what is unknown.
    sessions: dict[str, dict] = {}
    for record in filter(None, (item.to_native_session() for item in observations)):
        known = sessions.setdefault(record["id"], record)
        if known is record:
            continue
        # A process that has ended settles it: a listing can go on calling its session busy for a while.
        if known["status"] == "unknown" or (known["status"] in ("active", "waiting") and record["status"] == "stopped"):
            known["status"] = record["status"]
            if record["status"] == "stopped":
                known["extensions"]["native"].update({"pid": None, "livenessReason": record["extensions"]["native"].get("livenessReason")})
        if not known["extensions"]["updatedAt"]:  # how old the evidence is goes with the time it is of
            known["extensions"]["freshness"] = record["extensions"]["freshness"]
        for have, more in ((known, record), (known["extensions"], record["extensions"]), (known["extensions"]["native"], record["extensions"]["native"])):
            for key, value in more.items():
                if have.get(key) in (None, "", []):
                    have[key] = value
    return {
        "schema": "chief.observation-collection/1",
        "observedAt": iso(now),
        "adapters": [batch.to_dict() for batch in batches],
        "observations": [item.to_dict() for item in observations],
        "nativeSessions": list(sessions.values()),
        "events": [record for item in observations if (record := item.to_normalized_event())],
        "summary": {
            "adapters": len(batches),
            "records": len(observations),
            "degraded": sum(batch.status == "degraded" for batch in batches),
            "unavailable": sum(batch.status in ("unavailable", "failed") for batch in batches),
        },
    }


def parser() -> argparse.ArgumentParser:
    result = argparse.ArgumentParser(description=__doc__)
    result.add_argument("--claude", action="store_true", help="read claude agents --json --all")
    result.add_argument("--codex-home", type=Path, help="read Codex's threads, rollouts and goals")
    result.add_argument("--claude-home", type=Path, help="read Claude Code's running sessions, transcripts and loop timers")
    result.add_argument("--opencode-home", type=Path, help="read OpenCode's session database (usually ~/.local/share/opencode)")
    result.add_argument("--chief-runs", type=Path, help="read a Chief run registry and event logs")
    result.add_argument("--tracker-root", type=Path, action="append", default=[], help="scan a tracker root (repeatable)")
    result.add_argument("--git-root", type=Path, action="append", default=[], help="scan a repo or its immediate children (repeatable)")
    result.add_argument("--pretty", action="store_true")
    return result


def main(argv: Sequence[str] | None = None) -> int:
    args = parser().parse_args(argv)
    adapters: list[ObserverAdapter] = []
    if args.claude:
        adapters.append(ClaudeAdapter())
    if args.claude_home:
        adapters.append(ClaudeFilesAdapter(args.claude_home))
    if args.opencode_home:
        adapters.append(OpenCodeAdapter(args.opencode_home))
    if args.codex_home:
        adapters.append(CodexAdapter(args.codex_home))
    if args.chief_runs:
        adapters.append(ChiefAdapter(args.chief_runs))
    if args.tracker_root:
        adapters.append(TrackerAdapter(args.tracker_root))
    if args.git_root:
        adapters.append(GitAdapter(args.git_root))
    if not adapters:
        parser().error("select at least one adapter")
    print(json.dumps(collect(adapters), indent=2 if args.pretty else None, sort_keys=args.pretty))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
