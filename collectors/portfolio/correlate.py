"""Join native sessions to the project and loop they belong to, from facts both sides recorded.

A session is linked to a lane only when its own id or its dedicated worktree names exactly one. A
branch is reported and never used: it is what the checkout holds now, not what the session ran on.
Two lanes that fit equally well leave it unlinked: the reader is told how many fitted, never
which one was guessed.
"""
from __future__ import annotations

import os
from pathlib import Path
from typing import Any

from collectors.observers.base import parse_time

ENDED = {"complete", "incomplete", "cancelled"}

def _real(path: str | None) -> str | None:
    return os.path.realpath(os.path.expanduser(path)) if path else None


def correlate(sessions: list[dict[str, Any]], projects: list[dict[str, Any]], loop_runs: list[dict[str, Any]]) -> None:
    """Add `extensions.correlation` to every session, and `links` where they are proven."""
    checkouts = [(_real(checkout["path"]).rstrip(os.sep) + os.sep, project["id"], checkout["branch"] or None, checkout["main"])
                 for project in projects for checkout in project["activity"].get("checkouts", [])]
    # When each lane was open. A record is true of the moment it was made: one that still says active
    # proves nothing about a session that began afterwards. One that is over, with no finished round to say when, has no known end
    # and so claims nothing: when it was last looked at is not when it stopped.
    spans = {}
    for run in loop_runs:
        for lane in run["lanes"]:
            done = [at for stage in lane.get("stages", []) for item in stage.get("rounds", []) if (at := parse_time(item.get("completedAt")))]
            over = run["status"] in ENDED or lane["status"] in ENDED
            spans[run["id"], lane["id"]] = (parse_time(run["startedAt"]), max(done, default=None) if over else parse_time(run["observedAt"]))
    recorded = [(run, record) for run in loop_runs for record in run["nativeSessions"]]
    for session in sessions:
        extensions = session.setdefault("extensions", {})
        directory = _real(session.get("worktree") or extensions.get("projectPath"))
        # The innermost checkout that holds the directory names the project.
        top, project, branch, shared = max((found for found in checkouts if f"{directory}{os.sep}".startswith(found[0])), key=lambda found: len(found[0]), default=("", None, None, True))
        # A repository inside this one, a submodule say, has a branch of its own that nobody asked it for.
        inner = Path(directory or os.sep)
        while project and f"{inner}{os.sep}" != top and inner != inner.parent:
            # Nor does a directory that is gone, as a removed worktree is, say what it held.
            if (inner / ".git").exists() or (os.path.exists(top) and not inner.exists()):
                branch = None
            inner = inner.parent
        # Nor does a session that ran on no branch take the one its checkout has now.
        branch = session.get("branch") or (None if extensions.get("native", {}).get("detached") else branch)
        began, last = (parse_time(extensions.get(key) or extensions.get("updatedAt")) for key in ("startedAt", "endedAt"))
        if not last and session["status"] in ("active", "waiting") and extensions.get("native", {}).get("pid"):
            last = parse_time(session["observedAt"])  # seen running, by a source that says no more than that
        # Strongest first. A weaker fact is consulted only when no stronger one matched anything.
        tests = {
            "session": lambda run, record: record["id"] == session["id"] or (
                bool(record.get("externalId")) and record["externalId"] == session.get("externalId") and record["provider"] == session["provider"]),
            # Everything ever run in a repository shares its main checkout, and a worktree is used again for
            # later work, so the place has to be the lane's own and the times have to meet.
            "worktree": lambda run, record: not shared and bool(record.get("worktree")) and _real(record["worktree"]) + os.sep == top and any(
                None not in (began, last, *span) and last >= span[0] and began <= span[1]
                for link in record["links"] if (span := spans.get((run["id"], link["laneId"])))),
        }
        basis, matches = next(((name, found) for name, test in tests.items() if (found := [pair for pair in recorded if test(*pair)])), (None, []))
        # A session that ended one run and began the next is on the one that has not ended.
        matches = [pair for pair in matches if basis == "session" and pair[0]["status"] not in ENDED] or matches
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
