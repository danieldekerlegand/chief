"""OpenCode sessions from its local database.

The database is not a documented interface. Only session rows and each last message's metadata are
read: the text of a conversation is in another table, which this adapter never opens.
"""
from __future__ import annotations

import json
import sqlite3
from datetime import datetime, timedelta
from pathlib import Path

from .base import Observation, ObservationBatch, freshness, parse_time, read_sqlite, turn_status, utc_now

LAST_MESSAGES = """select session_id, data from message m
where id = (select id from message where session_id = m.session_id order by time_created desc, id desc limit 1)"""


class OpenCodeAdapter:
    name = "opencode"

    def __init__(self, data_dir: Path, stale_seconds: int = 86_400, days: int = 30) -> None:
        self.database = data_dir.expanduser() / "opencode.db"
        self.stale_seconds = stale_seconds
        self.days = days

    def collect(self, now: datetime | None = None) -> ObservationBatch:
        observed_at = now or utc_now()
        batch = ObservationBatch(self.name, observed_at, capabilities={"sessionInventory": True, "liveness": False, "events": False})
        try:
            if not self.database.is_file():
                raise OSError("not found")
            sessions = read_sqlite(self.database, "select * from session")
            last = {}
            for row in read_sqlite(self.database, LAST_MESSAGES):
                try:
                    message = json.loads(row["data"])
                    if message["role"] not in ("user", "assistant") or not isinstance(message["time"], dict):
                        raise ValueError("not a message")
                    last[row["session_id"]] = message
                except (ValueError, KeyError, TypeError) as exc:
                    batch.issues.append(f"cannot read the last message of session {row['session_id']}: {exc}")
            children = {}
            for row in sessions:
                children[row.get("parent_id")] = children.get(row.get("parent_id"), 0) + 1
            older = 0
            for row in sessions:
                message = last.get(row["id"]) or {}
                times = message.get("time") or {}
                updated = max(filter(None, map(parse_time, (row.get("time_updated"), times.get("created"), times.get("completed")))), default=None)
                if updated and observed_at - updated > timedelta(days=self.days):
                    older += 1
                    continue
                failure = message.get("error")
                error = str(failure.get("name") if isinstance(failure, dict) else failure) if failure else None
                # A prompt with no reply yet, a reply still being written, or one that called tools.
                running = not error and (message.get("role") == "user" or not times.get("completed") or message.get("finish") == "tool-calls")
                if row.get("time_archived"):
                    status, reason = "complete", "the session is archived"
                elif not message:
                    status, reason = "unknown", "its last message is missing or could not be read"
                else:
                    status, reason = turn_status(running, "failed" if error and "Abort" not in error else "waiting", updated, observed_at)
                try:
                    model = json.loads(row.get("model") or "null")
                except ValueError:
                    model = row["model"]
                native = {"liveness": "inferred" if status == "active" else "unknown", "livenessReason": reason, "agent": row.get("agent"),
                          "model": model.get("id") if isinstance(model, dict) else model, "parentId": row.get("parent_id"), "subagents": children.get(row["id"]), "error": error,
                          "cost": row.get("cost"), "tokensUsed": sum(count for kind in ("input", "output", "reasoning") if isinstance(count := row.get(f"tokens_{kind}"), int)) or None}
                batch.observations.append(Observation(
                    id=f"opencode:{row['id']}", kind="native-session", provider=self.name, status=status, source=str(self.database),
                    observed_at=observed_at, title=str(row.get("title") or row["id"])[:200], project_path=row.get("directory"),
                    started_at=parse_time(row.get("time_created")), updated_at=updated,
                    freshness_data=freshness(observed_at, updated, self.stale_seconds, reason="the last write to the session"),
                    attributes={key: value for key, value in native.items() if value is not None},
                ))
            if batch.issues:
                batch.status = "degraded"
            if older:
                batch.issues.append(f"{older} sessions older than {self.days} days are not listed")
        except (sqlite3.Error, OSError, ValueError, KeyError, AttributeError) as exc:
            batch.status = "degraded" if batch.observations else "unavailable"
            batch.issues.append(f"cannot read {self.database}: {exc}")
        return batch
