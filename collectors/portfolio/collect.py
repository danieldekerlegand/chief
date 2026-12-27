#!/usr/bin/env python3
"""Build a portable Chief portfolio snapshot from local, read-only sources."""
from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import re
import subprocess
import sys
from collections import Counter
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

REPO_ROOT = Path(__file__).resolve().parents[2]
if str(REPO_ROOT) not in sys.path:
    sys.path.insert(0, str(REPO_ROOT))

from collectors.observers.base import parse_time
from collectors.observers.chief import ChiefAdapter
from collectors.observers.claude import ClaudeAdapter
from collectors.observers.claude_files import ClaudeFilesAdapter
from collectors.observers.codex import CodexAdapter
from collectors.observers.opencode import OpenCodeAdapter
from collectors.observers.collect import collect as collect_observations
from collectors.observers.git import GitAdapter
from collectors.observers.tracker import TrackerAdapter
from collectors.portfolio.correlate import correlate
from collectors.portfolio.tracker_sites import matching, load_json, read_site, status_word
from collectors.gauntlet.validate_observation import CONTRACT_DIR, _load_schema, validate as validate_loop_run, validate_schema
from collectors.gauntlet.validate_tracker import VERSION as TRACKER_VERSION, critic_rounds, validate as validate_readme_tracker

STATUS = {
    "✅": "complete", "done": "complete", "complete": "complete", "completed": "complete",
    "🚧": "active", "active": "active", "running": "active", "in progress": "active",
    "⬜": "planned", "planned": "planned", "proposed": "planned", "queued": "planned",
    "blocked": "blocked", "paused": "blocked", "reject": "blocked",
}


def run_git(repo: Path, *args: str) -> str:
    try:
        return subprocess.run(["git", "-C", str(repo), *args], check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=8).stdout.strip()
    except (subprocess.SubprocessError, OSError):
        return ""


def stable_id(*parts: str) -> str:
    return hashlib.sha1("\0".join(parts).encode()).hexdigest()[:12]


def clean(text: str) -> str:
    return re.sub(r"\s+", " ", re.sub(r"[`*_]", "", text)).strip()


def status_of(text: str) -> str:
    lowered = clean(text).lower()
    for token, status in STATUS.items():
        if token in text or token in lowered:
            return status
    return "unknown"


def roadmap_items(repo: Path, project: str, names: list[str]) -> tuple[list[dict[str, Any]], str | None]:
    roadmap = next((repo / name for name in names if (repo / name).is_file()), None)
    if not roadmap:
        return [], None
    items = []
    for line_no, line in enumerate(roadmap.read_text(errors="replace").splitlines(), 1):
        if not line.lstrip().startswith("|"):
            continue
        cells = [clean(x) for x in line.strip().strip("|").split("|")]
        if len(cells) < 2 or set("".join(cells)) <= {"-", ":", " "}:
            continue
        status_index = next((i for i, cell in enumerate(cells[:2]) if status_of(cell) != "unknown"), None)
        if status_index is None:
            continue
        title = next((cell for i, cell in enumerate(cells) if i != status_index and len(cell) > 3), "")
        if not title or title.lower() in {"milestone", "status", "tasklist"}:
            continue
        items.append({"id": stable_id(project, str(line_no), title), "project": project, "status": status_of(cells[status_index]), "title": title, "source": f"{roadmap}:{line_no}", "evidence": " | ".join(cells[status_index + 1:])[:500]})
    return items, str(roadmap)


def active_tasklists(repo: Path) -> list[Path]:
    root = repo / "tasks" / "chief"
    return sorted(p for p in root.glob("*.json") if p.is_file()) if root.is_dir() else []


def about(repo: Path) -> str:
    """What a repository says it is: the first sentence of its README's own prose, past badges, banners and a rendered roadmap."""
    try:
        text = (repo / "README.md").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    text = re.sub(r"<!-- *([\w-]+):start.*?(?:<!-- *\1:end[^>]*-->|\Z)|<!--.*?-->|^(?:```|~~~).*?^(?:```|~~~)|<h1.*?</h1>|^[^\n]+\n=+ *$|^\[[^\]\n]+\]:[^\n]*$", "", text[:200_000], flags=re.S | re.M)[:20_000]
    for block in re.split(r"\n\s*\n", text):
        lines = [line.strip().lstrip("> ") for line in block.strip().splitlines()]
        while lines and (not lines[0] or lines[0].startswith("#")):
            lines.pop(0)
        said = " ".join(lines)
        said = re.sub(r"!?\[!\[[^\]]*\]\([^)]*\)\]\([^)]*\)|!\[[^\]]*\]\([^)]*\)", "", said)
        links = re.compile(r"\[([^\]]*)\]\([^)]*\)")
        if said.startswith("[!") or not re.search(r"\w", links.sub("", said)):
            continue
        # What stands between backticks is the README's own words, tags and all.
        said = re.sub(r"`([^`]*)`|<[^>]+>", lambda found: found[1] or "", links.sub(r"\1", said)).replace("*", "")
        said = html.unescape(said).strip()
        if re.match(r"Status:|[|\-=+]|\d+\. ", said) or re.match(r"\d+ of \d+ ", said) or len(said) < 12:
            continue
        sentence = re.match(r".*?(?<!\b[A-Z][a-z])(?<!\b[A-Z])[.!?](?=\s+[A-Z“\"]|$)", said)
        said = (sentence[0] if sentence else said).rstrip(".")
        return said if len(said) <= 200 else said[:199].rsplit(" ", 1)[0] + "…"
    return ""


def scan_projects(root: Path, exclude: set[str], roadmap_names: list[str]) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    projects, roadmap, stores = [], [], set()
    # A link comes after what it points at, so a repository keeps its own name.
    for git_dir in sorted(root.glob("*/.git"), key=lambda item: (item.parent.is_symlink(), item)):
        repo, name = git_dir.parent, git_dir.parent.name
        if name in exclude:
            continue
        last = run_git(repo, "log", "-1", "--format=%cI%x00%h%x00%s").split("\0")
        dirty_lines = run_git(repo, "status", "--short").splitlines()
        tasks = active_tasklists(repo)
        checkouts = [{"path": block.split("\n", 1)[0].removeprefix("worktree "), "branch": next((line.removeprefix("branch refs/heads/") for line in block.splitlines() if line.startswith("branch ")), None), "main": index == 0}
                     for index, block in enumerate(run_git(repo, "worktree", "list", "--porcelain").split("\n\n")) if block.startswith("worktree ") and "\nbare" not in block]
        # A repository whose Git directory lies elsewhere is listed by that directory, not by its files.
        if checkouts and not (Path(checkouts[0]["path"]) / ".git").exists() and (repo / ".git").exists() and not any(Path(item["path"]).resolve() == repo.resolve() for item in checkouts):
            checkouts[0]["path"] = str(repo)
        # A linked worktree beside its main checkout is that repository again, not another one.
        main = Path(checkouts[0]["path"]) if checkouts else repo
        if main.resolve() != repo.resolve() and main.resolve().parent == root.resolve() and (main / ".git").exists() and main.name not in exclude:
            continue
        # So is a second worktree of a repository whose main checkout is not here, or a link to one.
        store = os.path.realpath(repo / (run_git(repo, "rev-parse", "--git-common-dir") or ".git"))
        if store in stores:
            continue
        stores.add(store)
        worktrees = len(checkouts)
        # A folder that only holds a bare repository and its worktrees has no files of its own.
        if checkouts and run_git(repo, "rev-parse", "--is-inside-work-tree") != "true":
            checkouts.append({"path": str(repo), "branch": None, "main": True})  # a place to work from all the same
            repo = Path(checkouts[0]["path"])
        items, roadmap_path = roadmap_items(repo, name, roadmap_names)
        roadmap.extend(items)
        latest_when = last[0] if len(last) == 3 else ""
        recent = False
        if latest_when:
            try:
                recent = (datetime.now(timezone.utc) - datetime.fromisoformat(latest_when)).days <= 14
            except ValueError:
                pass
        projects.append({
            "id": name, "name": name, "path": str(repo), "description": about(repo),
            "tags": [],
            "activity": {"branch": run_git(repo, "branch", "--show-current"), "lastCommitAt": latest_when, "lastCommit": last[2] if len(last) == 3 else "", "dirtyFiles": len(dirty_lines), "activeTasklists": len(tasks), "worktrees": worktrees, "checkouts": checkouts, "iterating": bool(tasks or worktrees > 1 or recent)},
            "roadmap": {"source": roadmap_path or "", "total": len(items), "complete": sum(x["status"] == "complete" for x in items), "active": sum(x["status"] == "active" for x in items), "planned": sum(x["status"] in {"planned", "unknown", "blocked"} for x in items)},
        })
    return projects, roadmap


def parse_competitors(path: Path) -> list[dict[str, Any]]:
    if not os.path.isfile(path) or not os.access(path, os.R_OK):
        return []
    project = "portfolio"
    findings = []
    for line_no, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
        heading = re.match(r"^###\s+([a-z0-9_-]+)\s+—", line, re.I)
        if heading:
            project = heading.group(1).lower()
            continue
        if not line.startswith("| **"):
            continue
        cells = [clean(x) for x in line.strip().strip("|").split("|")]
        if len(cells) < 3 or cells[0].lower() == "project":
            continue
        summary = cells[-2] if len(cells) > 3 else cells[-1]
        verdict = cells[-1] if len(cells) > 3 else "known"
        findings.append({"id": stable_id(project, cells[0]), "project": project, "title": cells[0], "status": verdict.upper()[:80], "summary": summary[:800], "source": f"{path}:{line_no}", "url": "", "features": []})
    return findings


def read_market(path: Path, trackers: list[dict[str, Any]], projects: list[dict[str, Any]], private_root: Path) -> tuple[dict[str, Any] | None, list[str], list[str]]:
    """The workspace's market record, what is wrong with it, and what it holds and could not be checked. One that breaks its contract is not shown in part."""
    schema = CONTRACT_DIR / "market.schema.json"
    try:
        record = load_json(path)
        json.dumps(record, ensure_ascii=False).encode()  # half a character passes every other check
    except (ValueError, OSError, RecursionError) as exc:
        return None, [f"unreadable: {exc or type(exc).__name__}"], []
    version = record.get("schemaVersion") if isinstance(record, dict) else None
    if version != "chief.market/v1" and str(version).startswith("chief.market/"):
        return None, [f"its schemaVersion is {version}, which this chief does not read"], []
    errors = validate_schema(record, _load_schema(schema), schema_path=schema)
    if errors:
        at = re.match(r"\$\.(competitors|impacts)\[(\d+)\]", errors[0])
        entry = record[at[1]][int(at[2])] if at else None
        named = f"{entry['id']}: " if isinstance(entry, dict) and isinstance(entry.get("id"), str) else ""
        return None, [f"invalid: {named}{errors[0]}" + (f" (and {len(errors) - 1} more)" if len(errors) > 1 else "")], []
    known = Counter(entry["id"] for entry in record["competitors"])
    issues = [f"the work {name} is listed {times} times" for name, times in Counter(impact["id"] for impact in record["impacts"]).items() if times > 1]
    places = {project["id"]: Path(project["path"]) for project in projects}
    boards = {tracker["project"]: tracker["state"] and {item["id"] for item in tracker["state"]["items"]} for tracker in trackers}
    issues += [f"{name} is listed {times} times" for name, times in known.items() if times > 1]
    for entry in record["competitors"]:
        issues += [f"{entry['id']} is judged {times} times for {name}" for name, times in Counter(judged["project"] for judged in entry["projects"]).items() if times > 1]
    judged = {entry["project"] for competitor in record["competitors"] for entry in competitor["projects"]}
    apart, unread = sorted((judged | {impact["project"] for impact in record["impacts"]}) - set(places)), set()
    for impact in record["impacts"]:
        lost = [name for name in impact["competitors"] if name not in known] + [name for name in impact.get("after", []) if all(name != other["id"] for other in record["impacts"])]
        here, board = places.get(impact["project"]), boards.get(impact["project"], set())
        # Without the project's checkout, or a board that reads, a link may well be right: that is said, and is not a fault.
        if here and board is not None:
            lost += [item for item in impact["items"] if item not in board]
        if here and board is None and impact["items"]:
            unread.add(impact["project"])
        # The plan is a file below one of the two, and nowhere else. The section after a # is not looked for.
        try:
            found = not impact["plan"] or any((root / impact["plan"].split("#")[0]).resolve().is_relative_to(root.resolve()) and (root / impact["plan"].split("#")[0]).is_file() for root in (here, private_root) if root)
        except (ValueError, OSError):
            found = False
        if not found and here:
            lost.append(impact["plan"].split("#")[0] or impact["plan"])
        if lost:
            issues.append(f"{impact['id']} names {', '.join(lost)}, which cannot be found")
    said = [f"{len(record['competitors'])} competitors, {len(record['impacts'])} {'piece' if len(record['impacts']) == 1 else 'pieces'} of work"]
    said += [f"{len(record['leftOut'])} left out by its writer"] if record.get("leftOut") else []
    said += [f"not projects of this workspace, so not checked: {', '.join(apart)}"] if apart else []
    said += [f"no roadmap could be read to check: {', '.join(sorted(unread))}"] if unread else []
    return record, issues, said


def parse_ideas(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    data = json.loads(path.read_text())
    ideas = data.get("ideas", data) if isinstance(data, dict) else data
    if not isinstance(ideas, list):
        raise ValueError("the ideas are not a list")
    return ideas


def gauntlet_compendium(path: Path) -> list[dict[str, Any]]:
    """Project the human-first compendium index without turning it into a scheduler."""
    if not path.is_file():
        return []
    project, loops = "cross-project", []
    link = re.compile(r"^\[([^]]+)\]\(([^)#]+)#([^)]+)\)<br>\*([^*]+)\*$")
    for line_no, line in enumerate(path.read_text(errors="replace").splitlines(), 1):
        heading = re.match(r"^###\s+(.+?)\s*$", line)
        if heading:
            project = clean(heading.group(1)).lower()
            continue
        if not line.startswith("|"):
            continue
        cells = [x.strip() for x in line.strip().strip("|").split("|")]
        if len(cells) != 3:
            continue
        match = link.match(cells[0])
        if not match:
            continue
        title, detail_file, anchor, kind = match.groups()
        status_text = clean(cells[2])
        lowered = status_text.lower()
        if "not started" in lowered: status = "proposed"
        elif lowered.startswith("not completed"): status = "incomplete"
        elif lowered.startswith("paused"): status = "paused"
        elif lowered.startswith("in progress"): status = "active"
        elif lowered.startswith("completed"): status = "complete"
        else: status = "unknown"
        outcome = next((v for v in ["request to send", "shrunk", "replacement", "revised loop", "proposed small loop", "proposed loop"] if v in status_text.lower()), "")
        priority = next((v for v in ["now", "next", "later"] if f"priority {v}" in status_text.lower()), "")
        loops.append({"id": anchor, "project": project, "title": clean(title), "kind": kind,
            "summary": clean(cells[1]), "status": status, "statusText": status_text,
            "proposalOutcome": outcome, "priority": priority, "approvalRequired": kind == "proposed",
            "factsCheckedAt": "2026-10-15" if kind == "proposed" else "", "refreshedAt": "2026-10-21",
            "source": str(path.parent / detail_file), "sourceAnchor": anchor, "indexSource": f"{path}:{line_no}"})
    return loops


def external_runs(private_root: Path, pattern: str) -> tuple[list[dict[str, Any]], list[str]]:
    """Every run in the matching files, and every file or entry that could not be used."""
    runs, (paths, issues) = [], matching(private_root, pattern)
    for path in paths:
        try:
            data = load_json(path)
            entries = data["runs"]
            if not isinstance(entries, list):
                raise TypeError
        except (ValueError, OSError) as exc:
            issues.append(f"{path}: unreadable: {exc}")
            continue
        except (KeyError, TypeError):
            issues.append(f'{path}: no list of "runs"')
            continue
        for position, run in enumerate(entries):
            if not isinstance(run, dict) or not run.get("id"):
                issues.append(f"{path}: run {position} has no id")
                continue
            item = {**run, "status": status_word(run.get("status"))}
            if run.get("status") and item["status"] != run["status"]:
                item["nativeStatus"] = run["status"]
            item.setdefault("progress", None)
            item.setdefault("updated", str(data.get("updated", "")))
            item.setdefault("media", [])
            runs.append(item)
    return runs, issues


EVIDENCE_BYTES = 64_000_000


def evidence_state(folder: Path, item: dict[str, Any]) -> str:
    """Whether a piece of evidence is still the file that was recorded.

    Only a file in the record's own folder is read, and nothing is fetched: what lies
    elsewhere is ``remote``, and what may not be read is ``unread``.
    """
    if re.match(r"[A-Za-z][A-Za-z0-9+.-]+:", item["uri"]):
        return "remote"
    try:
        path, root = (folder / item["uri"]).resolve(), folder.resolve()
        if any(part.startswith(".") for part in path.relative_to(root).parts):
            return "unread"
        if not path.is_file():
            return "missing"
        if not item.get("sha256"):
            return "unchecked"
        if path.stat().st_size > EVIDENCE_BYTES:
            return "large"
        return "same" if hashlib.sha256(path.read_bytes()).hexdigest() == item["sha256"] else "changed"
    except (OSError, ValueError):
        return "unread"


def loop_run_manifests(private_root: Path, patterns: str | list[str]) -> tuple[list[dict[str, Any]], list[str]]:
    """Import every valid loop-run manifest, and name every file that is not one.

    A pattern is relative to the private workspace unless it is absolute or starts
    with ``~``, so a manifest can be read where its run wrote it. Two checkouts of one
    repository hold the same runs: of each, the copy that was written last counts.
    """
    paths: dict[Path, Path] = {}
    issues: list[str] = []
    for pattern in patterns if isinstance(patterns, list) else [patterns]:
        if not isinstance(pattern, str):
            issues.append(f"loopRuns pattern {pattern!r} is not text")
            continue
        found, unseen = matching(private_root, pattern)
        issues += unseen
        for path in found:
            paths.setdefault(path.resolve(), path)
    runs: dict[str, dict[str, Any]] = {}
    for path in paths.values():
        try:
            data = load_json(path)
        except (ValueError, OSError) as exc:
            issues.append(f"{path}: unreadable: {exc}")
            continue
        version = data.get("schemaVersion") if isinstance(data, dict) else None
        if version != "chief.loop-run/v1":
            issues.append(f"{path}: schemaVersion is {version!r}, not 'chief.loop-run/v1'")
            continue
        errors = validate_loop_run(data)
        if errors:
            more = f" (and {len(errors) - 1} more)" if len(errors) > 1 else ""
            issues.append(f"{path}: invalid: {errors[0]}{more}")
            continue
        if not parse_time(data["observedAt"]):
            issues.append(f"{path}: invalid: observedAt is not a time")
            continue
        item = dict(data)
        item["extensions"] = dict(item.get("extensions", {}))
        item["extensions"]["chief.portfolio"] = {"source": str(path)}
        if item["id"] not in runs or parse_time(item["observedAt"]) > parse_time(runs[item["id"]]["observedAt"]):
            runs[item["id"]] = item
    for item in runs.values():
        shown = item["extensions"]["chief.portfolio"]
        shown["evidence"] = {one["id"]: evidence_state(Path(shown["source"]).parent, one) for one in item["evidence"]}
    return list(runs.values()), issues


def native_observations(settings: dict[str, Any], root: Path | None = None) -> dict[str, Any]:
    adapters = []
    if settings.get("claude"):
        adapters.append(ClaudeAdapter())
    if settings.get("claudeHome"):
        adapters.append(ClaudeFilesAdapter(Path(settings["claudeHome"])))
    if settings.get("opencodeHome"):
        adapters.append(OpenCodeAdapter(Path(settings["opencodeHome"])))
    if settings.get("codexHome"):
        adapters.append(CodexAdapter(Path(settings["codexHome"]).expanduser()))
    if settings.get("chiefRuns"):
        adapters.append(ChiefAdapter(Path(settings["chiefRuns"]).expanduser()))
    tracker_roots = [Path(value).expanduser() for value in settings.get("trackerRoots", [])]
    if tracker_roots:
        adapters.append(TrackerAdapter(tracker_roots))
    # `"git": true` follows the workspace, so moving that is one change.
    git_roots = [Path(value).expanduser() for value in settings.get("gitRoots", [root] if settings.get("git") else [])]
    if git_roots:
        adapters.append(GitAdapter(git_roots))
    return collect_observations(adapters) if adapters else {
        "schema": "chief.observation-collection/1", "observedAt": None, "adapters": [],
        "observations": [], "nativeSessions": [], "events": [],
        "summary": {"adapters": 0, "records": 0, "degraded": 0, "unavailable": 0},
    }


def research_sources(private_root: Path, pattern: str) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    sources, research = [], []
    for path in sorted(private_root.glob(pattern)):
        try:
            data = json.loads(path.read_text())
        except (ValueError, OSError):
            continue
        coverage = data.get("coverage", {}) if isinstance(data, dict) else {}
        summary = ", ".join(f"{key}={value}" for key, value in coverage.items())
        sources.append({"id": data.get("id", f"research:{path.stem}"), "kind": "research", "location": str(path), "status": "ok", "message": summary})
        for item in data.get("items", []):
            analysis = item.get("analysis", {})
            research.append({
                "id": f"{data.get('id', path.stem)}:{item.get('id', '')}", "sourceId": data.get("id", path.stem),
                "position": item.get("positionNewestFirst"), "title": item.get("title", item.get("id", "Untitled")),
                "url": item.get("url", ""), "thumbnail": item.get("thumbnail", ""), "durationSeconds": item.get("durationSeconds"),
                "transcript": item.get("transcript", {}), "status": analysis.get("status", "pending"),
                "summary": analysis.get("summary", ""), "lessons": analysis.get("lessons", []), "actions": analysis.get("actions", []),
                "visualReview": analysis.get("visualReview", []), "source": str(path),
            })
    return sources, research


RENDERER = Path("scripts/roadmap-tracker.mjs")


def readme_trackers(projects: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Read each scanned repository's README tracker state.

    A state that cannot be trusted stays in the list with the reason and no document,
    so a reader can tell "unreadable" from "this repository has no tracker".
    """
    trackers = []
    for project in projects:
        path = Path(project["path"]) / ".github" / "roadmap" / "roadmap.json"
        try:
            os.lstat(path)
        except (FileNotFoundError, NotADirectoryError):
            continue
        except OSError:
            pass  # there may be one, and reading it says what is wrong
        entry: dict[str, Any] = {"project": project["id"], "path": project["path"], "source": str(path), "state": None, "counts": None, "rounds": {}, "renderer": "unknown", "issue": None}
        renderer = Path(project["path"]) / RENDERER
        try:
            entry["renderer"] = "identical" if renderer.read_bytes() == (REPO_ROOT / RENDERER).read_bytes() else "drifted"
            if (Path(project["path"]) / "engine" / "driver.sh").is_file():
                entry["renderer"] = "original"  # a chief checkout: the file other repositories copy
        except FileNotFoundError:
            entry["renderer"] = "absent"
        except OSError:
            pass
        try:
            state = load_json(path)
        except (ValueError, OSError) as exc:
            entry["issue"] = f"unreadable: {exc}"
        else:
            errors = validate_readme_tracker(state)
            version = str(state.get("schemaVersion")) if isinstance(state, dict) else ""
            if errors and version.startswith("chief.readme-tracker/") and version not in ("chief.readme-tracker/v0", TRACKER_VERSION):
                errors = [f"schemaVersion is {version}, newer than this chief reads"]
            if errors:
                more = f" (and {len(errors) - 1} more)" if len(errors) > 1 else ""
                entry["issue"] = f"invalid: {errors[0]}{more}"
            else:
                entry["state"] = {**state, "schemaVersion": TRACKER_VERSION}
                entry["counts"] = dict(Counter(item["status"] for item in state["items"]))
                entry["rounds"] = {item["id"]: critic_rounds(item) for item in state["items"] if item.get("rounds")}
        trackers.append(entry)
    return trackers


def link_gauntlet_runs(gauntlets: list[dict[str, Any]], runs: list[dict[str, Any]]) -> None:
    def key(value: str) -> str:
        return re.sub(r"[^a-z0-9]", "", re.sub(r"\([^)]*\)", "", value.lower()))
    for gauntlet in gauntlets:
        wanted = key(gauntlet["title"])
        matches = [run for run in runs if run.get("project") == gauntlet["project"] and
                   (key(run.get("title", "")) == wanted or (len(wanted) > 10 and wanted in key(run.get("title", ""))))]
        gauntlet["linkedRuns"] = [run.get("id", "") for run in matches]
        active = next((run for run in matches if run.get("status") in {"active", "running", "paused", "blocked"}), None)
        gauntlet["live"] = ({"runId": active.get("id", ""), "status": active.get("status", "unknown"),
                             "progress": active.get("progress"), "updated": active.get("updated", ""),
                             "source": active.get("source", "")} if active else None)


def setting(workspace: dict[str, Any], name: str, many: bool, good: Any, needs: str, where: Path, sources: list[dict[str, Any]]) -> dict[str, Any]:
    """One optional setting of the workspace, or a list of them. What is written wrong is left out and said to be."""
    given = workspace.get(name)
    if given is None:
        return {}
    kept = [one for one in (given if many and isinstance(given, list) else [given]) if good(one)]
    if len(kept) < (len(given) if many and isinstance(given, list) else 1):
        sources.append({"id": name, "kind": f"workspace-{name}", "location": str(where), "status": "invalid", "message": f"workspace.{name} needs {needs}, so what has not is left out"})
    return {name: kept if many else kept[0]} if kept else {}


def collect(config_path: Path) -> dict[str, Any]:
    config = json.loads(config_path.read_text())
    workspace = config["workspace"]
    root = Path(workspace["root"]).expanduser().resolve()
    exclude = set(config.get("scan", {}).get("exclude", []))
    names = config.get("scan", {}).get("roadmap_names", ["ROADMAP.md"])
    workspace_source = {"id": "workspace", "kind": "git-workspace", "location": str(root), "status": "ok"}
    if not os.path.isdir(root) or not os.access(root, os.R_OK | os.X_OK):
        workspace_source |= {"status": "missing"} | ({"message": "it cannot be listed"} if os.path.isdir(root) else {})
    else:
        shut = [entry.name for entry in sorted(os.scandir(root), key=lambda item: item.name) if entry.name not in exclude and not entry.name.startswith(".") and entry.is_dir() and not os.access(entry.path, os.R_OK | os.X_OK)]
        if shut:
            workspace_source |= {"status": "degraded", "message": f"cannot be read: {', '.join(shut)}"}
    projects, roadmap = scan_projects(root, exclude, names)
    sources = [workspace_source]
    trackers = readme_trackers(projects)
    if trackers:
        issues = [f"{entry['project']}: {entry['issue']}" for entry in trackers if entry["issue"]]
        issues += [f"{entry['project']}: renderer has drifted from chief's" for entry in trackers if entry["renderer"] == "drifted"]
        sources.append({"id": "readme-trackers", "kind": "readme-tracker", "location": str(root), "status": "degraded" if issues else "ok", "message": "; ".join([f"{sum(entry['state'] is not None for entry in trackers)} read", *issues])})
    private = config.get("private", {})
    private_root = Path(private.get("root", "")).expanduser()
    if private and (not os.path.isdir(private_root) or not os.access(private_root, os.R_OK | os.X_OK)):
        sources.append({"id": "private", "kind": "private-workspace", "location": str(private_root), "status": "missing"} | ({"message": "it cannot be listed"} if os.path.isdir(private_root) else {}))
        private = {}
    competitor_path = private_root / private.get("competitors", "")
    ideas_path = private_root / private.get("ideas", "")
    def text(one: Any, key: str) -> bool:
        return isinstance(one, dict) and isinstance(one.get(key), str) and bool(one[key].strip())
    extras = setting(workspace, "system", False, lambda s: text(s, "name") and isinstance(s.get("projects"), list) and all(isinstance(name, str) for name in s["projects"]), "a name and a list of projects", config_path, sources)
    extras |= setting(workspace, "links", True, lambda one: text(one, "name") and text(one, "url") and re.fullmatch(r"https?://[^/\s\[\]:@?#%<>^|\\]+(:\d{1,4}|:[1-5]\d{4}|:6[0-4]\d{3}|:65[0-4]\d\d|:655[0-2]\d|:6553[0-5])?([/?#]\S*)?", one["url"], re.I), "a name and a web address for each", config_path, sources)
    market_path = private_root / str(private.get("market") or "portfolio/market.json")
    market = None
    if private and (private.get("market") or os.path.lexists(market_path)):
        market, market_issues, said = read_market(market_path, trackers, projects, private_root)
        sources.append({"id": "market", "kind": "market-record", "location": str(market_path), "status": "degraded" if market_issues else "ok", "message": "; ".join([*said, *market_issues])})
    # The register's own tables are only guessed at, so they are read only when there is no record.
    if market:
        competitors = [{"id": stable_id(judged["project"], entry["id"]), "project": judged["project"], "title": entry["name"], "status": judged["verdict"].upper(),
                        "summary": (judged["why"] or entry.get("about", ""))[:800], "source": str(market_path), "url": entry["url"], "features": []}
                       for entry in market["competitors"] for judged in entry["projects"]]
    else:
        competitors = parse_competitors(competitor_path)
    try:
        ideas = parse_ideas(ideas_path)
    except (OSError, ValueError) as exc:  # one half-written file must not cost every other source
        ideas = []
        sources.append({"id": "ideas", "kind": "ideas", "location": str(ideas_path), "status": "degraded", "message": f"unreadable: {exc}"})
    default_gauntlets = "docs/reference/gauntlet-loops/" + "README.md"
    gauntlets = gauntlet_compendium(private_root / private.get("gauntlets", default_gauntlets)) if private else []
    if private:
        sources.append({"id": "private", "kind": "private-workspace", "location": str(private_root), "status": "ok"})
    run_pattern = private.get("runs", "portfolio/runs/*.json")
    runs, run_issues = [], []
    for pattern in (run_pattern if isinstance(run_pattern, list) else [run_pattern]) if private else []:
        found, issues = external_runs(private_root, pattern)
        runs, run_issues = runs + found, run_issues + issues
    # A folder that nobody named need not be there.
    if "runs" not in private and not runs and any(issue.endswith("no such file or folder") for issue in run_issues):
        run_issues = []
    if run_issues:
        sources.append({"id": "runs", "kind": "external-runs", "location": ", ".join(run_pattern) if isinstance(run_pattern, list) else run_pattern, "status": "degraded", "message": "; ".join([f"{len(runs)} imported", *run_issues])})
    loop_runs: list[dict[str, Any]] = []
    if private:
        loop_patterns = private.get("loopRuns", "portfolio/loop-runs/*.json")
        loop_runs, loop_issues = loop_run_manifests(private_root, loop_patterns)
        if "loopRuns" not in private and not loop_runs and any(issue.endswith("no such file or folder") for issue in loop_issues):
            loop_issues = []
        sources.append({"id": "loop-runs", "kind": "loop-run-manifests", "location": ", ".join(map(str, loop_patterns)) if isinstance(loop_patterns, list) else str(loop_patterns), "status": "degraded" if loop_issues else "ok", "message": "; ".join([f"{len(loop_runs)} imported" if loop_runs or loop_issues else "no file matches", *loop_issues])})
    research_sources_found, research = research_sources(private_root, private.get("research", "portfolio/sources/*.json")) if private else ([], [])
    sources.extend(research_sources_found)
    for index, tracker in enumerate(config.get("trackers", [])):
        if not tracker.get("root"):
            sources.append({"id": f"tracker-{index}", "kind": tracker.get("kind", "tracker"), "location": "", "status": "missing", "message": "its entry in the configuration names no root"})
            continue
        tracker_root = Path(tracker["root"]).expanduser()
        kind = tracker.get("kind", "tracker")
        found, issues = read_site(tracker_root, tracker.get("project") or ("insimul" if kind == "vibe-trackers" else kind), "site-" + hashlib.sha256(str(tracker_root).encode()).hexdigest()[:8])
        runs.extend(found)
        sources.append({"id": f"tracker-{index}", "kind": kind, "location": str(tracker_root), "status": "missing" if not os.path.exists(tracker_root) else "degraded" if issues else "ok", "message": "; ".join([f"{len(found)} runs", *issues])})
    link_gauntlet_runs(gauntlets, runs)
    observed = native_observations(config.get("observers", {}), root)
    correlate(observed["nativeSessions"], projects, loop_runs)
    for batch in observed["adapters"]:
        sources.append({"id": f"observer-{batch['adapter']}", "kind": "native-observer", "location": batch["adapter"], "status": batch["status"], "message": "; ".join(batch.get("issues", []))})
    return {"schemaVersion": "chief.portfolio/v1", "generatedAt": datetime.now(timezone.utc).isoformat(), "workspace": {"name": workspace.get("name", root.name), "root": str(root), "config": str(config_path), **extras}, "projects": projects, "roadmap": roadmap, "trackers": trackers, "competitors": competitors, "market": market, "ideas": ideas, "runs": runs, "loopRuns": loop_runs, "nativeSessions": observed["nativeSessions"], "observations": observed["observations"], "events": observed["events"], "research": research, "gauntlets": gauntlets, "sources": sources}


def main() -> None:
    here = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", type=Path, default=Path(__file__).with_name("portfolio.json"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    config_path = args.config if args.config.exists() else Path(__file__).with_name("portfolio.example.json")
    snapshot = collect(config_path)
    config = json.loads(config_path.read_text())
    output = args.output or (here / config["workspace"].get("output", "apps/portfolio/public/snapshot.json"))
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(snapshot, indent=2) + "\n")
    print(f"wrote {output}: {len(snapshot['projects'])} projects, {len(snapshot['roadmap'])} roadmap items, {len(snapshot['runs'])} runs")


if __name__ == "__main__":
    main()
