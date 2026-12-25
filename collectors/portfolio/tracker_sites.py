"""Read a tracker site: a directory of ``<page>/state.json`` files that loops keep up to date.

Two kinds of entry come out. Each page is one, and so is each row of a page's ``runs``,
because one page often follows several loops. The rows are what the loops report, so where
a page has them its own status comes from them and never from its prose.
"""
from __future__ import annotations

import glob
import json
import os
import re
from datetime import datetime
from pathlib import Path
from typing import Any

STATUS = {
    "active": "active", "running": "active", "in progress": "active",
    "blocked": "blocked", "queued": "queued", "paused": "paused", "failed": "failed",
    "complete": "complete", "completed": "complete", "done": "complete", "finished": "complete",
    "landed": "complete", "capped": "complete", "passed": "complete", "pass": "complete",
    "closed": "complete", "merged": "complete", "retired": "cancelled", "archived": "cancelled", "cancelled": "cancelled",
}
# The status a page takes from its rows: the first of these any row has.
LIVELIEST = ("active", "blocked", "paused", "queued", "failed")
# What may follow a word that says a thing is over, for it to be a status rather than an adjective.
FOLLOWS = {"after", "and", "at", "by", "except", "for", "in", "on", "since", "to", "with", "without"}
# Words for a milestone nobody has finished, beyond the ones a loop uses.
OPEN = {"todo", "pending", "planned", "next", "open", "upcoming", "waiting", "started", "not started"}
ZONES = {"UTC": "+00:00", "GMT": "+00:00", "CST": "-06:00", "CDT": "-05:00", "EST": "-05:00", "EDT": "-04:00", "MST": "-07:00", "MDT": "-06:00", "PST": "-08:00", "PDT": "-07:00"}


def load_json(path: Path) -> Any:
    """A file's JSON. Python also accepts NaN and Infinity, which would make the snapshot unreadable
    to everything else, so here they are an error like any other."""
    def refuse(name: str) -> None:
        raise ValueError(f"{name} is not JSON")
    return json.loads(path.read_text(encoding="utf-8"), parse_constant=refuse)


def status_word(text: Any) -> str:
    """The status a value opens with ("landed (3 rows)"), or unknown. A status named later
    in a sentence is about something else: "Unreal is done; Godot is active". So is an opening
    word that only describes the next one ("Complete rewrite of the parser"), and so is a count
    that has not been reached ("Completed 3 of 7 rounds")."""
    opening = re.match(r"(in[ -]progress|[a-z]+)\b(?!-)\s*(.*)", str(text or "").strip().lower(), re.DOTALL)
    word = STATUS.get(opening[1].replace("-", " "), "unknown") if opening else "unknown"
    if word != "complete":
        return word
    after = re.match(r"([a-z]*)", opening[2])[1]
    # "Done by Friday, still building" is not done yet.
    unfinished = re.search(r"\b(still|pending|in[ -]progress|not yet|remaining|blocked|failing|red)\b|(?<!\d)(?!100)\d+ ?%", opening[2])
    short = unfinished or any(int(done) < int(total) for done, total in re.findall(r"(\d+)\s*(?:of|/)\s*(\d+)", opening[2]))
    return word if not short and (after in FOLLOWS if after else re.match(r"$|[;,.(—–-]", opening[2])) else "unknown"


def when(value: Any) -> str:
    """An ISO 8601 time where the tracker's own form can be read, else its text unchanged."""
    text = str(value or "").strip()
    match = re.fullmatch(r"(\d{4}-\d\d-\d\d) (\d\d:\d\d(?::\d\d)?)(?: ([A-Z]{3}))?", text)
    if match and (match[3] is None or match[3] in ZONES):
        return f"{match[1]}T{match[2]}{ZONES.get(match[3] or '', '')}"
    return text


def _instant(value: str) -> float:
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def _dicts(value: Any) -> list[dict[str, Any]]:
    return [item for item in value if isinstance(item, dict)] if isinstance(value, list) else []


def progress_of(state: dict[str, Any]) -> tuple[float | None, str]:
    """Percent and how it was counted. A page that counts nothing has no progress, not 0%."""
    if isinstance(state.get("progress"), (int, float)) and not isinstance(state["progress"], bool):
        return state["progress"], ""
    ledger = state.get("ledger")
    if isinstance(ledger, dict) and all(isinstance(ledger.get(key), int) for key in ("done", "total")) and ledger["total"] > 0:
        return round(ledger["done"] * 100 / ledger["total"]), f"{ledger['done']} of {ledger['total']} checkpoints"
    milestones = _dicts(state.get("milestones"))
    if milestones:
        said = [str(item.get("state") or item.get("status") or "").strip().lower() for item in milestones]
        done = sum(status_word(word) == "complete" for word in said)
        unknown = sum(status_word(word) == "unknown" and word not in OPEN for word in said)
        if unknown:  # a percentage would count them as not done
            return None, f"{done} of {len(milestones)} milestones, {unknown} unreported"
        return round(done * 100 / len(milestones)), f"{done} of {len(milestones)} milestones"
    return None, ""


def matching(root: Path, pattern: str) -> tuple[list[Path], list[str]]:
    """The files a pattern names, and every folder on the way to them that is not there or cannot be listed.

    A glob passes over both in silence, and what it did not see then looks like nothing.
    """
    parts = Path(os.path.join(glob.escape(str(root)), os.path.expanduser(pattern))).parts
    fixed = next((n for n, part in enumerate(parts) if glob.has_magic(part) and glob.has_magic(re.sub(r"\[([*?[])]", "", part))), len(parts) - 1)
    issues = []
    for depth in range(fixed, len(parts)):
        here = glob.glob(os.path.join(*parts[:depth]), recursive=True)
        if depth == fixed and not any(map(os.path.isdir, here)):
            return [], [f"{pattern}: no such file or folder"]
        issues += [f"{folder}: cannot be listed" for folder in here if os.path.isdir(folder) and not os.access(folder, os.R_OK | os.X_OK)]
    found = sorted(map(Path, glob.glob(os.path.join(*parts), recursive=True)))
    return found, issues or ([f"{pattern}: no such file"] if not found and fixed == len(parts) - 1 and not glob.has_magic(pattern) else [])


def read_site(root: Path, project: str, site: str = "vibe") -> tuple[list[dict[str, Any]], list[str]]:
    """Every page and loop row below ``root``, and every file that could not be read.

    ``site`` opens every id: two sites may each have a page called "server".

    Pages repeat each other's rows. The newest report of a row wins, filed under the page
    that repeats the fewest, which is the loop's own rather than an overview of them all.
    The id is the loop: pages do title one loop differently, so two titles are not two loops.
    """
    nav, (paths, issues) = {}, matching(root, "*/state.json")
    if not paths and not issues:
        issues.append(f"{root}: no page in it")
    if os.path.isfile(root / "nav.json"):
        try:
            data = load_json(root / "nav.json")
            nav = {str(entry.get("key") or entry.get("id")): entry for entry in _dicts(data.get("nav")) + _dicts(data.get("archived"))}
        except (ValueError, OSError, AttributeError) as exc:
            issues.append(f"{root / 'nav.json'}: unreadable: {exc}")
    pages, reports = [], {}
    for path in paths:
        try:
            state = load_json(path)
        except (ValueError, OSError) as exc:
            issues.append(f"{path}: unreadable: {exc}")
            continue
        if not isinstance(state, dict):
            issues.append(f"{path}: not a tracker state: a JSON {type(state).__name__}")
            continue
        entry = nav.get(path.parent.name, {})
        key = path.parent.name
        percent, counted = progress_of(state)
        prose = state.get("status", state.get("summary", ""))
        rows = {status_word(row.get("status")) for row in _dicts(state.get("runs"))}
        if entry.get("group") == "finished":
            status = "complete"
        elif rows:
            status = next((word for word in LIVELIEST if word in rows), "unknown" if "unknown" in rows else "complete" if "complete" in rows else "cancelled")
        else:
            status = status_word(prose)
        page = {
            "id": f"{site}:{key}", "project": state.get("project", project), "title": state.get("title", key),
            "status": status, "progress": percent, "progressLabel": counted, "updated": max((when(state.get(field)) for field in ("updatedAt", "updated")), key=_instant),
            "summary": re.sub(r"\s+", " ", str(prose)).strip()[:1000], "source": str(path),
            "url": entry.get("url") or entry.get("href") or "",
            "media": [{"kind": "image", "uri": str((path.parent / str(shot["file"])).resolve()), "caption": str(shot.get("caption", ""))} for shot in _dicts(state.get("shots")) if shot.get("file")],
        }
        pages.append(page)
        rows = [row for row in _dicts(state.get("runs")) if row.get("id")]
        listed = state.get("runs")
        if listed is not None and (not isinstance(listed, list) or len(rows) < len(listed)):
            issues.append(f"{path}: runs is not a list" if not isinstance(listed, list) else f"{path}: {len(listed) - len(rows)} of {len(listed)} runs have no id and are not shown")
        for row in rows:
            reports.setdefault(str(row["id"]), []).append((len(rows), page, row))
    runs = []
    for found in reports.values():
        home = min(found, key=lambda report: report[0])[1]
        row = max(found, key=lambda report: _instant(when(report[2].get("updatedAt"))))[2]
        number = str(row.get("round") or "")
        runs.append({
            "id": f"{home['id']}:{row['id']}", "page": home["id"], "project": home["project"], "title": str(row.get("title") or row["id"]),
            "status": status_word(row.get("status")), "nativeStatus": str(row.get("status") or ""), "progress": None,
            "lane": str(row.get("lane") or ""), "stage": str(row.get("stage") or ""), "round": int(number) if number.isdecimal() else None,
            "updated": when(row.get("updatedAt")), "summary": re.sub(r"\s+", " ", str(row.get("summary") or "")).strip()[:1000],
            "source": home["source"], "url": home["url"], "media": [],
        })
    return pages + runs, issues
