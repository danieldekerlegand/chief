#!/usr/bin/env python3
"""Validate a repository's README tracker state (.github/roadmap/roadmap.json)."""
from __future__ import annotations

import argparse
import json
import re
import sys
from datetime import datetime
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from collectors.gauntlet.validate_observation import CONTRACT_DIR, _load_schema, validate_schema

SCHEMA = CONTRACT_DIR / "readme-tracker.schema.json"
VERSION = "chief.readme-tracker/v1"
# The version the first trackers carried before the contract was adopted: the same shape.
PRE_CONTRACT = "chief.readme-tracker/v0"


def _duplicates(values: list[Any]) -> list[Any]:
    seen: set[Any] = set()
    return [value for value in values if value in seen or seen.add(value)]


def validate_semantics(data: dict[str, Any]) -> list[str]:
    """Check the references and timestamps JSON Schema cannot express clearly."""
    waves = [str(wave["id"]) for wave in data["waves"]]
    items = [item["id"] for item in data["items"]]
    errors = [f"duplicate wave id: {value}" for value in _duplicates(waves)]
    errors += [f"duplicate item id: {value}" for value in _duplicates(items)]
    errors += [f"duplicate loop id: {value}" for value in _duplicates([loop["id"] for loop in data["loops"]])]
    errors += [f"item {item['id']}: unknown wave {item['wave']}" for item in data["items"] if str(item["wave"]) not in waves]
    errors += [f"loop {loop['id']}: unknown item {loop['item']}" for loop in data["loops"] if loop.get("item") and loop["item"] not in items]
    for item in data["items"]:
        for index, shot in enumerate(item.get("shots", [])):
            if "before" not in shot and "after" not in shot:
                errors.append(f"item {item['id']} shots[{index}]: names neither a before nor an after")
    stamps = [("updated", data.get("updated"))]
    stamps += [(f"loop {loop['id']} updatedAt", loop.get("updatedAt")) for loop in data["loops"]]
    for item in data["items"]:
        stamps.append((f"item {item['id']} doneAt", item.get("doneAt")))
        for field in ("rounds", "shots"):
            stamps += [(f"item {item['id']} {field}[{index}].at", entry["at"]) for index, entry in enumerate(item.get(field, []))]
    for label, value in stamps:
        try:
            if value is not None:
                datetime.fromisoformat(value.replace("Z", "+00:00"))
        except ValueError:
            errors.append(f"{label}: {value!r} is not an ISO 8601 date or time")
    return errors


def validate(data: Any) -> list[str]:
    if isinstance(data, dict) and data.get("schemaVersion") == PRE_CONTRACT:
        data = {**data, "schemaVersion": VERSION}
    return validate_schema(data, _load_schema(SCHEMA), schema_path=SCHEMA) or validate_semantics(data)


def critic_rounds(item: dict) -> list[dict]:
    """An item's critic rounds as `chief.round/v1`, so a score reads the same from any source.

    Only what was recorded is carried over. A round is `passed` when its score reaches the
    item's target with no blocker or major, `failed` when one of them says otherwise, and
    `unknown` when a missing number leaves it open.
    """
    rounds = []
    for number, record in enumerate(item.get("rounds", []), 1):
        measured = {key: record[key] for key in ("score", "blockers", "majors") if key in record}
        if "target" in item:
            measured["scoreBar"] = item["target"]
        score, bar = measured.get("score"), measured.get("scoreBar")
        found = [measured.get("blockers"), measured.get("majors")]
        if any(found) or (score is not None and bar is not None and score < bar):
            status = "failed"
        elif None in (score, bar, *found):
            status = "unknown"
        else:
            status = "passed"
        rounds.append({"schemaVersion": "chief.round/v1", "id": f"{item['id']}-r{number}", "number": number,
                       "status": status, "phase": "critic",
                       # A date with no time, or a time with no zone, is not an instant, and guessing would invent one.
                       **({"completedAt": record["at"]} if re.fullmatch(r"\S{10}T\S+(Z|[+-]\d\d:\d\d)", record["at"]) else {"extensions": {"completedOn": record["at"]}}),
                       "measurements": measured, **({"summary": record["note"]} if record.get("note") else {})})
    return rounds


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("tracker", type=Path)
    args = parser.parse_args()
    try:
        data = json.loads(args.tracker.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise SystemExit(f"README tracker cannot be read: {args.tracker}: {exc}")
    errors = validate(data)
    if errors:
        raise SystemExit("README tracker is invalid:\n  - " + "\n  - ".join(errors))
    print(f"valid {data['schemaVersion']}: {data['project']}")


if __name__ == "__main__":
    main()
