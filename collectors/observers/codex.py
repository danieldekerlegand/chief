"""Codex sessions from its local state: the thread database, the rollouts and the goals.

None of these files is a documented interface. Whatever is missing or has changed shape is reported
as an issue and leaves the field unknown. Prompts and replies are never read into a record, except
the title Codex gives a thread, which may quote the first prompt.
"""
from __future__ import annotations

import json
import sqlite3
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any

from .base import Observation, ObservationBatch, file_time, freshness, load_json_lines, parse_time, read_sqlite, turn_status, utc_now

TAIL_BYTES = 1_000_000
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
            meta, turn, turn_at = self._rollout(rollout) if rollout else ({}, None, None)
            wrote = file_time(rollout) if rollout else None
            updated = max(filter(None, (wrote, turn_at, parse_time(row.get("updated_at_ms") or row.get("updated_at") or row.get("updatedAt")))), default=None)
            if updated and observed_at - updated > timedelta(days=self.days):
                older += 1
                continue
            goal = goals.get(session_id, {})
            source = row.get("source") or meta.get("source")
            if row.get("archived"):
                status, reason = "complete", "the thread is archived"
            elif turn is None:
                status, reason = "unknown", "no rollout says how its last turn went"
            else:
                # A finished `codex exec` is over; an interactive thread waits for its next prompt.
                status, reason = turn_status(turn == "task_started", "complete" if source == "exec" else "waiting", updated, observed_at)
                if status == "waiting" and goal.get("status") in GOAL_STATUS and goal["status"] != "active":
                    status, reason = GOAL_STATUS[goal["status"]], f"its goal is {goal['status'].replace('_', ' ')}"
            git = meta.get("git") if isinstance(meta.get("git"), dict) else {}
            native = {"liveness": "inferred" if status == "active" else "unknown", "livenessReason": reason, "lastTurnEvent": turn,
                      "model": row.get("model"), "sessionKind": source if isinstance(source, str) else None, "branch": row.get("git_branch") or git.get("branch"),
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

    @staticmethod
    def _rollout(path: Path) -> tuple[dict[str, Any], str | None, datetime | None]:
        """What a rollout says of its session, its last turn event and when that was."""
        meta, turn, at = {}, None, None
        try:
            with path.open("rb") as handle:
                first = handle.readline()
                # Rollouts grow to many megabytes, and only the end says how the last turn went.
                handle.seek(max(len(first), path.stat().st_size - TAIL_BYTES))
                lines = handle.read().splitlines()
        except OSError:
            return meta, turn, at
        for line in [first, *lines]:
            if b'"session_meta"' not in line and b'"task_' not in line and b'"turn_aborted"' not in line:
                continue
            try:
                row = json.loads(line)
                payload = row["payload"]
                if row["type"] == "session_meta":
                    meta = meta or dict(payload)
                elif row["type"] == "event_msg" and payload["type"] in ("task_started", "task_complete", "turn_aborted"):
                    turn, at = payload["type"], parse_time(row.get("timestamp"))
            except (ValueError, KeyError, TypeError):
                continue
        return meta, turn, at
