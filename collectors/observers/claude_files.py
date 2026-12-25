"""Claude Code sessions, loops and wakeups from its local files.

`sessions/<pid>.json` names every running session and `projects/*/<session>.jsonl` is each one's
transcript. Neither is a documented interface. A transcript is read for its times, its directory and
branch, how its last turn ended, and the timers it set; prompts, replies and tool output are not
carried into a record.
"""
from __future__ import annotations

import json
import os
import re
from datetime import datetime, timedelta, timezone, tzinfo
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from .base import CommandRunner, Observation, ObservationBatch, file_time, freshness, iso, parse_time, subprocess_runner, turn_status, utc_now
from .claude import STATUS

TIMERS = re.compile(rb'"name":"(ScheduleWakeup|CronCreate|CronDelete|mcp__[\w-]*__(?:send_later|create_trigger|update_trigger|delete_trigger))"')
CLOUD = {"send_later", "create_trigger", "update_trigger", "delete_trigger"}


def next_match(cron: str, after: datetime, zone: tzinfo | None = None) -> datetime | None:
    """When a five-field cron expression next comes round within a year.

    It is read in the time zone it names, else in ``zone``, else in this machine's, whose clock may
    change before that time comes.
    """
    fields = cron.split()
    try:
        if fields and fields[0].startswith("CRON_TZ="):
            zone = ZoneInfo(fields.pop(0).partition("=")[2])
        allowed = []
        for field, (low, high) in zip(fields, ((0, 59), (0, 23), (1, 31), (1, 12), (0, 7)), strict=True):
            values = set()
            for part in field.split(","):
                span, _, step = part.partition("/")
                first, _, end = span.partition("-")
                start, stop = (low, high) if span == "*" else (int(first), int(end or (high if step else first)))
                values.update(range(start, stop + 1, int(step or 1)))
            allowed.append(values)
    except (ValueError, ZoneInfoNotFoundError):
        return None
    minutes, hours, days, months, weekdays = allowed
    moment = after.astimezone(zone).replace(second=0, microsecond=0)
    if zone is None:  # the clock on the wall, until the day is known
        moment = moment.replace(tzinfo=None)
    end = moment + timedelta(days=366)
    moment += timedelta(minutes=1)
    while moment < end:
        by_date, by_weekday = moment.day in days, bool({moment.isoweekday() % 7, moment.isoweekday()} & weekdays)
        # When both are given, cron runs on either.
        if moment.month not in months or not (by_date and by_weekday if "*" in (fields[2][0], fields[4][0]) else by_date or by_weekday):
            moment = moment.replace(hour=0, minute=0) + timedelta(days=1)
        elif moment.hour not in hours:
            moment = moment.replace(minute=0) + timedelta(hours=1)
        elif moment.minute not in minutes:
            moment += timedelta(minutes=1)
        else:
            found = moment if moment.tzinfo else moment.astimezone()
            # In the hour that comes twice, the first one may be over.
            return found if found > after else moment.replace(fold=1).astimezone()
    return None


def _asked_by(line: bytes, session_id: str) -> str | None:
    """The other session this row was first written for, if there is one."""
    try:
        asked = json.loads(line).get("requestSessionId")
        return str(asked) if asked not in (None, session_id) else None
    except (ValueError, AttributeError):
        return None


def timer_keys(name: str, given: dict[str, Any], result: dict[str, Any], folder: Path) -> list[tuple]:
    """What a row says of which timers, so that two transcripts naming one timer can be told."""
    if name == "session_cron_carry":
        wake = given.get("wakeup") if isinstance(given.get("wakeup"), dict) else {}
        jobs = [task.get("id") for task in [*(given.get("tasks") or []), *(given.get("otherArmed") or [])]] + list(given.get("ended") or [])
    else:
        wake = {**given, **result} if name == "ScheduleWakeup" else {}
        jobs = [result.get("id")] if name == "CronCreate" else []
    return [("job", str(job)) for job in jobs] + ([("wakeup", folder, parse_time(wake["scheduledFor"]), str(wake.get("reason") or "")[:300])] if wake.get("scheduledFor") else [])


class ClaudeFilesAdapter:
    name = "claude-files"

    def __init__(self, claude_home: Path, stale_seconds: int = 86_400, days: int = 14, runner: CommandRunner = subprocess_runner) -> None:
        self.home = claude_home.expanduser()
        self.stale_seconds = stale_seconds
        self.days = days
        self.runner = runner

    def collect(self, now: datetime | None = None) -> ObservationBatch:
        observed_at = now or utc_now()
        batch = ObservationBatch(self.name, observed_at, capabilities={"sessionInventory": True, "liveness": True, "events": False, "loopSchedule": True})
        if not (self.home / "projects").is_dir() and not (self.home / "sessions").is_dir():
            batch.status = "unavailable"
            batch.issues.append(f"no Claude Code sessions under {self.home}")
            return batch
        live: dict[str, dict[str, Any]] = {}
        ended: dict[str, dict[str, Any]] = {}
        try:
            machine = Path("/etc/machine-id")  # one without it, as in a container, is written with none
            here = f"linux:{machine.read_text().strip() if machine.exists() else ''}:{os.readlink('/proc/self/ns/pid')}"
        except OSError:
            here = None
        for path in sorted((self.home / "sessions").glob("*.json")):
            try:
                entry = json.loads(path.read_text(encoding="utf-8"))
                stat = Path(f"/proc/{int(entry['pid'])}/stat")
                # A pid means something only on the machine and in the namespace that gave it out.
                if entry.get("pidDomain") not in (None, here) and (here or str(entry["pidDomain"]).startswith("linux:")):
                    continue
                if stat.exists():
                    # The pid may belong to another process by now; its start time tells.
                    fields = stat.read_text().rpartition(")")[2].split()
                    running = str(entry.get("procStart")) in (fields[19], "None") and fields[0] != "Z"
                elif Path("/proc/self").exists():
                    running = False
                else:
                    found = self.runner(("ps", "-o", "command=", "-p", str(entry["pid"])))
                    running = found.returncode == 0 and "claude" in found.stdout.lower()
                (live if running else ended)[str(entry["sessionId"])] = entry
            except (OSError, RuntimeError, ValueError, KeyError, TypeError) as exc:
                batch.issues.append(f"cannot read {path}: {exc}")
        older, read = 0, []
        for path in sorted((self.home / "projects").glob("*/*.jsonl")):
            wrote = file_time(path)
            if path.stem not in live and wrote and observed_at - wrote > timedelta(days=self.days):
                older += 1
                continue
            try:
                facts = self._transcript(path)
            except OSError as exc:
                batch.issues.append(f"cannot read {path}: {exc}")
                continue
            read.append((path, facts))
        # A fork takes the jobs of a session that is over, and of one that still runs none. Whoever wrote
        # after the fork had begun was running then. A wakeup and the cloud's timers are never taken.
        known = {path.stem: facts for path, facts in read}
        for path, facts in sorted(read, key=lambda item: item[1]["first"].timestamp() if item[1].get("first") else 0):
            began, of = facts.get("first"), facts.get("fork", {}).get("of")
            seen = max(filter(None, (known.get(of, {}).get("last"), parse_time(ended.get(of, {}).get("updatedAt")))), default=None)
            if of and began and of not in live and not (seen and seen > began):
                # A fork of a fork gets no more than that one held.
                held = {(name, at) for name, _, _, at in known[of]["calls"]} if of in known else None
                facts["calls"][:0] = [
                    (name, {"tasks": given.get("tasks"), "ended": given.get("ended")} if name == "session_cron_carry" else given, result, at)
                    for name, given, result, at in facts["fork"]["calls"] 
                    if name in ("CronCreate", "CronDelete", "session_cron_carry") and (held is None or (name, at) in held)]
        # /clear and /branch carry a session's timers into a new transcript, and the old one never says so.
        # Each timer belongs to the last transcript to speak of it. Only a job Claude numbered can be told
        # apart anywhere; a wakeup is known by its time and reason, inside one project.
        jobs, owner = {}, {}
        for path, facts in sorted(read, key=lambda item: (item[1]["last"].timestamp() if item[1].get("last") else 0, "left" in item[1])):
            for name, given, result, at in facts["calls"]:
                if name == "CronCreate":
                    jobs[str(result.get("id"))] = result
                for key in timer_keys(name, given, result, path.parent) if at else ():
                    if key not in owner or at >= owner[key][0]:
                        owner[key] = (at, path)
        # What a later session says of a cloud timer goes to the one that set it, and a job that any
        # session deleted is gone from all of them.
        said, setter, deleted = {}, {}, set()
        for path, facts in sorted(read, key=lambda item: item[1]["last"].timestamp() if item[1].get("last") else 0):
            for call in [call for call in facts["calls"] if call[0] in CLOUD and call[3]]:
                name, given, result, at = call
                key = str(result.get("trigger_id") or result.get("id") or given.get("trigger_id"))
                facts["calls"].remove(call)
                if call not in said.setdefault(key, []):
                    said[key].append(call)
                rank = (name not in ("send_later", "create_trigger"), at)
                if key not in setter or rank <= setter[key][0]:
                    setter[key] = (rank, facts["calls"])
            deleted |= {str(given.get("id")) for name, given, _, _ in facts["calls"] if name == "CronDelete"}
        for key, calls in said.items():
            setter[key][1].extend(sorted(calls, key=lambda call: call[3]))
        for path, facts in read:
            facts["deleted"] = deleted
            facts["jobs"], facts["moved"] = jobs, {key for key, (_, holder) in owner.items() if holder != path}
            facts["project"] = path.parent
            batch.observations.append(self._session(path.stem, live.get(path.stem), path.stem in ended, facts, str(path), observed_at))
        for session_id in live.keys() - {path.stem for path, _ in read}:
            batch.observations.append(self._session(session_id, live[session_id], False, {}, str(self.home / "sessions"), observed_at))
        # A session resumed from another directory has two transcripts, and the newer one speaks for it.
        batch.observations.sort(key=lambda item: item.updated_at.timestamp() if item.updated_at else 0, reverse=True)
        if batch.issues:
            batch.status = "degraded"
        if older:
            batch.issues.append(f"{older} sessions older than {self.days} days are not listed")
        return batch

    def _session(self, session_id: str, entry: dict[str, Any] | None, ended: bool, facts: dict[str, Any], source: str, now: datetime) -> Observation:
        updated = max(filter(None, (facts.get("last"), parse_time((entry or {}).get("updatedAt")))), default=None)
        if entry:
            status, reason = STATUS.get(str(entry.get("status")).lower(), "unknown"), "its process is running and reports this status"
        elif ended:
            status, reason = "gone", "its process has ended"
        elif facts.get("open") is None:
            status, reason = "unknown", "its transcript does not say how the last turn went"
        else:
            # Its process may run on another machine that shares these files, so absence proves nothing.
            status, reason = turn_status(facts["open"], "waiting", updated, now)
            if status == "waiting":
                status, reason = "unknown", "its last turn ended, and no process here is running it"
        entry = entry or {}
        native = {
            "liveness": "process" if entry else "inferred" if status == "active" else "unknown", "livenessReason": reason, "nativeStatus": entry.get("status"),
            "pid": entry.get("pid"), "sessionKind": entry.get("kind"), "model": facts.get("model"), "branch": facts.get("branch"), "detached": facts.get("detached"),
            "subagents": facts.get("subagents"), "loop": self._loop(facts, bool(entry), ended, now, parse_time(entry.get("startedAt"))),
        }
        return Observation(
            id=f"claude:{session_id}", kind="native-session", provider=self.name, status=status, source=source, observed_at=now,
            title=str(entry.get("name") or facts.get("title") or session_id)[:200], project_path=facts.get("cwd") or entry.get("cwd"),
            started_at=facts.get("first") or parse_time(entry.get("startedAt")), updated_at=updated,
            freshness_data=freshness(now, updated, self.stale_seconds, reason="the last line of its transcript"),
            attributes={key: value for key, value in native.items() if value is not None},
        )

    @staticmethod
    def _loop(facts: dict[str, Any], live: bool, ended: bool, now: datetime, started: datetime | None) -> dict[str, Any] | None:
        """The timers a session set that still stand, and how often one has woken it."""
        if not facts.get("calls"):
            return None
        wakeup, wakeups, crons, cloud = None, 0, {}, {}
        for name, given, result, at in facts["calls"]:
            key = str(result.get("trigger_id") or result.get("id") or given.get("trigger_id") or given.get("id"))
            if name == "session_cron_carry":
                # Claude's own word on the wakeup that stands: none, once Esc has cancelled it.
                stands = given.get("wakeup")
                wakeup = {"at": parse_time(stands.get("scheduledFor")), "name": str(stands.get("reason") or "")[:300], "set": at} if isinstance(stands, dict) else None
                # And on its jobs: `tasks` stand, and so does what this process had armed already, until
                # another process takes the session up. One that outlives sessions is not in this list.
                armed = [*(given.get("tasks") or []), *(given.get("otherArmed") or [] if not (started and at and started > at) else [])]
                crons = {key: item for key, item in crons.items() if item["durable"]} | {str(task["id"]): {
                    "cron": task.get("cron"), "recurring": bool(task.get("recurring")), "set": parse_time(task.get("createdAt")), "durable": False,
                    "first": parse_time(facts["jobs"].get(str(task["id"]), {}).get("nextFireAt"))} for task in armed}
                for gone in given.get("ended") or []:
                    crons.pop(str(gone), None)
            elif name == "ScheduleWakeup":
                wakeup = None if given.get("stop") else {"at": parse_time(result.get("scheduledFor")), "name": str(given.get("reason") or "")[:300], "set": at}
            elif name == "scheduled_task_fire":
                wakeups += 1
            elif name == "CronCreate":
                crons[key] = {"cron": given.get("cron"), "recurring": given.get("recurring", True) is not False, "set": at, "durable": bool(given.get("durable")), "first": parse_time(result.get("nextFireAt"))}
            elif name == "delete_trigger":
                cloud.pop(key, None)
            elif name in ("send_later", "create_trigger", "update_trigger"):
                known = {} if given.get("run_once_at") else cloud.get(key, {})
                cloud[key] = {
                    "at": next(filter(None, (parse_time(value) for value in (result.get("fire_at"), result.get("next_run_at"), result.get("run_once_at"), given.get("run_once_at")))), known.get("at")),
                    "cron": result.get("cron_expression") or given.get("cron_expression") or known.get("cron"), "name": given.get("name") or known.get("name") or result.get("name"),
                }
                # One that is switched off keeps its schedule, and stays off until something says otherwise.
                enabled = next((value for value in (given.get("enabled"), result.get("enabled")) if value is not None), None)
                cloud[key]["off"] = not enabled if enabled is not None else bool(known.get("off"))
                # Where another session does the work, this one's silence says nothing about it.
                cloud[key]["elsewhere"] = bool(given.get("create_new_session_on_fire") or given.get("persistent_session_id") or known.get("elsewhere"))
        crons = {key: item for key, item in crons.items() if ("job", key) not in facts["moved"] and key not in facts["deleted"]}
        if wakeup and ("wakeup", facts["project"], wakeup["at"], wakeup["name"]) in facts["moved"]:
            wakeup = None
        # A process that takes a session up arms its jobs again, but not its wakeup.
        if wakeup and started and wakeup["set"] and wakeup["set"] < started:
            wakeup = None
        # A timer in the session dies with it, except one that was asked to outlive it.
        if ended:
            wakeup, crons = None, {key: item for key, item in crons.items() if item["durable"]}
        last = facts.get("last")
        # Any session in the project runs a durable job, and writes that into the project's own list.
        listed = {}
        if any(item["durable"] for item in crons.values()):
            try:
                tasks = json.loads((Path(facts["folder"]) / ".claude/scheduled_tasks.json").read_text(encoding="utf-8"))["tasks"]
                listed = {str(task["id"]): task for task in tasks}
                crons = {key: item for key, item in crons.items() if not item["durable"] or key in listed}
            except (OSError, ValueError, KeyError, TypeError):
                pass  # without a list to go by, a job is as its own session left it
        for key, item in crons.items():
            fired = parse_time(listed.get(key, {}).get("lastFiredAt"))
            # A one-time job is over once its time has come; a recurring one comes round again. With no
            # process known to run it, it is due from the last sign of life, so it shows as overdue.
            since = max(filter(None, (now if live else last, fired)), default=None) if item["recurring"] else None
            given, start = next_match(str(item["cron"]), item["set"] or now), max(filter(None, (item["set"], since)), default=now)
            # Claude shifts each job by a fixed delay, which the time it named for the first run shows.
            shift = item["first"] - given if item["first"] and given else timedelta(0)
            again = next_match(str(item["cron"]), start - shift) if item["recurring"] else None
            # A shift longer than the wait would put the first run before the time Claude gave for it.
            item["at"] = max(filter(None, (again + shift, item["first"]))) if again else None if item["recurring"] else item["first"] or given
        crons = {key: item for key, item in crons.items() if (
            # Claude Code drops a recurring job after thirty days.
            not item["set"] or now - item["set"] < timedelta(days=30) if item["recurring"] else not item["at"] or item["at"] > (now if live else last or now))}
        cloud = {key: item for key, item in cloud.items() if not item["off"]}
        for item in cloud.values():
            # The cloud goes on firing whether or not this session writes anything.
            if item["cron"] and not (item["at"] and item["at"] > now):
                item["at"] = next_match(item["cron"], now, timezone.utc)
        cloud = {key: item for key, item in cloud.items() if item["cron"] or (item["at"] and item["at"] > (now if item["elsewhere"] else last or now))}
        # One whose time came before the last thing the session wrote has fired.
        pending = [item for item in [wakeup, *crons.values(), *cloud.values()] if item and item["at"] and not (last and item["at"] <= last)]
        coming = min(pending, key=lambda item: item["at"], default=None)
        return {
            "wakeups": wakeups, "nextWakeupAt": iso(coming["at"]) if coming else None, "overdue": coming["at"] < now if coming else False,
            "reason": coming.get("name") if coming else None,
            "schedules": [*({"cron": item["cron"], "recurring": item["recurring"]} for item in crons.values()), *({"cron": item["cron"], "name": item["name"]} if item["cron"] else {"at": iso(item["at"]), "name": item["name"]} for item in cloud.values())],
        }

    @staticmethod
    def _transcript(path: Path) -> dict[str, Any]:
        facts: dict[str, Any] = {"subagents": len(list((path.parent / path.stem / "subagents").glob("agent-*.jsonl"))) or None}
        calls: dict[str, tuple[str, dict[str, Any]]] = {}
        done = facts["calls"] = []
        final = whole = spoke = copied = None
        with path.open("rb") as handle:
            for line in handle:
                # A transcript runs to many megabytes, so a line is parsed only when it can matter.
                turn = b'"type":"assistant"' in line or b'"type":"user"' in line
                # Other rows repeat what a turn said, and a timer counted twice is a timer too many.
                timer = turn and (TIMERS.search(line) or any(key.encode() in line for key in calls)) or b'"type":"session_cron_carry"' in line or b'"subtype":"scheduled_task_fire"' in line
                if turn and b'"isSidechain":true' not in line:
                    # An error Claude Code reports itself is written as a model called <synthetic>.
                    spoke = line if b'"type":"assistant"' in line and b'"model":"<synthetic>"' not in line and line.endswith(b"\n") else spoke
                    final = line
                    whole = line if line.endswith(b"\n") else whole  # the last one may still be being written
                if b'"type":"assistant"' in line and (copied or b'"requestSessionId":"' in line):
                    # --fork-session copies what another session said, and what it set is not this one's.
                    # /branch copies too, says so in every line, and takes the timers along.
                    was, copied = copied, None if b'"forkedFrom":{' in line else _asked_by(line, path.stem)
                    if was or copied:
                        facts["fork"] = {"of": copied or was, "calls": [*facts.get("fork", {}).get("calls", []), *done]}
                        done.clear()
                        calls.clear()
                        facts.pop("first", None)  # it began when it first spoke for itself
                if not timer and "first" in facts and b'-title"' not in line:
                    continue
                try:
                    row = json.loads(line)
                    if "first" not in facts and row.get("cwd") and "forkedFrom" not in row:
                        facts["first"] = parse_time(row.get("timestamp"))
                    if "forkedFrom" in row:
                        facts["left"] = True  # it wins a tie with the session it left
                    if row.get("cwd"):
                        facts.setdefault("folder", row["cwd"])
                    if row.get("type") in ("custom-title", "ai-title"):
                        facts["title"] = row.get("customTitle") or row.get("aiTitle") or facts.get("title")
                    if (row.get("attachment") or {}).get("type") == "session_cron_carry":
                        done.append(("session_cron_carry", row["attachment"], {}, parse_time(row.get("timestamp"))))
                    if row.get("subtype") == "scheduled_task_fire":
                        done.append(("scheduled_task_fire", {}, {}, parse_time(row.get("timestamp"))))
                    if row.get("type") not in ("user", "assistant"):
                        continue
                    content = (row.get("message") or {}).get("content")
                    for block in content if timer and isinstance(content, list) else []:
                        if block.get("type") == "tool_use" and TIMERS.fullmatch(f'"name":"{block["name"]}"'.encode()):
                            calls[block["id"]] = (block["name"].rpartition("__")[2], block["input"])
                        elif block.get("type") == "tool_result" and block.get("tool_use_id") in calls:
                            name, given = calls.pop(block["tool_use_id"])
                            said = block.get("content")
                            text = said if isinstance(said, str) else "".join(part.get("text", "") for part in said or [])
                            result = row.get("toolUseResult") if isinstance(row.get("toolUseResult"), dict) else json.loads(text) if text.startswith("{") else {}
                            if not block.get("is_error"):  # a refused timer was never set
                                done.append((name, given, result["trigger"] if isinstance(result.get("trigger"), dict) else result, parse_time(row.get("timestamp"))))
                except (ValueError, KeyError, TypeError, AttributeError):
                    continue  # a line still being written, or a shape this reader does not know
        if copied:  # and has not answered since
            facts["fork"]["calls"] += done
            done.clear()
        try:
            row = json.loads(whole or final or b"{}")
            message = row.get("message") or {}
            facts.update(cwd=row.get("cwd"), detached=row.get("gitBranch") == "HEAD" or None, branch=row.get("gitBranch") if row.get("gitBranch") != "HEAD" else None, last=parse_time(row.get("timestamp")), model=(json.loads(spoke).get("message") or {}).get("model") if spoke else None)
            content = message.get("content")
            text = content if isinstance(content, str) else "".join(str(part.get("text", "")) for part in (content if isinstance(content, list) else []) if isinstance(part, dict))
            # Esc and a command Claude Code answers itself, /clear or /exit say, are written as the user's
            # words and open no turn. A command that prompts the model starts with its message instead.
            if whole == final and text.startswith(("[Request interrupted by user", "<local-command-", "<command-name>")):
                facts["open"] = False
            elif row:
                facts["open"] = whole != final or message.get("stop_reason") not in ("end_turn", "stop_sequence", "max_tokens", "refusal")
        except (ValueError, AttributeError):
            pass
        return facts
