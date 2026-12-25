"""A stand-in for the Agent SDK that answers from a script and calls nothing.

It takes the options claude-agent-sdk 0.2.205 takes, and refuses any other. $STUB is a JSON file:
`rules`, tried in order, each {match, answer?, usd?, error?, raises?, seconds?, commit?, leave?, change?, lock?, lingers?, times?}, where
`match` is searched for in the prompt; `log`, where each call is written down with its environment.
"""
import asyncio
import json
import os
import re
import subprocess
from dataclasses import asdict, dataclass, field
from pathlib import Path

OPTIONS = ("model", "tools", "allowed_tools", "disallowed_tools", "permission_mode", "max_turns", "max_budget_usd", "cwd", "add_dirs", "env", "setting_sources", "strict_mcp_config")
ROADMAP = {"phases": [{"name": "First", "items": [{"title": "Cart opens on a phone", "description": "The cart fits a phone's width.", "touches": ["cart"]}, {"title": "Pay by card", "description": "A card can pay.", "deps": ["cart-opens-on-a-phone"]}]}]}
PASS = {"lens": "x", "round": 1, "verdict": "pass", "findings": [], "checked": ["the plan"]}
DEFAULTS = [
    ("You are a MAPPER", "# Map\n\nThe cart lives in cart/a.\n"),
    ("You are the SYNTHESIZER", "# Architecture\n\nTwo folders.\n"),
    ("You are the PLANNER again", "=== PLAN ===\n# Plan\n\nRevised plan.\n=== ROADMAP ===\n" + json.dumps(ROADMAP) + "\n=== DECISIONS ===\n- Took the finding.\n"),
    ("You are the PLANNER", "=== PLAN ===\n# Plan\n\nFirst plan.\n=== ROADMAP ===\n" + json.dumps(ROADMAP)),
    ("You are the FINALIZER", "=== PLAN ===\n# Plan\n\nFinal plan.\n=== DECISIONS ===\n- Took the finding.\n=== ROADMAP ===\n" + json.dumps(ROADMAP)),
    ("You are the BUILDER", "# Report\n\nBuilt it.\n"),
    ("CRITIC", json.dumps(PASS)),
]
used = {}


@dataclass
class ClaudeAgentOptions:
    model: str = None
    tools: list = None
    allowed_tools: list = field(default_factory=list)
    disallowed_tools: list = field(default_factory=list)
    permission_mode: str = None
    max_turns: int = None
    max_budget_usd: float = None
    cwd: str = None
    add_dirs: list = field(default_factory=list)
    env: dict = field(default_factory=dict)
    setting_sources: list = None
    strict_mcp_config: bool = False


@dataclass
class ResultMessage:
    subtype: str
    is_error: bool
    num_turns: int
    session_id: str
    total_cost_usd: float = None
    usage: dict = None
    result: str = None
    errors: list = None


async def query(*, prompt, options):
    script = json.loads(Path(os.environ["STUB"]).read_text())
    rule = {}
    for index, one in enumerate(script.get("rules", [])):
        if re.search(one["match"], prompt) and used.get(index, 0) < one.get("times", 99):
            used[index] = used.get(index, 0) + 1
            rule = one
            break
    with open(script["log"], "a") as out:
        out.write(json.dumps({"prompt": prompt, "options": asdict(options), "parent": {key: os.environ.get(key) for key in ("ANTHROPIC_API_KEY", "CLAUDE_CONFIG_DIR")}, "at": subprocess.run(["git", "-C", options.cwd, "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip(), "head": subprocess.run(["git", "-C", options.cwd, "status", "--short", "--branch"], capture_output=True, text=True).stdout}) + "\n")
    if "commit" in rule:
        (Path(options.cwd) / rule["commit"]).write_text(os.urandom(8).hex())
        subprocess.run(["git", "add", rule["commit"]], cwd=options.cwd, check=True)
        subprocess.run(["git", "-c", "user.name=b", "-c", "user.email=b@example.com", "commit", "-qm", "built"], cwd=options.cwd, check=True)
    if "leave" in rule:
        (Path(options.cwd) / rule["leave"]).write_text("not committed\n")
    for name, text in rule.get("change", {}).items():
        (Path(options.cwd) / name).write_bytes(text.encode("latin-1"))
    await asyncio.sleep(rule.get("seconds", 0))
    if "lock" in rule:
        Path(subprocess.run(["git", "rev-parse", "--git-path", "index.lock"], cwd=options.cwd, capture_output=True, text=True).stdout.strip()).touch()
    if "raises" in rule:
        raise RuntimeError(rule["raises"])
    answer = rule.get("answer", next((text for start, text in DEFAULTS if start in prompt), ""))
    error = rule.get("error")
    yield ResultMessage("success", bool(error), 3, f"session-{sum(used.values())}-{os.urandom(4).hex()}", rule.get("usd", 0.5), {"input_tokens": 1200, "output_tokens": 300, "service_tier": "standard"}, error or (answer if isinstance(answer, str) else json.dumps(answer)))
    if "lingers" in rule:
        (Path(script["log"]).parent / "answered").touch()
        await asyncio.sleep(rule["lingers"])
