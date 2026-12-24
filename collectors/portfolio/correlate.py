"""Join native sessions to the project and loop they belong to, from facts both sides recorded.

A session is linked to a lane only when its own id or its dedicated worktree names exactly one. A
branch is reported and never used: it is what the checkout holds now, not what the session ran on.
Two lanes that fit equally well leave it unlinked: the reader is told how many fitted, never
which one was guessed.
"""
from __future__ import annotations

import os
from typing import Any

from collectors.observers.base import parse_time

ENDED = {"complete", "incomplete", "cancelled"}

def _real(path: str | None) -> str | None:
    return os.path.realpath(os.path.expanduser(path)) if path else None


def correlate(sessions: list[dict[str, Any]], projects: list[dict[str, Any]], loop_runs: list[dict[str, Any]]) -> None:
    """Add `extensions.correlation` to every session, and `links` where they are proven."""
    checkouts = [(_real(checkout["path"]).rstrip(os.sep) + os.sep, project["id"], checkout["branch"] or None, index == 0)
                 for project in projects for index, checkout in enumerate(project["activity"].get("checkouts", []))]
    recorded = [(run, record) for run in loop_runs for record in run["nativeSessions"]]
    for session in sessions:
        extensions = session.setdefault("extensions", {})
        directory = _real(session.get("worktree") or extensions.get("projectPath"))
        # The innermost checkout that holds the directory names the project.
        top, project, branch, shared = max((found for found in checkouts if f"{directory}{os.sep}".startswith(found[0])), key=lambda found: len(found[0]), default=("", None, None, True))
        branch = session.get("branch") or branch
        began, last = (parse_time(extensions.get(key) or extensions.get("updatedAt")) for key in ("startedAt", "endedAt"))
        # Everything ever run in a repository shares its main checkout, and a worktree is used again for
        # later work, so the place has to be the lane's own and the times have to meet.
        opened = {run["id"]: parse_time(run["startedAt"]) for run in loop_runs}
        overlaps = {run["id"] for run in loop_runs if not shared and None not in (began, last, opened[run["id"]])
                    and last >= opened[run["id"]] and (run["status"] not in ENDED or began <= (parse_time(run["observedAt"]) or opened[run["id"]]))}
        # Strongest first. A weaker fact is consulted only when no stronger one matched anything.
        tests = {
            "session": lambda run, record: record["id"] == session["id"] or (
                bool(record.get("externalId")) and record["externalId"] == session.get("externalId") and record["provider"] == session["provider"]),
            "worktree": lambda run, record: run["id"] in overlaps and bool(record.get("worktree")) and _real(record["worktree"]) + os.sep == top,
        }
        basis, matches = next(((name, found) for name, test in tests.items() if (found := [pair for pair in recorded if test(*pair)])), (None, []))
        lanes = {(run["id"], link["laneId"]) for run, record in matches for link in record["links"]}
        runs = {run["id"] for run, _ in matches}
        proven = len(runs) == 1 and (basis == "session" or len(lanes) == 1)
        if proven and not session["links"]:
            # Which stage a session is on is its own fact; a shared worktree proves only the lane.
            links = [link for _, record in matches for link in record["links"]] if basis == "session" else [{"laneId": lane} for _, lane in lanes]
            session["links"] = [link for index, link in enumerate(links) if link not in links[:index]]
        extensions["correlation"] = {
            "project": project, "branch": branch, "loopRunId": next(iter(runs)) if proven else None,
            "basis": basis if proven else "directory" if project else None,
            "candidates": 0 if proven else max(len(lanes), len(runs)),
        }
