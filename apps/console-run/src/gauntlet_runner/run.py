"""The pipeline: map -> synthesize -> plan -> gauntlet <-> revise -> final. Agents return documents; this writes them."""
from __future__ import annotations

import asyncio
import json
import os
import re
import shutil
import subprocess
import tempfile
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import CHIEF, Stop, calls, manifest

CREDIT = re.compile(r"credit balance|insufficient credit|out of credits?|credits? (is |are )?(exhausted|depleted)|billing_error", re.I)
SEVERITIES = ("blocker", "major", "minor")
AT_ONCE = 4


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


class Run:
    def __init__(self, folder: Path, settings: dict[str, Any], credential: Any):
        self.dir, self.settings, self.credential = folder, settings, credential
        self.repos = [Path(repo) for repo in settings["repos"]]
        self.reserved = 0.0
        self.ended: Stop | None = None   # the first call that stopped the run: no other starts after it
        self.freed = asyncio.Condition()
        self.slots = asyncio.Semaphore(AT_ONCE)

    # ── files ────────────────────────────────────────────────────────────────
    def write(self, name: str, text: str) -> None:
        path = self.dir / name
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = path.with_name(path.name + ".part")
        temporary.write_text(self.credential.hide(text) if self.credential else text)
        os.replace(temporary, path)

    def has(self, name: str) -> bool:
        return (self.dir / name).is_file()

    def log(self, text: str) -> None:
        line = self.credential.hide(text) if self.credential else text
        print(line, flush=True)
        with (self.dir / "log.txt").open("a") as out:
            out.write(f"{now()} {line}\n")

    def spent(self) -> float:
        # A call that ended without a figure may have cost its whole cap, so that is what it counts for.
        return sum(cost["usd"] if cost["usd"] is not None else cost["cap"] for cost in manifest.costs(self.dir))

    def enter(self, record: dict[str, Any], open_call: str) -> None:
        with (self.dir / "cost.jsonl").open("a") as out:
            out.write(self.credential.hide(json.dumps(record)) + "\n")
        (self.dir / open_call).unlink()

    def recover(self) -> None:
        """A call that was open when the runner was killed goes on the ledger, for as much as it may have cost."""
        for path in sorted((self.dir / "open").glob("*.json")):
            self.enter({**json.loads(path.read_text()), "ended": manifest.stamp(self.dir / "log.txt"), "error": "The runner was killed during this call"}, f"open/{path.name}")

    # ── one call ─────────────────────────────────────────────────────────────
    async def ask(self, call: calls.Call) -> str:
        async with self.slots:
            if self.ended:
                raise self.ended
            async with self.freed:
                while self.spent() + self.reserved + call.usd > self.settings["budget"] + 1e-9:
                    if not self.reserved:
                        raise Stop(f"{call.label} may cost ${call.usd:g}, and ${self.spent():.2f} of the ${self.settings['budget']:g} budget is spent, so it was not called", "paused", call.stage)
                    await self.freed.wait()   # one that is running may cost less than its cap
                self.reserved += call.usd
            try:
                return await self.send(call)
            except Stop as stop:
                self.ended = self.ended or stop
                raise
            finally:
                async with self.freed:
                    self.reserved -= call.usd
                    self.freed.notify_all()

    async def send(self, call: calls.Call) -> str:
        from claude_agent_sdk import ClaudeAgentOptions, query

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
        self.enter({**record, "seconds": round(time.monotonic() - clock, 1), "ended": now(), "error": problem[:600]}, open_call)
        if cut:
            raise cut
        if problem:
            if CREDIT.search(problem):
                raise Stop(f"API credit exhausted {now()[:16].replace('T', ' ')} UTC", "paused", call.stage)
            raise Stop(f"{call.label} failed: {problem[:300]}", stage=call.stage)
        self.log(f"{call.label}: {'no cost given' if result.total_cost_usd is None else '$%.2f' % result.total_cost_usd}")
        return result.result or ""

    async def document(self, call: calls.Call, names: dict[str, str]) -> None:
        """Ask for documents and write each under its name. An answer that cannot be used is kept beside them."""
        answer = await self.ask(call)
        try:
            found = calls.split(answer, tuple(names)) if len(names) > 1 else {name: answer.strip() + "\n" for name in names}
            if not all(text.strip() for text in found.values()):
                raise Stop("the answer is empty")
            if "ROADMAP" in names:
                found["ROADMAP"] = json.dumps(json.loads(re.sub(r"^```\w*\n|\n```\s*$", "", found["ROADMAP"].strip())), indent=2) + "\n"
        except (Stop, ValueError) as exc:
            self.write(f"unusable/{call.label.replace('/', '-')}.txt", answer)
            raise Stop(f"{call.label}: {exc}. The answer is in unusable/", stage=call.stage) from None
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
        base = {"REPOS": ", ".join(map(str, self.repos)), "RUN_DIR": self.dir, "BRIEF": self.dir / "brief.md", "RULES": self.settings["rules"] or "none", "LOCK": self.settings["lock"] or ""}
        return {**base, **more}

    def call(self, phase: str, stage: str, label: str, more: dict[str, Any] | None = None, **rest: Any) -> calls.Call:
        rest.setdefault("cwd", self.dir)
        rest.setdefault("dirs", [self.dir, *self.repos])
        return calls.make(phase, stage, label, self.values(**(more or {})), self.settings, **rest)

    def map_call(self, name: str, paths: list[str]) -> calls.Call:
        folders = [Path(path) for path in paths if Path(path).is_dir()]
        return self.call("map", "map", f"map/{name}", {"SUBSYSTEM": name, "PATHS": ", ".join(paths)}, cwd=folders[0] if folders else self.repos[0])

    def critic_call(self, lens: str, number: int) -> calls.Call:
        return self.call("critic", "gauntlet", f"critic/{lens}-r{number}", {"LENS": lens, "ROUND": number, "LENS_FILE": self.settings["lenses"][lens]}, dirs=[self.dir, *self.repos, Path(self.settings["lenses"][lens]).parent], round=number, lens=lens)

    # ── the phases ───────────────────────────────────────────────────────────
    async def plan(self) -> None:
        last = calls.STAGES.index(self.settings["to"] or "final")
        missing = {name: paths for name, paths in self.settings["subsystems"].items() if not self.has(f"map/{name}.md")}
        await self.together([self.document(self.map_call(name, paths), {"MAP": f"map/{name}.md"}) for name, paths in missing.items()])
        if last >= 1 and not self.has("architecture.md"):
            await self.document(self.call("synthesize", "synthesize", "synthesize"), {"ARCHITECTURE": "architecture.md"})
        if last >= 2 and not (self.has("plan.md") and self.has("roadmap.json")):
            await self.document(self.call("plan", "plan", "plan"), {"PLAN": "plan.md", "ROADMAP": "roadmap.json"})
        if last >= 3:
            await self.gauntlet()
        if last >= 5:
            await self.final()

    async def gauntlet(self) -> None:
        for number in range(1, self.settings["rounds"] + 1):
            await self.together([self.judge(lens, number) for lens in self.settings["lenses"] if not self.has(f"critic/{lens}-r{number}.json")])
            verdicts = [json.loads((self.dir / f"critic/{lens}-r{number}.json").read_text()) for lens in self.settings["lenses"]]
            counts = [sum(finding["severity"] == severity for verdict in verdicts for finding in verdict["findings"]) for severity in SEVERITIES]
            passed = all(manifest.passes(verdict) for verdict in verdicts)
            self.log(f"round {number}: {sum(map(manifest.passes, verdicts))} of {len(verdicts)} lenses pass, {counts[0]} blockers, {counts[1]} majors, {counts[2]} minors")
            if passed or number == self.settings["rounds"]:
                return
            if self.settings["to"] == "gauntlet":
                return
            # The plan this round judged is kept, and its copy is written last: it says the revision is whole.
            if not self.has(f"judged/plan-r{number}.md"):
                judged, items = (self.dir / "plan.md").read_text(), (self.dir / "roadmap.json").read_text()
                await self.document(self.call("revise", "revise", f"revise-r{number}", {"ROUND": number}, round=number), {"PLAN": "plan.md", "ROADMAP": "roadmap.json", "DECISIONS": "decisions.md"})
                self.write(f"judged/roadmap-r{number}.json", items)
                self.write(f"judged/plan-r{number}.md", judged)

    async def judge(self, lens: str, number: int) -> None:
        answer = await self.ask(self.critic_call(lens, number))
        self.write(f"critic/{lens}-r{number}.json", json.dumps(verdict(answer, lens, number), indent=2) + "\n")

    async def final(self) -> None:
        if not all(self.has(f"final/{name}") for name in ("plan.md", "decisions.md", "roadmap.json")):
            number = manifest.last_round(self.dir)
            left = [f"- {verdict['lens']} · {finding['id']}: {finding['claim']}" for verdict in manifest.verdicts(self.dir, number) for finding in verdict["findings"] if finding["severity"] == "minor"]
            heading = f"## Left as they are after round {number}\n\n"
            written = (self.dir / "decisions.md").read_text() if self.has("decisions.md") else "# Decisions\n"
            if heading not in written:
                self.write("decisions.md", f"{written}\n{heading}" + ("\n".join(left) or "Nothing.") + "\n")
            await self.document(self.call("final", "final", "final"), {"PLAN": "final/plan.md", "DECISIONS": "final/decisions.md", "ROADMAP": "final/roadmap.json"})
        self.generate()

    def generate(self) -> list[dict[str, Any]]:
        """What `chief gen` makes of the final roadmap, without writing a tasklist. Run again every time: the file may have been corrected."""
        roadmap = self.dir / "final" / "roadmap.json"
        project, note = self.repos[0], ""
        with tempfile.TemporaryDirectory() as spare:
            if not (project / ".chief" / "config").is_file():   # `chief gen` wants a project: an empty one of the same name stands in
                project, note = Path(spare) / project.name, "This repository has no .chief/config, so the numbers start at 01. Run `chief init` in it before you generate the tasklists.\n"
                (project / ".chief").mkdir(parents=True)
                (project / "tasks" / "chief").mkdir(parents=True)
                (project / ".chief" / "config").write_text("")
            done = subprocess.run(["bash", str(CHIEF / "bin" / "chief"), "gen", "-n", str(roadmap)], cwd=project, capture_output=True, text=True, env={**os.environ, "CHIEF_PROJECT": str(project)})
        report = f"chief gen -n final/roadmap.json: exit {done.returncode}\n{note}\n{done.stdout}{done.stderr}"
        if done.returncode:
            document = json.loads(roadmap.read_text())
            named = []
            for phase, item in dict.fromkeys(re.findall(r"phases\[(\d+)\]\.items\[(\d+)\]", done.stderr)):
                try:
                    named.append(str(document["phases"][int(phase)]["items"][int(item)].get("title") or f"phases[{phase}].items[{item}]"))
                except (LookupError, TypeError, AttributeError):
                    named.append(f"phases[{phase}].items[{item}]")
            self.write("final/chief-gen-check.txt", report + "\nItems that fail: " + (", ".join(named) or "none named; the document itself is refused") + "\n")
            raise Stop(f"chief gen refuses final/roadmap.json: {', '.join(named) or done.stderr.strip()[:200]}. Correct the file and run again", stage="final")
        self.write("final/chief-gen-check.txt", report)
        return [json.loads(line) for line in done.stdout.splitlines() if line.startswith("{")]

    def aside(self, stage: str) -> None:
        """--from: what this phase and the later ones wrote is moved away, so they run again. Nothing is deleted."""
        made = {"map": ["map"], "synthesize": ["architecture.md"], "plan": ["plan.md", "roadmap.json"], "gauntlet": ["critic", "judged", "decisions.md"], "revise": [], "final": ["final"], "execute": ["build"]}
        first = calls.STAGES.index("gauntlet" if stage == "revise" else stage)
        if first == 3 and self.has("judged/plan-r1.md"):   # the judges start again from the plan the first round read
            shutil.copy(self.dir / "judged/plan-r1.md", self.dir / "plan.md")
            shutil.copy(self.dir / "judged/roadmap-r1.json", self.dir / "roadmap.json")
        away = self.dir / "earlier" / now().replace(":", "")
        for name in [name for later in calls.STAGES[first:] for name in made[later]]:
            if (self.dir / name).exists():
                away.mkdir(parents=True, exist_ok=True)
                shutil.move(self.dir / name, away / name)


def verdict(answer: str, lens: str, number: int) -> dict[str, Any]:
    """The critic's answer as a verdict. One that cannot be read is a major finding, never a pass."""
    try:
        data = json.loads(answer[answer.index("{"):answer.rindex("}") + 1])
        findings, seen = [], set()
        for index, finding in enumerate(data["findings"], 1):
            name = str(finding.get("id") or f"f{index}")
            name = name if name not in seen else f"{name}-{index}"
            seen.add(name)
            if finding["severity"] not in SEVERITIES or not str(finding["claim"]).strip():
                raise ValueError("severity")
            findings.append({"id": name, "severity": finding["severity"], **{key: str(finding.get(key) or "") for key in ("claim", "evidence", "suggested_change")}})
        if data["verdict"] not in ("pass", "revise"):
            raise ValueError("verdict")
        return {"lens": lens, "round": number, "verdict": data["verdict"], "findings": findings, "checked": [str(item) for item in data.get("checked") or []]}
    except (ValueError, KeyError, TypeError, AttributeError):
        return {"lens": lens, "round": number, "verdict": "revise", "checked": [], "findings": [{"id": "unreadable", "severity": "major", "claim": "The critic's answer could not be read as a verdict", "evidence": answer.strip()[:600] or "The answer was empty", "suggested_change": "Judge this lens again"}]}
