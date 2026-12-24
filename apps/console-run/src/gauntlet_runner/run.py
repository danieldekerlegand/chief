"""The pipeline: map -> synthesize -> plan -> gauntlet <-> revise -> final. Agents return documents; this writes them."""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import CHIEF, Stop, calls, manifest

CREDIT = re.compile(r"credit balance|insufficient credit|out of credits?|credits? (is |are )?(exhausted|depleted)|billing_error", re.I)
SEVERITIES = ("blocker", "major", "minor")
AT_ONCE = 4


def mute() -> None:
    """Nobody reads what is printed any more, and that is no reason to fail."""
    os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


class Run:
    def __init__(self, folder: Path, settings: dict[str, Any], credential: Any):
        self.dir, self.settings, self.credential = folder, settings, credential
        self.repos = [Path(repo) for repo in settings["repos"]]
        self.open: list[float] = []   # the caps of the calls that are out
        self.stage = ""
        self.ended: Stop | None = None   # the first call that stopped the run: no other starts after it
        self.freed = asyncio.Condition()
        self.slots = asyncio.Semaphore(AT_ONCE)

    # ── files ────────────────────────────────────────────────────────────────
    def write(self, name: str, text: str | bytes) -> None:
        path = self.dir / name
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name(path.name + ".part")
        # An agent can answer with half a character, and a patch is whatever bytes the files hold.
        temporary.write_bytes(self.credential.hide(text if isinstance(text, bytes) else text.encode("utf-8", "replace")))
        os.replace(temporary, path)

    def has(self, name: str) -> bool:
        return (self.dir / name).exists()

    def log(self, text: str) -> None:
        line = self.credential.hide(text.encode("utf-8", "replace")).decode()
        try:
            print(line, flush=True)
        except OSError:   # the terminal is gone, or the pipe: the run still has its own log, and a record to write
            mute()
        with (self.dir / "log.txt").open("a") as out:
            out.write(f"{now()} {line}\n")

    def spent(self) -> float:
        # A call that ended without a figure may have cost its whole cap, so that is what it counts for.
        return sum(cost["usd"] if cost["usd"] is not None else cost["cap"] for cost in manifest.costs(self.dir))

    def enter(self, record: dict[str, Any], open_call: str) -> None:
        with (self.dir / "cost.jsonl").open("a") as out:
            out.write(json.dumps(record) + "\n")
        (self.dir / open_call).unlink()

    def recover(self) -> None:
        """A call that was open when the runner was killed goes on the ledger, for as much as it may have cost."""
        ledger = self.dir / "cost.jsonl"
        if ledger.is_file():   # and a line it was killed in the middle of is not a line
            ledger.write_bytes(b"".join(line for line in ledger.read_bytes().splitlines(True) if line.endswith(b"\n")))
        entered = {(cost["label"], cost["started"]) for cost in manifest.costs(self.dir)}
        for path in sorted((self.dir / "open").glob("*.json")):
            record = json.loads(path.read_text())
            if (record["label"], record["started"]) in entered:
                path.unlink()
                continue
            self.enter({**record, "ended": manifest.stamp(self.dir / "log.txt"), "error": "The runner was killed during this call"}, f"open/{path.name}")

    # ── one call ─────────────────────────────────────────────────────────────
    async def ask(self, call: calls.Call) -> str:
        async with self.slots:
            async with self.freed:
                while True:
                    if self.ended:
                        raise self.ended
                    if self.spent() + sum(self.open) + call.usd <= self.settings["budget"] + 1e-9:
                        break
                    if not self.open:
                        raise Stop(f"{call.label} may cost ${call.usd:g}, and ${self.spent():.2f} of the ${self.settings['budget']:g} budget is spent, so it was not called", "paused", call.stage)
                    await self.freed.wait()   # one that is running may cost less than its cap
                self.open.append(call.usd)
            try:
                return await self.send(call)
            except Stop as stop:
                self.ended = self.ended or stop
                raise
            finally:
                async with self.freed:
                    self.open.remove(call.usd)
                    self.freed.notify_all()

    async def send(self, call: calls.Call) -> str:
        from claude_agent_sdk import ClaudeAgentOptions, query

        self.stage = call.stage
        self.log(f"{call.label}: started")
        clock, result, problem, cut = time.monotonic(), None, "", None
        record = {
            "label": call.label, "stage": call.stage, "phase": call.phase, "round": call.round, "lens": call.lens, "branch": call.branch,
            "model": call.options["model"], "session_id": None, "usd": None, "cap": call.usd, "tokens": {}, "turns": None, "seconds": None, "started": now(), "ended": None, "error": "",
        }
        open_call = f"open/{call.label.replace('/', '-')}.json"   # still there if the runner is killed: see recover
        self.write(open_call, json.dumps(record))
        try:
            async for message in query(prompt=call.prompt, options=ClaudeAgentOptions(**call.options, env=self.credential.env)):
                if type(message).__name__ == "ResultMessage":
                    result = message
        except asyncio.CancelledError as exc:
            cut, problem = exc, "Interrupted"
        except Exception as exc:  # noqa: BLE001 - whatever the SDK raises ends this call, and is written down
            problem = f"{type(exc).__name__}: {exc}"
        if result is not None:   # an answer that came whole is good, whatever the process did on its way out
            problem = (" ".join(filter(None, [result.subtype, *(result.errors or []), result.result])) or "failed") if result.is_error else ""
            record.update({"session_id": result.session_id, "usd": result.total_cost_usd, "turns": result.num_turns, "tokens": {key: value for key, value in (result.usage or {}).items() if key.endswith("_tokens") and isinstance(value, int)}})
        elif not problem:
            problem = "the SDK gave no result"
        problem = self.credential.hide(problem.encode("utf-8", "replace")).decode()   # before it is cut short: half a key is no longer found
        self.enter({**record, "seconds": round(time.monotonic() - clock, 1), "ended": now(), "error": problem[:600]}, open_call)
        if cut and problem:
            raise cut
        if cut:   # the answer was whole and is paid for: it is kept, and nothing starts after it
            self.ended = Stop("Interrupted", "paused", call.stage)
        if problem:
            if CREDIT.search(problem):
                raise Stop(f"API credit exhausted {now()[:16].replace('T', ' ')} UTC", "paused", call.stage)
            raise Stop(f"{call.label} failed: {problem[:300]}", stage=call.stage)
        self.log(f"{call.label}: {'no cost given' if result.total_cost_usd is None else '$%.2f' % result.total_cost_usd}")
        return self.credential.hide((result.result or "").encode("utf-8", "replace")).decode()

    async def document(self, call: calls.Call, names: dict[str, str]) -> None:
        """Ask for documents and write each under its name. An answer that cannot be used is kept beside them."""
        answer = await self.ask(call)
        try:
            found = calls.split(answer, tuple(names)) if len(names) > 1 else {name: answer.strip() + "\n" for name in names}
            if not all(text.strip() for text in found.values()):
                raise Stop("the answer is empty")
            if "ROADMAP" in names:
                found["ROADMAP"] = json.dumps(json.JSONDecoder().raw_decode(found["ROADMAP"], found["ROADMAP"].find("{") if "{" in found["ROADMAP"] else 0)[0], indent=2) + "\n"
        except (Stop, ValueError, RecursionError) as exc:
            self.write(f"unusable/{call.label.replace('/', '-')}.txt", answer)
            raise Stop(f"{call.label}: {exc}. The answer is in unusable/", stage=call.stage) from None
        self.away([target for target in names.values() if target != "decisions.md"])   # one of them may be a person's correction
        for name, target in names.items():
            before = (self.dir / target).read_text() if target == "decisions.md" and self.has(target) else ""
            self.write(target, before + found[name])

    async def together(self, jobs: list[Any]) -> None:
        """All of them, to the end: what a neighbour finished is kept when one of them stops the run."""
        ends = [end for end in await asyncio.gather(*jobs, return_exceptions=True) if end is not None]
        for end in sorted(ends, key=lambda end: not isinstance(end, Stop) or end.kind == "paused"):
            raise end

    # ── the prompts, also printed by --dry-run ───────────────────────────────
    def values(self, **more: Any) -> dict[str, Any]:
        base = {"REPOS": ", ".join(map(str, self.repos)), "RUN_DIR": self.dir, "BRIEF": self.dir / "brief.md", "RULES": ", ".join(self.settings["rules"]) or "none", "LOCK": self.settings["lock"] or ""}
        return {**base, **more}

    def call(self, phase: str, stage: str, label: str, more: dict[str, Any] | None = None, **rest: Any) -> calls.Call:
        rest.setdefault("cwd", self.dir)
        rest.setdefault("dirs", [self.dir, *self.repos])
        return calls.make(phase, stage, label, self.values(**(more or {})), self.settings, **rest)

    def map_call(self, name: str, paths: list[str]) -> calls.Call:
        folders = [Path(path) for path in paths if Path(path).is_dir()]
        return self.call("map", "map", f"map/{name}", {"SUBSYSTEM": name, "PATHS": ", ".join(paths)}, cwd=folders[0] if folders else self.repos[0])

    def files(self, *names: str) -> str:
        """A phase that can only read has to be told the names: Read does not list a folder."""
        return "The files to read:\n" + "\n".join(f"- `{self.dir / name}`" for name in names)

    def synthesize_call(self) -> calls.Call:
        return self.call("synthesize", "synthesize", "synthesize", extra=self.files("brief.md", *(f"map/{name}.md" for name in self.settings["subsystems"])))

    def plan_call(self) -> calls.Call:
        return self.call("plan", "plan", "plan", extra=calls.contract())

    def revise_call(self, number: int) -> calls.Call:
        return self.call("revise", "revise", f"revise-r{number}", {"ROUND": number}, round=number, extra=self.files("plan.md", "roadmap.json", *(f"critic/{lens}-r{number}.json" for lens in self.settings["lenses"])) + "\n\n" + calls.contract() + self.refused())

    def final_call(self) -> calls.Call:
        number = manifest.last_round(self.dir) or 1
        return self.call("final", "final", "final", extra=self.files("plan.md", "roadmap.json", "decisions.md", *(f"critic/{lens}-r{number}.json" for lens in self.settings["lenses"])) + "\n\n" + calls.contract() + self.refused())

    def refused(self) -> str:
        """What `chief gen` says against the roadmap as it stands, for the call that can still correct it."""
        if not self.has("roadmap.json"):
            return ""
        done, _ = self.gen("roadmap.json")
        return f"\n\n`chief gen` refuses the present roadmap.json:\n{done.stderr.strip()[:3000]}" if done.returncode else ""

    def critic_call(self, lens: str, number: int) -> calls.Call:
        return self.call("critic", "gauntlet", f"critic/{lens}-r{number}", {"LENS": lens, "ROUND": number, "LENS_FILE": self.settings["lenses"][lens]}, dirs=[self.dir, *self.repos, Path(self.settings["lenses"][lens]).parent], round=number, lens=lens)

    # ── the phases ───────────────────────────────────────────────────────────
    async def plan(self) -> None:
        last = calls.STAGES.index(self.settings["to"] or "final")
        missing = {name: paths for name, paths in self.settings["subsystems"].items() if not self.has(f"map/{name}.md")}
        await self.together([self.document(self.map_call(name, paths), {"MAP": f"map/{name}.md"}) for name, paths in missing.items()])
        if last >= 1 and not self.has("architecture.md"):
            await self.document(self.synthesize_call(), {"ARCHITECTURE": "architecture.md"})
        if last >= 2 and not (self.has("plan.md") and self.has("roadmap.json")):
            if (self.dir / "critic").exists():   # the plan was taken away: what judged it, and what came of it, was about that one
                self.aside("gauntlet")
            await self.document(self.plan_call(), {"PLAN": "plan.md", "ROADMAP": "roadmap.json"})
        if last >= 3:
            await self.gauntlet()
        if last >= 5:
            await self.final()

    async def gauntlet(self) -> None:
        for number in range(1, self.settings["rounds"] + 1):
            if not self.has(f"judged/plan-r{number}.md"):   # the plan this round judges, whatever becomes of plan.md
                self.write(f"judged/roadmap-r{number}.json", (self.dir / "roadmap.json").read_bytes())
                self.write(f"judged/plan-r{number}.md", (self.dir / "plan.md").read_bytes())
            await self.together([self.judge(lens, number) for lens in self.settings["lenses"] if not self.has(f"critic/{lens}-r{number}.json")])
            verdicts = [manifest.read(self.dir / f"critic/{lens}-r{number}.json") for lens in self.settings["lenses"]]
            counts = [sum(finding["severity"] == severity for verdict in verdicts for finding in verdict["findings"]) for severity in SEVERITIES]
            passed = all(manifest.passes(verdict) for verdict in verdicts)
            self.log(f"round {number}: {sum(map(manifest.passes, verdicts))} of {len(verdicts)} lenses pass, {counts[0]} blockers, {counts[1]} majors, {counts[2]} minors")
            if passed or number == self.settings["rounds"]:
                if not passed:
                    self.log(f"NOT PASSED: judging stopped at {number} rounds, with {counts[0]} blockers and {counts[1]} majors open")
                return
            if self.settings["to"] == "gauntlet" and not self.has(f"revised/plan-r{number}.md"):
                self.log("the next step is a revision, which --to gauntlet leaves out")
                return
            if not self.has(f"revised/plan-r{number}.md"):
                if self.has("final") or self.has("build"):
                    self.aside("final")   # they were made from the plan this replaces
                await self.document(self.revise_call(number), {"PLAN": "plan.md", "ROADMAP": "roadmap.json", "DECISIONS": "decisions.md"})
                self.write(f"revised/plan-r{number}.md", (self.dir / "plan.md").read_bytes())   # written last: it says the revision is whole

    async def judge(self, lens: str, number: int) -> None:
        answer = await self.ask(self.critic_call(lens, number))
        found = verdict(answer, lens, number)
        if found["findings"][:1] and found["findings"][0]["id"] == "unreadable":
            self.write(f"unusable/critic-{lens}-r{number}.txt", answer)
        self.write(f"critic/{lens}-r{number}.json", json.dumps(found, indent=2) + "\n")

    async def final(self) -> None:
        if not all(self.has(f"final/{name}") for name in ("plan.md", "decisions.md", "roadmap.json")):
            number = manifest.last_round(self.dir)
            left = [f"- {verdict['lens']} · {finding['id']}: {finding['claim']}" for verdict in manifest.verdicts(self.dir, number) for finding in verdict["findings"] if finding["severity"] == "minor"]
            heading = f"## Left as they are after round {number}\n\n"
            written = (self.dir / "decisions.md").read_text() if self.has("decisions.md") else "# Decisions\n"
            if heading not in written:
                self.write("decisions.md", f"{written}\n{heading}" + ("\n".join(left) or "Nothing.") + "\n")
            await self.document(self.final_call(), {"PLAN": "final/plan.md", "DECISIONS": "final/decisions.md", "ROADMAP": "final/roadmap.json"})
        self.generate()

    def gen(self, name: str) -> tuple[subprocess.CompletedProcess[str], str]:
        """`chief gen -n` on a roadmap: it writes no tasklist, and is kept from noting the project in the host's own registry."""
        project, note = self.repos[0], ""
        with tempfile.TemporaryDirectory() as spare:
            if not (project / ".chief" / "config").is_file():   # `chief gen` wants a project: an empty one of the same name stands in
                project, note = Path(spare) / project.name, "This repository has no .chief/config, so the numbers start at 01. Run `chief init` in it before you generate the tasklists.\n"
                (project / ".chief").mkdir(parents=True)
                (project / "tasks" / "chief").mkdir(parents=True)
                (project / ".chief" / "config").write_text("")
            return subprocess.run(["bash", str(CHIEF / "bin" / "chief"), "gen", "-n", str(self.dir / name)], cwd=project, capture_output=True, text=True, env={**os.environ, "CHIEF_PROJECT": str(project), "CHIEF_REPOS": f"{spare}/repos"}), note

    def generate(self) -> list[dict[str, Any]]:
        """The tasklists the final roadmap makes. Asked again every time: the file may have been corrected."""
        roadmap = self.dir / "final" / "roadmap.json"
        done, note = self.gen("final/roadmap.json")
        report = f"chief gen -n final/roadmap.json: exit {done.returncode}\n{note}\n{done.stdout}{done.stderr}"
        if done.returncode:
            named = []
            for phase, item in dict.fromkeys(re.findall(r"phases\[(\d+)\]\.items\[(\d+)\]", done.stderr)):
                try:
                    named.append(str(json.loads(roadmap.read_text())["phases"][int(phase)]["items"][int(item)].get("title") or f"phases[{phase}].items[{item}]"))
                except (LookupError, TypeError, AttributeError):
                    named.append(f"phases[{phase}].items[{item}]")
            self.write("final/chief-gen-check.txt", report + "\nItems that fail: " + (", ".join(named) or "none named; the document itself is refused") + "\n")
            raise Stop(f"chief gen refuses final/roadmap.json: {', '.join(named) or done.stderr.strip()[:200]}. Correct the file and run again", stage="final")
        self.write("final/chief-gen-check.txt", report)
        return [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]

    def away(self, names: list[str]) -> None:
        """Move what is there to earlier/. Nothing is deleted."""
        there = [name for name in names if (self.dir / name).exists()]
        if there:
            number = 1 + max((int(path.name) for path in (self.dir / "earlier").glob("*") if path.name.isdigit()), default=0)
            for name in there:
                to = self.dir / "earlier" / str(number) / name
                to.parent.mkdir(parents=True, exist_ok=True)
                shutil.move(self.dir / name, to)

    def aside(self, stage: str) -> None:
        """--from: this phase and the later ones run again. Judging again judges the plan as it stands now."""
        made = {"map": ["map"], "synthesize": ["architecture.md"], "plan": ["plan.md", "roadmap.json"], "gauntlet": ["critic", "judged", "revised", "decisions.md"], "revise": [], "final": ["final"], "execute": ["build"]}
        again = calls.STAGES[calls.STAGES.index("gauntlet" if stage == "revise" else stage):]
        if stage == "execute":   # of the tasklists it has built, the one that is asked for
            wanted = self.settings["tasklist"]
            again = [f"build/{path.name}" for path in (self.dir / "build").glob("*") if path.name == wanted or path.name.startswith(f"{wanted}-")]
            self.away(again)
        else:
            self.away([name for later in again for name in made[later]])
        # The calls made for them so far belong to rounds that are gone.
        self.settings["again"].update({later: len(manifest.costs(self.dir)) for later in again})
        self.save()

    def save(self) -> None:
        self.write("run.json", json.dumps(self.settings, indent=2) + "\n")


def verdict(answer: str, lens: str, number: int) -> dict[str, Any]:
    """The critic's answer as a verdict. One that cannot be read is a major finding, never a pass."""
    try:
        data = None
        for start in list(re.finditer(r"\{", answer))[:200]:   # there may be braces in the words before it
            try:
                data = json.JSONDecoder().raw_decode(answer, start.start())[0]
            except ValueError:
                continue
            if "findings" in data:
                break
        findings, seen = [], set()
        for index, finding in enumerate(data["findings"], 1):
            name = str(finding.get("id") or f"f{index}")
            while name in seen:
                name += f"-{index}"
            seen.add(name)
            if finding["severity"] not in SEVERITIES or not str(finding["claim"]).strip():
                raise ValueError("severity")
            findings.append({"id": name, "severity": finding["severity"], **{key: str(finding.get(key) or "") for key in ("claim", "evidence", "suggested_change")}})
        if data["verdict"] not in ("pass", "revise"):
            raise ValueError("verdict")
        return {"lens": lens, "round": number, "verdict": data["verdict"], "findings": findings, "checked": [str(item) for item in data.get("checked") or []]}
    except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return {"lens": lens, "round": number, "verdict": "revise", "checked": [], "findings": [{"id": "unreadable", "severity": "major", "claim": "The critic's answer could not be read as a verdict", "evidence": answer.strip()[:600] or "The answer was empty", "suggested_change": "Judge this lens again"}]}
