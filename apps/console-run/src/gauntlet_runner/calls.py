"""What each phase asks for: its prompt, and the exact options the SDK is given."""
from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from . import CHIEF, Stop, credential

TEMPLATES = CHIEF / "templates" / "console"
READ = ["Read", "Glob", "Grep"]
GIT = [f"Bash(git {verb}:*)" for verb in ("show", "log", "ls-tree", "grep", "diff")]
# Read-only git still has options that write a file or run a program, and takes them cut short (--outp) or joined (-nO).
# A joined -O cannot be told from a capital O in what is searched for, so `git grep` refuses both; Grep takes either.
# `git diff --no-index` reads any file there is.
NEVER = [*(f"Bash(git {verb} *{option}*)" for verb in ("show", "log", "ls-tree", "grep", "diff") for option in ("--out", "--op", "--ext", "--textc", "--no-in")), "Bash(git grep *O*)",
         *(f"Read({place}/**)" for place in ("~/.claude", "~/.ssh", "~/.aws", "~/.gnupg", "~/.config/gh"))]
COMMIT = [f"Bash(git {verb}:*)" for verb in ("status", "add", "commit", "restore", "rm", "mv")]


@dataclass(frozen=True)
class Phase:
    model: str
    usd: float
    turns: int
    tools: tuple[str, ...]
    returns: tuple[str, ...] = ()


# `returns` names the documents of an answer that holds more than one.
PHASES = {
    "map": Phase("sonnet", 5, 60, (*READ, *GIT)),
    "synthesize": Phase("sonnet", 8, 30, ("Read",)),
    "plan": Phase("opus", 20, 80, tuple(READ), ("PLAN", "ROADMAP")),
    "critic": Phase("opus", 6, 50, tuple(READ)),
    "revise": Phase("opus", 15, 60, tuple(READ), ("PLAN", "ROADMAP", "DECISIONS")),
    "final": Phase("opus", 8, 20, ("Read",), ("PLAN", "DECISIONS", "ROADMAP")),
    "build": Phase("opus", 10, 150, (*READ, *GIT, *COMMIT)),
    "build-critic": Phase("opus", 5, 60, (*READ, *GIT)),
}
STAGES = ("map", "synthesize", "plan", "gauntlet", "revise", "final", "execute")
VERDICT = ('Your final answer is one JSON object and nothing else: {"lens": string, "round": number, "verdict": "pass" or "revise", '
           '"findings": [{"id": string, "severity": "blocker", "major" or "minor", "claim": string, "evidence": string, "suggested_change": string}], "checked": [string]}')


def contract() -> str:
    """What `chief gen` takes, from the page that says it. A planner that has to guess a field name is refused after the plan is paid for."""
    page = (CHIEF / "docs" / "reference" / "roadmap-input.md").read_text()
    return "ROADMAP meets this contract, and a field it does not name is refused.\n\n" + page[page.index("## The document"):page.index("### The seeded user story")].strip()


@dataclass(frozen=True)
class Call:
    """One prompt and one answer. `stage` is where the observation files it."""

    phase: str
    stage: str
    label: str
    prompt: str
    options: dict[str, Any]
    usd: float
    round: int | None = None
    lens: str | None = None
    branch: str | None = None


def fill(name: str, values: dict[str, Any]) -> str:
    text = re.sub(r"\{\{\s*([A-Z_]+)\s*\}\}", lambda m: str(values[m[1]]) if m[1] in values else m[0], (TEMPLATES / name).read_text())
    # Looked for in the template alone: a value may quote a pair of braces of its own.
    missing = sorted({key for key in re.findall(r"\{\{\s*([^}\n]*)", (TEMPLATES / name).read_text()) if key.strip() not in values})
    if missing:
        raise Stop(f"templates/console/{name}: nothing fills {{{{{missing[0].strip()}}}}}, so it is not sent")
    return text


def make(phase: str, stage: str, label: str, values: dict[str, Any], settings: dict[str, Any], *, cwd: Path, dirs: list[Path], gates: list[str] = (), extra: str = "", **links: Any) -> Call:
    kind = PHASES[phase]
    if phase in ("critic", "build-critic"):
        returns = VERDICT
    elif kind.returns:
        returns = "Your final answer holds the complete content of each document and nothing else, each under its own marker line, in this order: " + ", ".join(f"=== {name} ===" for name in kind.returns) + ". ROADMAP is JSON, without a code fence."
    else:
        returns = "Your final answer is the complete content of the document and nothing else."
    allowed = [*kind.tools, *(f"Bash({gate})" for gate in gates)]
    names = [tool for tool in dict.fromkeys(rule.split("(")[0] for rule in allowed)]
    builds = phase == "build"
    if builds:
        # acceptEdits also accepts an edit in an added directory, so a builder is given none: it may read them by rule.
        allowed = [rule for rule in allowed if rule not in READ] + [f"Read(/{path}/**)" for path in dirs] + [f"Read(/{path})" for path in settings["rules"]] + [f"Edit(/{cwd}/**)"]
        names += ["Edit", "Write"]
    options = {
        "model": settings["models"].get(phase, kind.model),
        "tools": names,
        "allowed_tools": allowed,
        "disallowed_tools": [*NEVER, f"Read(/{credential.home()}/**)"],
        "permission_mode": "acceptEdits" if builds else "default",
        "max_turns": settings["turns"].get(phase, kind.turns),
        "max_budget_usd": settings["caps"].get(phase, kind.usd),
        "cwd": str(cwd),
        "add_dirs": [] if builds else [str(path) for path in dirs if path != cwd],
        # A repository's own settings could allow more than the phase does, or start a server.
        "setting_sources": [],
        "strict_mcp_config": True,
    }
    prompt = "\n\n".join(part for part in (fill(f"{phase}.md", values).strip(), extra, returns) if part)
    return Call(phase, stage, label, prompt, options, options["max_budget_usd"], **links)


def split(answer: str, names: tuple[str, ...]) -> dict[str, str]:
    """The documents of one answer, by the marker line each stands under."""
    parts = re.split(rf"^=== ({'|'.join(names)}) ===[ \t]*$", answer, flags=re.M)
    found = {name: body.strip() + "\n" for name, body in zip(parts[1::2], parts[2::2])}
    missing = [name for name in names if not found.get(name, "").strip()]
    if missing:
        raise Stop(f"the answer has no === {missing[0]} === document")
    return found
