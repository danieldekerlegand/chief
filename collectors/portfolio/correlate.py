"""Join native sessions to the project and loop they belong to, from facts both sides recorded.

A session is linked to a lane only when its own id, its worktree or its branch names exactly one.
Two lanes that fit equally well leave it unlinked: the reader is told how many fitted, never
which one was guessed.
"""
from __future__ import annotations

import os
from typing import Any


def _real(path: str | None) -> str | None:
    return os.path.realpath(os.path.expanduser(path)) if path else None


def _checkout(directory: str | None, projects: list[dict[str, Any]]) -> tuple[str | None, str | None]:
    """The project and branch of the innermost checkout that holds a directory."""
    best: tuple[int, str | None, str | None] = (0, None, None)
    for project in projects:
        for checkout in project["activity"].get("checkouts", []):
            root = _real(checkout["path"])
            if directory and (directory == root or directory.startswith(root.rstrip(os.sep) + os.sep)) and len(root) > best[0]:
                best = (len(root), project["id"], checkout["branch"] or None)
    return best[1], best[2]


def correlate(sessions: list[dict[str, Any]], projects: list[dict[str, Any]], loop_runs: list[dict[str, Any]]) -> None:
    """Add `extensions.correlation` to every session, and `links` where they are proven."""
    recorded = [(run, record) for run in loop_runs for record in run["nativeSessions"]]
    for session in sessions:
        extensions = session.setdefault("extensions", {})
        directory = _real(session.get("worktree") or extensions.get("projectPath"))
        project, branch = _checkout(directory, projects)
        branch = session.get("branch") or branch
        # Strongest first. A weaker fact is consulted only when no stronger one matched anything.
        tests = {
            "session": lambda run, record: record["id"] == session["id"] or (
                bool(record.get("externalId")) and record["externalId"] == session.get("externalId") and record["provider"] == session["provider"]),
            "worktree": lambda run, record: directory is not None and _real(record.get("worktree")) == directory,
            "branch": lambda run, record: bool(branch) and run["project"] == project and record.get("branch") == branch,
        }
        basis, matches = next(((name, found) for name, test in tests.items() if (found := [pair for pair in recorded if test(*pair)])), (None, []))
        lanes = {(run["id"], link["laneId"]) for run, record in matches for link in record["links"]}
        runs = {run["id"] for run, _ in matches}
        proven = len(runs) == 1 and (basis == "session" or len(lanes) == 1)
        if proven and not session["links"]:
            # Which stage a session is on is its own fact; a shared worktree or branch proves only the lane.
            links = [link for _, record in matches for link in record["links"]] if basis == "session" else [{"laneId": lane} for _, lane in lanes]
            session["links"] = [link for index, link in enumerate(links) if link not in links[:index]]
        extensions["correlation"] = {
            "project": project, "branch": branch, "loopRunId": next(iter(runs)) if proven else None,
            "basis": basis if proven else "directory" if project else None,
            "candidates": 0 if proven else max(len(lanes), len(runs)),
        }
