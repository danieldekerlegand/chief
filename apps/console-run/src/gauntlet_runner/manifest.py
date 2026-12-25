"""The chief.loop-run/v1 observation of a run, made from what is in its directory and from nothing else."""
from __future__ import annotations

import hashlib
import importlib.util
import json
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from . import CHIEF, Stop, calls

TITLES = {"map": "Map", "synthesize": "Synthesize", "plan": "Plan", "gauntlet": "Gauntlet", "revise": "Revise", "final": "Final", "execute": "Execute"}
LANE = "run"


def costs(folder: Path) -> list[dict[str, Any]]:
    path = folder / "cost.jsonl"
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()] if path.is_file() else []


def read(path: Path) -> dict[str, Any]:
    """A verdict, which a person may have corrected."""
    try:
        data = json.loads(path.read_text())
        findings = [{"evidence": "", "suggested_change": "", **finding, "severity": finding["severity"], "claim": finding["claim"], "id": finding["id"]} for finding in data["findings"]]
        return {**data, "lens": data.get("lens") or path.stem.rsplit("-r", 1)[0], "verdict": data["verdict"], "round": data["round"], "findings": findings}
    except (ValueError, KeyError, TypeError) as exc:
        raise Stop(f"{path} is not a verdict: {type(exc).__name__}: {exc}") from None


def passes(verdict: dict[str, Any]) -> bool:
    return verdict["verdict"] == "pass" and not any(finding["severity"] in ("blocker", "major") for finding in verdict["findings"])


def last_round(folder: Path) -> int:
    return max([int(match[1]) for path in (folder / "critic").glob("*.json") if (match := re.search(r"-r(\d+)$", path.stem))], default=0)


def verdicts(folder: Path, number: int) -> list[dict[str, Any]]:
    return [read(path) for path in sorted((folder / "critic").glob(f"*-r{number}.json"))]


def moment(text: str) -> datetime:
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


def stamp(path: Path) -> str:
    return datetime.fromtimestamp(path.stat().st_mtime, timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def build(folder: Path, observed: str) -> dict[str, Any]:
    settings = json.loads((folder / "run.json").read_text())
    stop = settings["invocations"][-1].get("stopped") or {}
    ledger = costs(folder)
    asked = [name for name in calls.STAGES if name != "execute" or settings["mode"] != "plan" or any(cost["stage"] == "execute" for cost in ledger)]
    evidence, held = [], {}
    kept = [path for path in folder.rglob("*") if path.is_file() and path.relative_to(folder).parts[0] not in ("earlier", "open", "loop-run.json", "log.txt", "cost.jsonl", "run.json") and path.suffix != ".part"]
    for path in sorted(kept):
        name = str(path.relative_to(folder))
        held[name] = name
        evidence.append({"schemaVersion": "chief.evidence/v1", "id": name, "kind": "report" if path.name.startswith(("verdict", "report")) or name.startswith("critic/") else "document", "uri": str(path), "title": name, "capturedAt": stamp(path), "source": "gauntlet-runner", "sha256": hashlib.sha256(path.read_bytes()).hexdigest()})

    rounds: dict[str, list[dict[str, Any]]] = {"gauntlet": [], "revise": [], "execute": []}
    findings: list[dict[str, Any]] = []

    def judged(stage: str, key: str, verdict: dict[str, Any], phase: str, path: str, answered: bool) -> dict[str, Any]:
        ids = []
        for finding in verdict["findings"]:
            ids.append(f"{key}/{finding['id']}")
            severity = {"blocker": "critical"}.get(finding["severity"], finding["severity"])
            findings.append({"schemaVersion": "chief.finding/v1", "id": ids[-1], "kind": "blocker" if severity == "critical" else "defect", "severity": severity, "status": "superseded" if answered else "open", "title": finding["claim"][:120], "summary": " ".join(filter(None, [finding["claim"], finding["evidence"], finding["suggested_change"]])), "observedAt": stamp(folder / path), "source": f"gauntlet-runner critic: {phase}", "links": {"laneId": LANE, "stageId": stage, "roundId": key}, "evidenceIds": [path]})
        counts = {f"{name}s": sum(finding["severity"] == name for finding in verdict["findings"]) for name in ("blocker", "major", "minor")}
        return {"schemaVersion": "chief.round/v1", "id": key, "number": verdict["round"], "status": "passed" if passes(verdict) else "failed", "phase": phase, "completedAt": stamp(folder / path), "builderSessionIds": [], "criticSessionIds": [], "findingIds": ids, "evidenceIds": [path], "measurements": counts}

    latest = last_round(folder)
    for number in range(1, latest + 1):
        answered = f"revised/plan-r{number}.md" in held
        rounds["gauntlet"] += [judged("gauntlet", f"gauntlet/{verdict['lens']}-r{number}", verdict, verdict["lens"], f"critic/{verdict['lens']}-r{number}.json", answered) for verdict in verdicts(folder, number)]
        if answered:
            rounds["revise"].append({"schemaVersion": "chief.round/v1", "id": f"revise/r{number}", "number": number, "status": "passed", "phase": "revise", "completedAt": stamp(folder / f"revised/plan-r{number}.md"), "builderSessionIds": [], "criticSessionIds": [], "findingIds": [], "evidenceIds": [f"revised/plan-r{number}.md"]})
    built = sorted(folder.glob("build/*/round-*/verdict.json"), key=lambda path: (path.parts[-3], int(path.parts[-2][6:])))
    for index, path in enumerate(built):
        verdict, stem = read(path), path.parts[-3]
        later = index + 1 < len(built) and built[index + 1].parts[-3] == stem
        rounds["execute"].append(judged("execute", f"execute/{stem}-r{verdict['round']}", verdict, stem, str(path.relative_to(folder)), later))
        if f"build/{stem}/round-{verdict['round']}/report.md" in held:
            rounds["execute"][-1]["evidenceIds"].append(f"build/{stem}/round-{verdict['round']}/report.md")

    # Every call is a session. One that failed is a void round of the stage it was for.
    sessions = []
    for index, cost in enumerate(ledger, 1):
        name, stage = f"call-{index}", cost["stage"]
        key = {"critic": f"gauntlet/{cost['lens']}-r{cost['round']}", "revise": f"revise/r{cost['round']}"}.get(cost["phase"]) or (f"execute/{cost['label'].split('/')[1]}-r{cost['round']}" if stage == "execute" else None)
        if index <= max(settings["again"].get(stage, 0), settings["again"].get("build/" + cost["label"].split("/")[1], 0) if stage == "execute" else 0):
            key = None
        item = next((item for item in rounds.get(stage, []) if item["id"] == key), None)
        if cost["error"] and key:
            item = {"schemaVersion": "chief.round/v1", "id": f"{key}/void-{index}", "number": cost["round"], "status": "void", "phase": cost["lens"] or cost["phase"], "startedAt": cost["started"], "completedAt": cost["ended"], "builderSessionIds": [], "criticSessionIds": [], "findingIds": [], "evidenceIds": [], "summary": cost["error"][:300]}
            rounds[stage].append(item)
        if item:
            item["criticSessionIds" if "critic" in cost["phase"] else "builderSessionIds"].append(name)
            item.setdefault("startedAt", cost["started"])
        sessions.append({"schemaVersion": "chief.native-session/v1", "id": name, "provider": "claude", "externalId": cost["session_id"], "status": "failed" if cost["error"] else "complete", "observedAt": cost["ended"], "attribution": "provider-api", "branch": cost["branch"], "links": [{"laneId": LANE, "stageId": stage, "roundId": item["id"] if item else None}],
                         "extensions": {"anthropic.agent-sdk": {**{key: cost[key] for key in ("label", "model", "session_id", "usd", "tokens", "turns", "seconds")}, **({"error": cost["error"]} if cost["error"] else {})}}})

    judged_last = [item for item in rounds["gauntlet"] if item["number"] == latest and item["status"] != "void"]
    good = len(judged_last) == len(settings["lenses"]) and all(item["status"] == "passed" for item in judged_last)
    works = list({item["phase"]: item for item in rounds["execute"] if item["status"] != "void"}.values())   # each tasklist's last round
    done = [item["status"] == "passed" for item in works]
    full = len(judged_last) == len(settings["lenses"]) and latest >= settings["rounds"]
    outcome = {
        "map": "passed" if all(f"map/{name}.md" in held for name in settings["subsystems"]) else "",
        "synthesize": "passed" if "architecture.md" in held else "",
        "plan": "passed" if {"plan.md", "roadmap.json"} <= held.keys() else "",
        "gauntlet": "passed" if good else "capped" if full else "",
        "revise": ("passed" if rounds["revise"] else "skipped") if good or full else "",
        "final": "passed" if "final/chief-gen-check.txt" in held and (folder / "final/chief-gen-check.txt").read_text().startswith("chief gen -n final/roadmap.json: exit 0") else "",
        "execute": "" if len(works) < len(list(folder.glob("build/*"))) or any(item["status"] != "passed" and item["number"] < 5 for item in works) else "passed" if all(done) else "capped",
    }
    stages = []
    for name in asked:
        records = rounds.get(name, [])
        numbers = sorted({item["number"] for item in records})
        void = [number for number in numbers if all(item["status"] == "void" for item in records if item["number"] == number)]
        begun = records or any(cost["stage"] == name for cost in ledger[settings["again"].get(name, 0):])
        status = stop["kind"] if stop.get("stage") == name else outcome[name] or ("queued" if begun else "not-started")
        cap = {"gauntlet": settings["rounds"], "revise": max(settings["rounds"] - 1, 1), "execute": 5}.get(name)
        said = {"passed": "Done", "capped": f"Stopped at {cap} rounds with findings open", "skipped": "Nothing to revise", "queued": "Begun, and not finished"}.get(status) or (stop.get("reason") if status in ("paused", "failed") else "Not begun")
        stages.append({"schemaVersion": "chief.stage/v1", "id": name, "title": TITLES[name], "status": status, "roundSummary": {"observed": len(numbers), "void": len(void), "current": numbers[-1] if numbers else None, "cap": max(cap, numbers[-1]) if cap and numbers else cap}, "rounds": records, "result": {"summary": said}})
    if settings["mode"] == "execute" and all(stage["status"] == "not-started" for stage in stages[:-1]):
        for stage in stages[:-1]:
            stage.update(status="skipped", result={"summary": "This run only builds"})
    if settings["mode"] == "plan" and asked[-1] == "execute" and not (folder / "build").exists():
        stages[-1].update(status="skipped", result={"summary": "What it built was set aside with the plan it was built from"})
    count = {status: sum(stage["status"] == status for stage in stages) for status in ("passed", "capped", "failed", "skipped")}
    closed = sum(count.values())
    whole = closed == len(stages) and not count["failed"] and stop.get("kind", "asked") == "asked"
    status = "complete" if whole else "paused" if stop.get("kind") == "paused" else "incomplete"
    spans = [(moment(one["started"]), moment(one["ended"]), one["ended"] == one.get("guess")) for one in settings["invocations"]]
    active = sum((end - begin).total_seconds() for begin, end, _ in spans)
    paused = sum(max(0.0, (later[0] - earlier[1]).total_seconds()) for earlier, later in zip(spans, spans[1:]))
    reasons = [one["stopped"]["reason"] for one in settings["invocations"] if (one.get("stopped") or {}).get("kind") == "paused"]
    spent = sum(cost["usd"] or 0 for cost in ledger)
    unknown = sum(cost["usd"] is None for cost in ledger)
    slug = lambda text: re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-") or "run"  # noqa: E731
    says = f"{len(sessions)} calls, ${spent:.2f} of ${settings['budget']:g}{f', {unknown} without a figure' if unknown else ''}"
    return {
        "schemaVersion": "chief.loop-run/v1", "id": f"console:{slug(settings['project'])}:{slug(folder.name)}", "definitionId": "gauntlet-runner", "project": settings["project"], "title": settings["title"], "status": status,
        "observedAt": observed, "startedAt": settings["invocations"][0]["started"], "startedAtPrecision": "exact",
        "runtime": {"activeSeconds": round(active), "activeApproximate": any(guess for *_, guess in spans), "pausedSeconds": round(paused), "pausedSecondsKnown": True, "pauseReasons": reasons, "summary": says},
        "lanes": [{"schemaVersion": "chief.lane/v1", "id": LANE, "title": settings["title"], "status": status, "summary": stop.get("reason") or says, "progress": {"metric": "closed", "completed": closed, "total": len(stages), "percent": round(closed * 100 / len(stages), 1), "passed": count["passed"], "capped": count["capped"]}, "stages": stages}],
        "nativeSessions": sessions, "findings": findings, "operatorDecisions": [], "evidence": evidence, "events": [], "followOnWork": [],
        "sources": [{"kind": "provider", "ref": str(folder), "observedAt": observed, "authority": "gauntlet-runner"}],
    }


def problems(document: dict[str, Any]) -> list[str]:
    spec = importlib.util.spec_from_file_location("validate_observation", CHIEF / "collectors" / "gauntlet" / "validate_observation.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module.validate(document)
