"""The adapters that read other tools' undocumented files. Every shape here was copied from files
the real tools wrote (Codex 0.180, OpenCode 1.19, Claude Code 2.1); every value is invented."""
import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from contextlib import closing
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest import mock

from collectors.gauntlet.validate_observation import validate_schema
from collectors.observers.base import CommandResult, read_sqlite
from collectors.observers.claude import ClaudeAdapter
from collectors.observers.claude_files import ClaudeFilesAdapter, next_match
from collectors.observers.codex import CodexAdapter
from collectors.observers.collect import collect
from collectors.observers.opencode import OpenCodeAdapter

NOW = datetime(2026, 1, 10, 12, 0, tzinfo=timezone.utc)
SCHEMA = Path(__file__).resolve().parents[3] / "packages/contracts/native-session.schema.json"


def ago(minutes):
    return (NOW - timedelta(minutes=minutes)).isoformat().replace("+00:00", "Z")


def ms(minutes):
    return int((NOW - timedelta(minutes=minutes)).timestamp() * 1000)


def lines(path, rows, minutes):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row, separators=(",", ":")) + "\n" for row in rows))
    os.utime(path, (ms(minutes) / 1000,) * 2)


class LocalFilesTest(unittest.TestCase):
    def setUp(self):
        # Claude's own schedules are read in the machine's time zone, and the times expected here are UTC's.
        zone = mock.patch.dict(os.environ, TZ="UTC"); zone.start(); time.tzset()
        self.addCleanup(time.tzset); self.addCleanup(zone.stop)
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)

    def database(self, name, *statements):
        with closing(sqlite3.connect(self.root / name)) as connection:
            for statement, *values in statements:
                connection.execute(statement, *values)
            connection.commit()

    def read(self, adapter):
        batch = adapter.collect(NOW)
        for item in batch.observations:
            self.assertEqual(validate_schema(item.to_native_session(), json.loads(SCHEMA.read_text()), schema_path=SCHEMA), [])
        return batch, {item.id.partition(":")[2]: item for item in batch.observations}

    def test_a_database_is_read_without_touching_its_directory(self):
        # The owner is another process, as it is in life: one process shares its shared memory with itself.
        owner = subprocess.Popen([sys.executable, "-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.execute('pragma journal_mode=wal'); c.execute('create table t (n)'); c.execute('insert into t values (7)'); c.commit(); print(1, flush=True); sys.stdin.read()", str(self.root / "live.db")], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.addCleanup(owner.communicate)
        owner.stdout.readline()
        for name in ("live.db", "live.db-wal"):  # what a killed owner leaves: a log and no shared memory
            (self.root / name.replace("live", "left")).write_bytes((self.root / name).read_bytes())
        self.database("rest.db", ["pragma journal_mode=wal"], ["create table t (n)"], ["insert into t values (7)"])
        look = lambda: {path.name: (path.stat().st_mtime_ns, path.read_bytes()) for path in self.root.iterdir()}
        before = look()
        for name in ("live.db", "left.db", "rest.db"):
            self.assertEqual(read_sqlite(self.root / name, "select n from t"), [{"n": 7}], name)
        self.assertEqual(look(), before)

    def test_codex_says_how_the_last_turn_went_and_never_trusts_an_old_open_one(self):
        ids = {name: f"00000000-0000-0000-0000-0000000000{n:02}" for n, name in enumerate(("done", "exec", "open", "killed", "goal", "old", "bare", "cut", "limit", "aide"))}
        event = lambda kind, minutes, **more: {"timestamp": ago(minutes), "type": "event_msg", "payload": {"type": kind, **more}}
        for name, last, minutes in (("done", "task_complete", 60), ("exec", "task_complete", 60), ("cut", "turn_aborted", 30), ("aide", "turn_aborted", 30), ("open", "task_started", 2), ("killed", "task_started", 300), ("goal", "turn_aborted", 30), ("old", "task_complete", 90000)):
            meta = {"timestamp": ago(minutes + 5), "type": "session_meta", "payload": {"id": ids[name], "timestamp": ago(minutes + 5), "cwd": "/w/pier", "source": {"subagent": {"thread_spawn": {"parent_thread_id": ids["cut"], "depth": 1}}} if name == "aide" else "exec" if name in ("exec", "cut") else "cli", "git": {"branch": "pear"}, "base_instructions": "secret"}}
            lines(self.root / f"sessions/2026/01/09/rollout-2026-01-09T00-00-00-{ids[name]}.jsonl", [meta, event("task_started", minutes + 4), event(last, minutes)], minutes)
        lines(self.root / f"sessions/2026/01/09/rollout-2026-01-09T00-00-00-{ids['limit']}.jsonl", [event("task_started", 40), event("task_complete", 39, error={"message": "secret", "codex_error_info": "usage_limit_exceeded"})], 39)
        # A long turn writes megabytes after the line that opened it.
        with next(self.root.glob(f"sessions/2026/01/09/*{ids['open']}.jsonl")).open("a") as handle:
            for _ in range(30): handle.write(json.dumps({"type": "response_item", "payload": {"text": 'said "task_started"' + "x" * 100_000}}) + "\n")
        os.utime(handle.name, (ms(2) / 1000,) * 2)
        self.database("state_4.sqlite", ["create table threads (id, title)"], ["insert into threads values (?, 'superseded')", (ids["done"],)])
        self.database("state_12.sqlite", ["create table threads (id, title, name, first_user_message, updated_at_ms, archived, tokens_used)"],
                      ["insert into threads values (?, 'Mend the pier', null, 'secret', ?, 0, 42)", (ids["done"], ms(60))], ["insert into threads values (?, 'Only a row', null, 'secret', ?, 0, 0)", (ids["bare"], ms(60))])
        self.database("goals_1.sqlite", ["create table thread_goals (thread_id, status, objective, tokens_used, token_budget)"], ["insert into thread_goals values (?, 'blocked', 'secret', 5, 10)", (ids["goal"],)])
        batch, found = self.read(CodexAdapter(self.root))
        self.assertEqual({name: found[ids[name]].status for name in ids if name != "old"},
                         {"done": "waiting", "exec": "complete", "open": "active", "killed": "unknown", "goal": "blocked", "bare": "unknown", "cut": "gone", "aide": "gone", "limit": "failed"})
        self.assertEqual((found[ids["aide"]].attributes["sessionKind"], found[ids["aide"]].attributes["parentId"]), ("subagent", ids["cut"]))
        self.assertEqual(found[ids["limit"]].attributes["error"], "usage_limit_exceeded")
        self.assertNotIn(ids["old"], found)
        self.assertIn("1 sessions older", batch.issues[-1])
        done = found[ids["done"]]
        self.assertEqual((done.title, done.project_path, done.attributes["branch"], done.attributes["tokensUsed"], batch.status), ("Mend the pier", "/w/pier", "pear", 42, "ok"))
        self.assertNotIn("secret", json.dumps(batch.to_dict()))

    def test_a_codex_database_of_another_shape_is_an_issue_and_loses_no_session(self):
        lines(self.root / "sessions/2026/01/10/rollout-2026-01-10T00-00-00-00000000-0000-0000-0000-000000000001.jsonl", [{"type": "event_msg", "timestamp": ago(1), "payload": {"type": "task_started"}}], 1)
        self.database("state_5.sqlite", ["create table something_else (id)"])
        batch, found = self.read(CodexAdapter(self.root))
        self.assertEqual((batch.status, [item.status for item in found.values()]), ("degraded", ["active"]))
        self.assertIn("state_5.sqlite", batch.issues[0])

    def test_opencode_reads_the_last_message_and_not_the_conversation(self):
        message = lambda **fields: json.dumps({"role": "assistant", "time": {"created": ms(3), "completed": ms(2)}, "finish": "stop", **fields})
        rows = {"done": message(), "writing": message(time={"created": ms(3)}, finish=None), "tools": message(finish="tool-calls"), "asked": json.dumps({"role": "user", "time": {"created": ms(3)}}),
                "aborted": message(error={"name": "MessageAbortedError"}), "failed": message(error={"name": "APIError"}), "killed": message(time={"created": ms(400)})}
        self.database("opencode.db", ["create table session (id, parent_id, title, directory, model, time_created, time_updated, time_archived)"], ["create table message (id, session_id, time_created, data)"],
                      *(["insert into session values (?, null, ?, '/w/pier', '{\"id\":\"m\"}', ?, ?, null)", (name, name, ms(500), ms(400 if name == "killed" else 3))] for name in rows),
                      ["insert into session values ('empty', 'done', 'x', '/w/pier', null, ?, ?, null)", (ms(5), ms(5))],
                      *(["insert into message values (?, ?, ?, ?)", (f"m1-{name}", name, ms(450), message(finish="tool-calls"))] for name in rows),
                      *(["insert into message values (?, ?, ?, ?)", (f"m2-{name}", name, ms(3), data)] for name, data in rows.items()))
        for name, data in (("odd", '{"role": "narrator"}'), ("cut", '{"role": "ass')):
            self.database("opencode.db", ["insert into session values (?, null, 'x', '/w/pier', 'm', ?, ?, null)", (name, ms(3), ms(3))], ["insert into message values (?, ?, ?, ?)", (name, name, ms(3), data)])
        batch, found = self.read(OpenCodeAdapter(self.root))
        self.assertEqual({name: item.status for name, item in found.items()},
                         {"done": "waiting", "writing": "active", "tools": "active", "asked": "active", "aborted": "waiting", "failed": "failed", "killed": "unknown", "empty": "unknown", "odd": "unknown", "cut": "unknown"})
        self.assertEqual((found["done"].attributes["subagents"], found["empty"].attributes["parentId"], batch.status, len(batch.issues)), (1, "done", "degraded", 2))
        self.assertEqual(OpenCodeAdapter(self.root / "none").collect(NOW).status, "unavailable")

    def transcript(self, name, minutes, *rows, stop="end_turn"):
        base = {"cwd": "/w/pier", "gitBranch": "pear", "isSidechain": False}
        lines(self.root / f"projects/-w-pier/{name}.jsonl", [
            {**base, "type": "user", "timestamp": ago(minutes + 60), "message": {"content": "secret"}}, *({**base, **row} for row in rows),
            {**base, "type": "assistant", "timestamp": ago(minutes), "message": {"model": "m", "stop_reason": stop, "content": [{"type": "text", "text": "secret"}]}}], minutes)

    def timer(self, name, given, result, minutes=10, **block):
        return ({"type": "assistant", "timestamp": ago(minutes), "message": {"content": [{"type": "tool_use", "id": f"t-{name}-{minutes}", "name": name, "input": given}]}},
                {"type": "user", "timestamp": ago(minutes), "message": {"content": [{"type": "tool_result", "tool_use_id": f"t-{name}-{minutes}", "content": json.dumps(result), **block}]}, "toolUseResult": result})

    def test_claude_transcripts_and_running_sessions(self):
        for name, minutes, stop in (("ended", 60, "end_turn"), ("open", 2, "tool_use"), ("killed", 300, "tool_use"), ("running", 1, "tool_use"), ("old", 90000, "end_turn")):
            self.transcript(name, minutes, stop=stop)
        (self.root / "projects/-w-pier/ended/subagents").mkdir(parents=True); (self.root / "projects/-w-pier/ended/subagents/agent-1.jsonl").write_text("")
        (self.root / "sessions").mkdir()
        stat = Path(f"/proc/{os.getpid()}/stat")
        started = stat.read_text().rpartition(")")[2].split()[19] if stat.exists() else None
        entry = {"pid": os.getpid(), "procStart": started, "sessionId": "running", "status": "idle", "name": "Pier", "kind": "interactive", "updatedAt": ms(1)}
        (self.root / "sessions/1.json").write_text(json.dumps(entry))
        if started:  # the pid of a session that is gone, in use by something else
            (self.root / "sessions/2.json").write_text(json.dumps({**entry, "procStart": "1", "sessionId": "ended"}))
        for name, more in (("dead", {}), ("abroad", {"pidDomain": "linux:another-machine:pid:[1]"})):  # both cut off mid-turn a minute ago
            self.transcript(name, 1, stop="tool_use")
            (self.root / f"sessions/{name}.json").write_text(json.dumps({**entry, "pid": 2**22 + 5, "sessionId": name, "status": "busy", **more}))
        ps = lambda argv: CommandResult(0, "/opt/claude") if argv[-1] == str(os.getpid()) else CommandResult(1, "")
        batch, found = self.read(ClaudeFilesAdapter(self.root, runner=ps))
        self.assertEqual({name: item.status for name, item in found.items()},
                         {"ended": "gone" if started else "unknown", "open": "active", "killed": "unknown", "running": "waiting", "dead": "gone", "abroad": "active"})
        self.assertEqual((found["running"].title, found["running"].attributes["branch"], found["ended"].attributes["subagents"], batch.status), ("Pier", "pear", 1, "ok"))
        self.assertNotIn("loop", found["ended"].attributes)
        self.assertNotIn("secret", json.dumps(batch.to_dict()))

    def test_claude_loops_say_when_they_wake_next(self):
        wake = lambda minutes, at, **given: self.timer("ScheduleWakeup", {"delaySeconds": 1500, "reason": "the build", "prompt": "secret", **given}, {"scheduledFor": ms(at)}, minutes)
        fire = {"type": "system", "subtype": "scheduled_task_fire", "timestamp": ago(6), "prompt": "secret"}  # what counts is a timer that went off, not one that was set
        self.transcript("waits", 5, *wake(30, 6), fire, *wake(6, -20))
        self.transcript("fired", 5, *wake(30, 6), fire)
        self.transcript("overdue", 60, *wake(61, 30))
        self.transcript("stopped", 5, *wake(30, -20), *self.timer("ScheduleWakeup", {"stop": True}, {}, 6))
        self.transcript("cron", 5, *self.timer("CronCreate", {"cron": "*/5 * * * *"}, {"id": "a164"}, 9), *self.timer("CronCreate", {"cron": "0 * * * *"}, {"id": "b164"}, 8), *self.timer("CronDelete", {"id": "a164"}, {}, 7))
        self.transcript("cloud", 5, *self.timer("mcp__remote__send_later", {"name": "Resume", "message": "secret"}, {"trigger_id": "x", "fire_at": ago(-90)}, 9),
                        *self.timer("mcp__remote__create_trigger", {"name": "Nope", "cron_expression": "0 1 * * *"}, "denied", 8, is_error=True))
        self.transcript("once", 5, *self.timer("CronCreate", {"cron": "* * * * *", "recurring": False}, {"id": "a1671"}, 60), *self.timer("CronCreate", {"cron": "nonsense", "recurring": False}, {"id": "b1672"}, 59))
        made = lambda key, **more: {"trigger": {"id": key, "enabled": True, **more}}
        create = "mcp__remote__create_trigger"
        self.transcript("routines", 5, *self.timer(create, {"name": "Gone", "cron_expression": "0 1 * * *"}, made("w"), 50), *self.timer(create, {"name": "Kept", "cron_expression": "0 2 * * *"}, made("y", next_run_at=ago(-600)), 49),
                        *self.timer(create, {"name": "Paused", "cron_expression": "0 3 * * *"}, made("z"), 48), *self.timer("mcp__remote__delete_trigger", {"trigger_id": "w"}, {}, 47),
                        *self.timer("mcp__remote__update_trigger", {"trigger_id": "z", "enabled": False}, made("z"), 46))
        self.transcript("left", 3 * 1440, *self.timer("CronCreate", {"cron": "*/5 * * * *"}, {"id": "a1731"}, 3 * 1440 + 10))
        hourly = {"name": "Hourly", "cron_expression": "7 * * * *", "create_new_session_on_fire": True}
        self.transcript("hourly", 600, *self.timer(create, hourly, made("h", next_run_at=ago(610)), 620), *self.timer(create, {"name": "Once", "run_once_at": ago(90), "create_new_session_on_fire": True}, made("o"), 619))
        batch, found = self.read(ClaudeFilesAdapter(self.root))
        loops = {name: item.attributes["loop"] for name, item in found.items()}
        self.assertEqual({name: (loop["wakeups"], loop["nextWakeupAt"], loop["overdue"], loop["reason"]) for name, loop in loops.items()}, {
            "waits": (1, ago(-20), False, "the build"), "fired": (1, None, False, None), "overdue": (0, ago(30), True, "the build"),
            "stopped": (0, None, False, None), "cron": (0, loops["cron"]["nextWakeupAt"], False, None), "cloud": (0, ago(-90), False, "Resume"), "once": (0, None, False, None), "left": (0, loops["left"]["nextWakeupAt"], True, None), "hourly": (0, loops["hourly"]["nextWakeupAt"], False, "Hourly"), "routines": (0, ago(-600), False, "Kept")})
        self.assertEqual(loops["cron"]["nextWakeupAt"], ago(0))  # due from the last write, with no process known to run it
        self.assertLess(loops["left"]["nextWakeupAt"], ago(3 * 1440 - 10))
        self.assertTrue(ago(0) < loops["hourly"]["nextWakeupAt"] <= ago(-61) and loops["hourly"]["nextWakeupAt"][14:16] == "07", loops["hourly"])
        self.assertEqual((loops["once"]["schedules"], loops["routines"]["schedules"]), ([{"cron": "nonsense", "recurring": False}], [{"cron": "0 2 * * *", "name": "Kept"}]))
        self.assertEqual((loops["cron"]["schedules"], loops["cloud"]["schedules"]), ([{"cron": "0 * * * *", "recurring": True}], [{"at": ago(-90), "name": "Resume"}]))
        self.assertNotIn("secret", json.dumps(batch.to_dict()))

    def test_the_next_time_a_schedule_comes_round(self):
        at = datetime(2026, 1, 10, 12, 0).astimezone()  # a Saturday
        for cron, day, hour, minute in (("*/5 * * * *", 10, 12, 5), ("0 9 * * 1-5", 12, 9, 0), ("30 8,20 * * *", 10, 20, 30), ("0 0 13 * 0", 11, 0, 0), ("15 3 * * 7", 11, 3, 15)):
            found = next_match(cron, at)
            self.assertEqual((found.day, found.hour, found.minute), (day, hour, minute), cron)
        self.assertEqual((next_match("0 0 1 6 *", at).month, next_match("0 0 1 6 *", at).day), (6, 1))
        self.assertEqual(next_match("CRON_TZ=Asia/Tokyo 0 9 * * *", at).astimezone(timezone.utc).hour, 0)
        self.assertEqual(next_match("0 9 * * *", at, timezone.utc).astimezone(timezone.utc).hour, 9)
        for cron in ("CRON_TZ=No/Where 0 9 * * *", "0 0 30 2 *", "* * *", "x * * * *"):
            self.assertIsNone(next_match(cron, at))

    def test_an_adapter_that_fails_costs_the_others_nothing(self):
        class Broken:
            name = "broken"
            def collect(self, now): raise TypeError("surprise")
        self.transcript("a", 1)
        found = collect([Broken(), ClaudeFilesAdapter(self.root, days=10**5)])
        self.assertEqual((len(found["nativeSessions"]), found["summary"]["unavailable"]), (1, 1))

    def test_words_that_open_no_turn(self):
        for name, content, status in (("esc", [{"type": "text", "text": "[Request interrupted by user]"}], "unknown"), ("exit", "<command-name>/exit</command-name>", "unknown"),
                                      ("clear", "<command-name>/clear</command-name>\n<command-message>clear</command-message>", "unknown"),
                                      ("local", "<local-command-stdout>Bye!</local-command-stdout>", "unknown"), ("asked", "<command-message>loop</command-message>\n<command-name>/loop</command-name>", "active"), ("odd", 7, "active")):
            self.transcript(name, 3)
            with (self.root / f"projects/-w-pier/{name}.jsonl").open("a") as handle: handle.write(json.dumps({"type": "user", "timestamp": ago(1), "message": {"content": content}}, separators=(",", ":")) + "\n")
            self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1][name].status, status, name)

    def test_a_last_line_still_being_written_costs_nothing(self):
        self.transcript("torn", 2)
        with (self.root / "projects/-w-pier/torn.jsonl").open("a") as handle: handle.write('{"type":"user","message":{"content":"sec')
        found = self.read(ClaudeFilesAdapter(self.root))[1]["torn"]
        self.assertEqual((found.status, found.project_path, found.attributes["branch"], found.updated_at), ("active", "/w/pier", "pear", NOW - timedelta(minutes=2)))

    def test_what_claude_says_of_its_own_timers_wins(self):
        wake = lambda at: self.timer("ScheduleWakeup", {"reason": "the build"}, {"scheduledFor": ms(-20)}, at)
        carry = lambda **more: {"type": "attachment", "timestamp": ago(6), "attachment": {"type": "session_cron_carry", "tasks": [], **more}}
        repeat = {"type": "api-request-blob", "message": wake(9)[0]["message"]}
        first = next_match("17 * * * *", NOW) + timedelta(minutes=7)
        for name, rows, expected in (("escaped", [*wake(9), carry()], (0, None, None)), ("kept", [*wake(9), repeat, carry(wakeup={"scheduledFor": ms(-20), "reason": "the build", "prompt": "secret"})], (0, ago(-20), "the build")),
                                     ("late", self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "a2271", "nextFireAt": first.timestamp() * 1000}, 4), (0, ago(-24), None)),
                                     ("month", self.timer("CronCreate", {"cron": "0 0 1 6 *", "recurring": False}, {"id": "a2281", "nextFireAt": ms(-9000)}, 4), (0, ago(-9000), None)),
                                     ("expired", self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "a2291"}, 31 * 1440), (0, None, None)), ("month-old", self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "a2292"}, 29 * 1440), (0, ago(-17), None))):
            self.transcript(name, 3, *rows)
            batch, found = self.read(ClaudeFilesAdapter(self.root))
            loop = found[name].attributes["loop"]
            self.assertEqual((loop["wakeups"], loop["nextWakeupAt"], loop["reason"]), expected, name)
        self.assertNotIn("secret", json.dumps(batch.to_dict()))
        (self.root / "sessions").mkdir(); (self.root / "sessions/1.json").write_text(json.dumps({"pid": 2**22 + 5, "sessionId": "kept"}))
        dead = self.read(ClaudeFilesAdapter(self.root, runner=lambda argv: CommandResult(1, "")))[1]["kept"]
        self.assertEqual((dead.status, dead.attributes["loop"]["nextWakeupAt"]), ("gone", None))  # it died with the session

    def test_timers_follow_the_session_and_end_with_it(self):
        job = {"id": "4d73836c", "cron": "17 * * * *", "prompt": "secret", "createdAt": ms(20), "recurring": True}
        first = NOW + timedelta(minutes=77)  # Claude's shift of an hour passes over the match at 12:17
        made = self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "4d73836c", "nextFireAt": first.timestamp() * 1000}, 20)
        wake = self.timer("ScheduleWakeup", {"reason": "ci"}, {"scheduledFor": ms(-30)}, 19)
        stands = {"scheduledFor": ms(-30), "reason": "ci"}
        carry = lambda at, **more: {"type": "attachment", "timestamp": ago(at), "attachment": {"type": "session_cron_carry", "tasks": [], **more}}
        loops = lambda: {name: (len(item.attributes["loop"]["schedules"]), item.attributes["loop"]["nextWakeupAt"]) for name, item in self.read(ClaudeFilesAdapter(self.root))[1].items()}

        self.transcript("before", 18, *made)
        self.assertEqual(loops(), {"before": (1, ago(-77))}, "never before the time Claude gave")
        # /clear: the same process goes on in a new transcript.
        self.transcript("before", 18, *made, *wake)
        self.transcript("cleared", 3, carry(10, otherArmed=[job], wakeup=stands))
        self.assertEqual(loops(), {"before": (0, None), "cleared": (1, ago(-30))})
        # Taken up by a new process, only `tasks` come back.
        (self.root / "sessions").mkdir()
        stat = Path(f"/proc/{os.getpid()}/stat")
        entry = {"pid": os.getpid(), "sessionId": "cleared", "status": "idle", "startedAt": ms(5)}
        if stat.exists(): entry["procStart"] = stat.read_text().rpartition(")")[2].split()[19]
        (self.root / "sessions/1.json").write_text(json.dumps(entry))
        resumed = self.read(ClaudeFilesAdapter(self.root, runner=lambda argv: CommandResult(0, "claude")))[1]["cleared"].attributes["loop"]
        self.assertEqual((resumed["schedules"], resumed["nextWakeupAt"]), ([], None), "a wakeup dies with the process that set it")
        # /exit stops them all, and says so.
        self.transcript("cleared", 3, carry(10, tasks=[job]), carry(9, tasks=[job], ended=["4d73836c"]))
        self.assertEqual(loops()["cleared"], (0, None))

    def test_a_fork_leaves_the_timers_behind_and_a_branch_takes_them(self):
        made = [*self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "4d73836c"}, 20), *self.timer("ScheduleWakeup", {"reason": "ci"}, {"scheduledFor": ms(-30)}, 19)]
        carried = {"type": "attachment", "timestamp": ago(18), "attachment": {"type": "session_cron_carry", "tasks": [{"id": "4d73836c", "cron": "17 * * * *", "createdAt": ms(20), "recurring": True}], "wakeup": {"scheduledFor": ms(-30), "reason": "ci"}}}
        fired = {"type": "system", "subtype": "scheduled_task_fire", "timestamp": ago(18)}
        copied = [{**row, "requestSessionId": "origin"} if row["type"] == "assistant" else row for row in made]
        held = lambda: {name: item.attributes.get("loop") and (len(item.attributes["loop"]["schedules"]), item.attributes["loop"]["nextWakeupAt"]) for name, item in self.read(ClaudeFilesAdapter(self.root))[1].items()}
        self.transcript("origin", 2, *made, carried, fired)  # still running when it was forked
        self.transcript("forked", 3, *copied, carried, fired)
        self.assertEqual(held(), {"origin": (1, ago(-17)), "forked": None})
        # Cut before it answered, it has none either; one it sets itself is its own.
        lines(self.root / "projects/-w-pier/forked.jsonl", [*copied, carried], 3)
        self.assertEqual(held(), {"origin": (1, ago(-17)), "forked": None})
        self.transcript("forked", 3, *copied, carried, *self.timer("ScheduleWakeup", {"reason": "mine"}, {"scheduledFor": ms(-9)}, 8))
        self.assertEqual(held(), {"origin": (1, ago(-17)), "forked": (0, ago(-9))})
        self.transcript("origin", 15, *made, carried, fired)
        self.transcript("forked", 3, *({**row, "forkedFrom": {"sessionId": "origin"}} for row in [*copied, carried]))
        self.assertEqual(held(), {"origin": (0, None), "forked": (1, ago(-17))})
        # A tie goes to the branch, whatever its name.
        (self.root / "projects/-w-pier/forked.jsonl").unlink()
        self.transcript("a", 15, *({**row, "forkedFrom": {"sessionId": "origin"}} for row in [*made, carried]))
        self.assertEqual((held()["origin"], held()["a"]), ((0, None), (1, ago(-17))))

    def test_a_fork_takes_the_jobs_of_a_session_that_is_over(self):
        by = lambda name, rows: [{**row, "requestSessionId": name} if row["type"] == "assistant" else row for row in rows]
        held = lambda: {name: (len(item.attributes["loop"]["schedules"]), item.attributes["loop"]["nextWakeupAt"]) if "loop" in item.attributes else None for name, item in self.read(ClaudeFilesAdapter(self.root))[1].items()}
        made = [*self.timer("CronCreate", {"cron": "17 * * * *"}, {"id": "4d73836c"}, 50), *self.timer("ScheduleWakeup", {"reason": "ci"}, {"scheduledFor": ms(-30)}, 49)]
        began = {"type": "assistant", "timestamp": ago(12), "message": {"content": []}}
        self.transcript("origin", 40, *made); self.transcript("forked", 3, *by("origin", made), began)
        self.assertEqual(held(), {"origin": (0, ago(-30)), "forked": (1, ago(-17))})
        # Its times are its own, and a fork of it takes no more than it held.
        self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1]["forked"].started_at, NOW - timedelta(minutes=12))
        self.transcript("again", 1, *by("origin", made), *by("forked", [began]), {**began, "timestamp": ago(2)})
        self.assertEqual(held(), {"origin": (0, ago(-30)), "forked": (0, None), "again": (1, ago(-17))})
        self.transcript("origin", 2, *made); self.transcript("forked", 10, *by("origin", made), began)
        self.assertEqual(held(), {"origin": (1, ago(-17)), "forked": None, "again": None})

    def test_a_durable_job_is_as_the_project_lists_it(self):
        jobs = [row for at, key, cron, again in ((50, "once", "20 11 10 1 *", False), (49, "every", "*/5 * * * *", True)) for row in self.timer("CronCreate", {"cron": cron, "recurring": again, "durable": True}, {"id": key}, at)]
        self.transcript("setter", 48, *({**row, "cwd": str(self.root)} for row in jobs))
        path = self.root / "projects/-w-pier/setter.jsonl"; path.write_text(path.read_text().replace('"/w/pier"', json.dumps(str(self.root))))
        os.utime(path, (NOW.timestamp(), NOW.timestamp()))
        loop = lambda: self.read(ClaudeFilesAdapter(self.root))[1]["setter"].attributes["loop"]
        self.assertTrue(loop()["overdue"])  # nobody can say what became of them
        (self.root / ".claude").mkdir(); (self.root / ".claude/scheduled_tasks.json").write_text(json.dumps({"tasks": [{"id": "every", "lastFiredAt": ms(1)}]}))
        self.assertEqual((len(loop()["schedules"]), loop()["overdue"], loop()["nextWakeupAt"]), (1, False, ago(0)))
        (self.root / ".claude/scheduled_tasks.json").write_text('{"tasks": []}')
        self.assertEqual(loop()["schedules"], [])

    def test_what_another_session_did_to_a_timer_counts(self):
        cloud = lambda what, given, result, at: self.timer(f"mcp__remote__{what}_trigger", given, result, at)
        nightly = lambda **more: {"trigger": {"id": "n", "name": "Nightly", **more}}
        made = [*self.timer("CronCreate", {"cron": "0 0 * * *", "durable": True}, {"id": "d1"}, 50), *cloud("create", {"name": "Nightly", "cron_expression": "0 2 * * *"}, nightly(cron_expression="0 2 * * *"), 49)]
        plans = lambda: {name: [(x["cron"], x.get("name")) for x in item.attributes["loop"]["schedules"]] for name, item in self.read(ClaudeFilesAdapter(self.root))[1].items() if "loop" in item.attributes}
        both, night = [("0 0 * * *", None), ("0 2 * * *", "Nightly")], lambda cron: {"first": [("0 0 * * *", None), (cron, "Nightly")]}
        self.transcript("first", 40, *made)
        self.assertEqual(plans(), {"first": both})
        self.transcript("later", 5, *cloud("update", {"trigger_id": "n", "cron_expression": "0 3 * * *"}, nightly(cron_expression="0 3 * * *", enabled=True), 10))
        self.assertEqual(plans(), night("0 3 * * *"))
        # Switched off, a new time does not switch it on again.
        off = cloud("update", {"trigger_id": "n", "enabled": False}, nightly(cron_expression="0 2 * * *", enabled=False), 12)
        self.transcript("later", 5, *off, *cloud("update", {"trigger_id": "n", "cron_expression": "0 4 * * *"}, nightly(cron_expression="0 4 * * *", enabled=False), 10))
        self.assertEqual(plans(), {"first": both[:1]})
        self.transcript("later", 5, *off, *cloud("update", {"trigger_id": "n", "enabled": True}, nightly(cron_expression="0 2 * * *", enabled=True), 10))
        self.assertEqual(plans(), {"first": both})
        self.transcript("later", 5, *cloud("delete", {"trigger_id": "n"}, {}, 10), *self.timer("CronDelete", {"id": "d1"}, {}, 9))
        self.assertEqual(plans(), {"first": [], "later": []})

    def test_a_schedule_keeps_its_hour_when_the_clocks_change(self):
        with mock.patch.dict(os.environ, TZ="America/New_York"):
            time.tzset()
            eve = datetime(2026, 3, 7, 20, 0, tzinfo=timezone.utc)
            self.assertEqual([next_match(cron, eve).astimezone(timezone.utc).hour for cron in ("0 9 * * *", "0 9 9 3 *", "0 17 7 3 *")], [13, 13, 22])
            # The hour that comes twice does not end with its first half.
            self.assertEqual(next_match("17 * * * *", datetime(2026, 11, 1, 6, 10, tzinfo=timezone.utc)).astimezone(timezone.utc), datetime(2026, 11, 1, 6, 17, tzinfo=timezone.utc))
            # And a cloud schedule is in UTC wherever this machine is.
            self.transcript("night", 5, *self.timer("mcp__remote__create_trigger", {"name": "Night", "cron_expression": "0 2 * * *"}, {"trigger": {"id": "n"}}, 9))
            self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1]["night"].attributes["loop"]["nextWakeupAt"], "2026-01-11T02:00:00Z")

    @unittest.skipUnless(Path("/proc/self/stat").exists(), "needs /proc")
    def test_a_process_nobody_has_collected_yet_is_over(self):
        child = subprocess.Popen(["true"]); self.addCleanup(child.wait)
        fields = lambda: Path(f"/proc/{child.pid}/stat").read_text().rpartition(")")[2].split()
        while fields()[0] != "Z": time.sleep(0.01)
        self.transcript("zombie", 1, stop="tool_use")
        entry = {"pid": child.pid, "procStart": fields()[19], "sessionId": "zombie", "status": "busy"}
        (self.root / "sessions").mkdir(); (self.root / "sessions/1.json").write_text(json.dumps(entry))
        self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1]["zombie"].status, "gone")
        # A machine without an id is still this machine.
        exists = Path.exists
        with mock.patch.object(Path, "exists", lambda path, **more: str(path) != "/etc/machine-id" and exists(path, **more)):
            (self.root / "sessions/1.json").write_text(json.dumps({**entry, "pidDomain": f"linux::{os.readlink('/proc/self/ns/pid')}"}))
            self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1]["zombie"].status, "gone")

    def test_the_model_is_the_last_one_that_answered(self):
        self.transcript("a", 5, stop="end_turn")
        with (self.root / "projects/-w-pier/a.jsonl").open("a") as handle:
            for row in ({"type": "assistant", "timestamp": ago(4), "message": {"model": "<synthetic>", "content": []}}, {"type": "user", "timestamp": ago(3), "message": {"content": "secret"}}):
                handle.write(json.dumps(row, separators=(",", ":")) + "\n")
        self.assertEqual(self.read(ClaudeFilesAdapter(self.root))[1]["a"].attributes["model"], "m")

    def test_a_background_session_says_its_state(self):
        rows = json.dumps([{"sessionId": "a", "state": "stopped"}, {"sessionId": "b", "state": "working"}, {"sessionId": "c", "state": "novel"}, {"sessionId": "d", "state": "done"}, {"sessionId": "e", "state": "blocked"}])
        found = ClaudeAdapter(lambda argv: CommandResult(0, rows)).collect(NOW).observations
        self.assertEqual([item.status for item in found], ["gone", "active", "unknown", "complete", "waiting"])

    def test_one_session_two_adapters_know_is_one_record(self):
        self.transcript("a", 3 * 1440)
        rows = json.dumps([{"sessionId": "a", "status": "completed", "name": "Pier"}])
        cli = ClaudeAdapter(lambda argv: CommandResult(0, rows))
        alone, merged = (collect(adapters)["nativeSessions"][0] for adapters in ([cli], [cli, ClaudeFilesAdapter(self.root, days=10**5)]))
        rows = rows.replace("completed", "novel")
        (self.root / "sessions").mkdir(); (self.root / "sessions/1.json").write_text(json.dumps({"pid": 2**22 + 5, "sessionId": "a"}))
        self.assertEqual(collect([cli, ClaudeFilesAdapter(self.root, days=10**5)])["nativeSessions"][0]["status"], "stopped")  # one knows what the other does not
        busy = ClaudeAdapter(lambda argv: CommandResult(0, rows.replace("novel", "working")))
        self.assertEqual(collect([busy, ClaudeFilesAdapter(self.root, days=10**5)])["nativeSessions"][0]["status"], "stopped")  # its process is gone, whatever the listing says
        asks = ClaudeAdapter(lambda argv: CommandResult(0, json.dumps([{"sessionId": "a", "status": "waiting", "pid": 7}])))
        self.assertEqual(collect([asks])["nativeSessions"][0]["status"], "waiting")
        both = collect([asks, ClaudeFilesAdapter(self.root, days=10**5)])["nativeSessions"][0]
        self.assertEqual((both["status"], both["extensions"]["native"]["pid"], both["extensions"]["native"]["livenessReason"]), ("stopped", None, "its process has ended"))
        self.assertIsNone(alone["extensions"]["updatedAt"])  # a listing does not say when a session last did anything
        self.assertEqual((merged["status"], merged["extensions"]["projectPath"], merged["attribution"], merged["extensions"]["title"]), ("complete", "/w/pier", "provider-cli", "Pier"))
        self.assertEqual((merged["extensions"]["updatedAt"], merged["extensions"]["freshness"]["state"]), (ago(3 * 1440), "stale"))


if __name__ == "__main__":
    unittest.main()
