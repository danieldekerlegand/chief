"""Codex sessions from its local state: the thread database, the rollouts and the goals.

None of these files is a documented interface. Whatever is missing or has changed shape is reported
as an issue and leaves the field unknown. Prompts and replies are never read into a record, except
the title Codex gives a thread, which may quote the first prompt.
"""
from __future__ import annotations

import json
import re
import sqlite3
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from .base import Observation, ObservationBatch, file_time, freshness, load_json_lines, parse_time, read_sqlite, turn_status, utc_now

GOAL_STATUS = {"active": "active", "paused": "paused", "blocked": "blocked", "usage_limited": "paused", "budget_limited": "paused", "complete": "complete"}


class CodexAdapter:
    name = "codex"

    def __init__(self, codex_home: Path, stale_seconds: int = 86_400, days: int = 30) -> None:
        self.codex_home = codex_home.expanduser()
        self.index = self.codex_home / "session_index.jsonl"
        self.stale_seconds = stale_seconds
        self.days = days

    def collect(self, now: datetime | None = None) -> ObservationBatch:
        observed_at = now or utc_now()
        batch = ObservationBatch(self.name, observed_at, capabilities={"sessionInventory": True, "liveness": False, "events": False})
        threads: dict[str, dict[str, Any]] = {}
        goals: dict[str, dict[str, Any]] = {}
        # The rollout files are the record; the database and the index add names to them.
        for path in sorted((self.codex_home / "sessions").glob("*/*/*/rollout-*.jsonl")):
            threads[path.stem[-36:]] = {"rollout_path": str(path)}
        for stem, table, found in (("state", "threads", threads), ("goals", "thread_goals", goals)):
            # The number in the name is the schema's version: only the newest is in use.
            path = max(self.codex_home.glob(f"{stem}_*.sqlite"), key=lambda item: int(item.stem.rpartition("_")[2]) if item.stem.rpartition("_")[2].isdigit() else -1, default=None)
            if path is None:
                continue
            try:
                for row in read_sqlite(path, f"select * from {table}"):
                    found.setdefault(str(row["id" if table == "threads" else "thread_id"]), {}).update({**row, "_source": str(path)})
            except (sqlite3.Error, OSError, KeyError) as exc:
                batch.issues.append(f"cannot read {path}: {exc}")
        if self.index.is_file():
            rows, issues = load_json_lines(self.index)
            batch.issues.extend(issues)
            for line_number, row in rows:
                session_id = str(row.get("id") or row.get("thread_id") or "").strip()
                if not session_id:
                    batch.issues.append(f"ignored Codex index record without id at {self.index}:{line_number}")
                    continue
                known = threads.setdefault(session_id, {})
                for key, value in {**row, "_source": f"{self.index}:{line_number}"}.items():
                    if known.get(key) in (None, ""):
                        known[key] = value
        if not threads and not self.index.is_file():
            batch.status = "unavailable"
            batch.issues.append(f"no Codex sessions under {self.codex_home}")
            return batch
        older = 0
        for session_id, row in threads.items():
            rollout = Path(row["rollout_path"]) if row.get("rollout_path") else None
            meta, turn, turn_at, error, reach, unread = {}, None, None, None, 1_000_000, None
            # Only the last turn's event matters, and a long turn writes megabytes after it, so the
            # file is read from its end, eight times as much at each try until one is found.
            while rollout and not turn:
                try:
                    with rollout.open("rb") as handle:
                        lines = [handle.readline()]
                        start = max(len(lines[0]), rollout.stat().st_size - reach)
                        handle.seek(start)
                        lines += handle.read().splitlines()
                except OSError as exc:
                    unread = f"cannot read {rollout}: {exc}"
                    break
                for line in lines:
                    if not any(mark in line for mark in (b'"session_meta"', b'"task_', b'"turn_aborted"')):
                        continue
                    try:
                        event = json.loads(line)
                        payload = event["payload"]
                        if event["type"] == "session_meta":
                            meta = meta or dict(payload)
                        elif event["type"] == "event_msg" and payload["type"] in ("task_started", "task_complete", "turn_aborted"):
                            turn, turn_at = payload["type"], parse_time(event.get("timestamp"))
                            # A turn stopped by an error, a usage limit say, is written as complete.
                            error = payload.get("error")
                    except (ValueError, KeyError, TypeError):
                        continue  # a line still being written, or a shape this reader does not know
                if start == len(lines[0]):
                    break
                reach *= 8
            wrote = file_time(rollout) if rollout else None
            updated = max(filter(None, (wrote, turn_at, parse_time(row.get("updated_at_ms") or row.get("updated_at") or row.get("updatedAt")))), default=None)
            if updated and observed_at - updated > timedelta(days=self.days):
                older += 1
                continue
            if unread:
                batch.issues.append(unread)
            if isinstance(error, dict):
                error = error.get("codex_error_info") or "error"
            if isinstance(error, dict):  # a kind that carries details of its own
                error = next(iter(error))
            goal = goals.get(session_id, {})
            source, parent = row.get("source") or meta.get("source"), None
            # A helper thread's source is an object, written out as text in the database, naming its parent.
            if isinstance(source, dict) or str(source).startswith("{"):
                found = re.search(r'"parent_thread_id"\s*:\s*"([^"]+)"', source if isinstance(source, str) else json.dumps(source))
                source, parent = "subagent" if "subagent" in source else "other", found.group(1) if found else None
            if row.get("archived"):
                status, reason = "complete", "the thread is archived"
            elif turn is None:
                status, reason = "unknown", "no rollout says how its last turn went"
            else:
                # A finished `codex exec` or helper thread is over; an interactive thread waits for its next prompt.
                status, reason = turn_status(turn == "task_started", "failed" if error else "waiting" if source not in ("exec", "subagent") else "gone" if turn == "turn_aborted" else "complete", updated, observed_at)
                if status in ("waiting", "failed") and goal.get("status") in GOAL_STATUS and goal["status"] != "active":
                    status, reason = GOAL_STATUS[goal["status"]], f"its goal is {goal['status'].replace('_', ' ')}"
            git = meta.get("git") if isinstance(meta.get("git"), dict) else {}
            native = {"liveness": "inferred" if status == "active" else "unknown", "livenessReason": reason, "lastTurnEvent": turn, "error": str(error)[:200] if error else None,
                      "model": row.get("model"), "sessionKind": source, "parentId": parent, "branch": row.get("git_branch") or git.get("branch"),
                      "tokensUsed": row.get("tokens_used"), "goalStatus": goal.get("status"), "goalTokensUsed": goal.get("tokens_used"), "goalTokenBudget": goal.get("token_budget")}
            batch.observations.append(Observation(
                id=f"codex:{session_id}", kind="native-session", provider=self.name, status=status,
                source=str(rollout or row.get("_source")), observed_at=observed_at,
                title=str(row.get("name") or row.get("thread_name") or row.get("title") or session_id)[:200],
                project_path=row.get("cwd") or meta.get("cwd"), worktree_path=row.get("worktree"),
                started_at=parse_time(row.get("created_at_ms") or row.get("created_at") or meta.get("timestamp")), updated_at=updated,
                freshness_data=freshness(observed_at, updated, self.stale_seconds, reason="the last write to the session's files"),
                attributes={key: value for key, value in native.items() if value is not None},
            ))
        if batch.issues:
            batch.status = "degraded"
        if older:
            batch.issues.append(f"{older} sessions older than {self.days} days are not listed")
        return batch
