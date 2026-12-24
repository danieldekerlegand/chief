"""Execute mode: a builder and a critic on one tasklist, in worktrees of their own. It never merges."""
from __future__ import annotations

import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path
from typing import Any

from . import Stop, calls, manifest
from .run import Run, verdict

ROUNDS = 5


def git(where: Path, *arguments: str, check: bool = True) -> str:
    done = subprocess.run(["git", "-C", str(where), *arguments], capture_output=True, text=True, errors="replace")
    if check and done.returncode:
        raise Stop(f"git {arguments[0]}: {done.stderr.strip()[:300]}", stage="execute")
    return done.stdout.strip()


def gates(settings: dict[str, Any]) -> list[str]:
    """The commands a builder and its critic may run besides git. With a lock, only through it."""
    allowed = [".chief/verify.sh:*", *settings["allow"]]
    return [f"{settings['lock']} {command}" for command in allowed] if settings["lock"] else allowed


def requests(run: Run, stem: str, branch: str, number: int, base: str, builder: Path, judge: Path) -> tuple[calls.Call, calls.Call]:
    record = run.dir / "build" / stem
    seen = [run.dir, *run.repos]
    commands = ", ".join(f"`{gate.removesuffix(':*')}`" for gate in gates(run.settings))
    note = f"The tasklist is `{record}/tasklist.json`. Besides git you may run only: {commands}. Any other command is refused; say which one you needed."
    left = [f"`{path}`" for path in sorted([*record.glob("**/*.patch"), *run.dir.glob(f"earlier/*/build/{stem}/**/*.patch")])]
    before = max(run.dir.glob(f"earlier/*/build/{stem}/round-*/verdict.json"), key=lambda path: (int(path.parts[-5]), int(path.parts[-2][6:])), default=None)
    values = {"TASKLIST": stem, "BRANCH": branch, "ROUND": number}
    made = run.call("build", "execute", f"build/{stem}/r{number}", {**values, "WORKTREE": builder}, cwd=builder, dirs=seen, gates=gates(run.settings), extra=note + (f" An attempt that was cut off left work it had not committed: {', '.join(left)}." if left else "") + (f" The branch holds an earlier build, last judged in `{before}`." if before and number == 1 else ""), round=number, branch=branch)
    note += f" Compare with the base branch `{base}`."
    judged = run.call("build-critic", "execute", f"build-critic/{stem}/r{number}", {**values, "WORKTREE": judge}, cwd=judge, dirs=seen, gates=gates(run.settings), extra=note, round=number, branch=branch)
    return made, judged


def listed(run: Run) -> Path:
    config = run.repos[0] / ".chief" / "config"
    place = re.search(r"""^\s*(?:export\s+)?CHIEF_TASKS_DIR=["']?([^"'\s#]+)""", config.read_text() if config.is_file() else "", re.M)
    return run.repos[0] / (place[1] if place else "tasks/chief")


def tasklist(run: Run) -> tuple[str, dict[str, Any]]:
    """The one `--tasklist NN` names: as it stands in the repository, or as the final roadmap generates it."""
    wanted = run.settings["tasklist"]
    match = lambda name: name == wanted or name.startswith(f"{wanted}-")  # noqa: E731
    found = {}
    for path in sorted(listed(run).glob("*.json")):
        if match(path.stem):
            try:
                found[path.stem] = json.loads(path.read_text())
                found[path.stem].get("branchName")
            except (ValueError, AttributeError) as exc:
                raise Stop(f"{path} is not a tasklist: {exc}", stage="execute") from None
    if not found and run.has("final/roadmap.json"):
        found = {item["name"]: item["tasklist"] for item in run.generate() if match(item["name"])}
    if len(found) != 1:
        raise Stop(f"--tasklist {wanted} names {len(found) or 'no'} tasklist{'s' if len(found) > 1 else ''}{': ' + ', '.join(found) if found else ''}", stage="execute")
    return next(iter(found.items()))


def clear(run: Run, room: Path, record: str) -> None:
    """Take a room's worktrees away. What the builder left uncommitted goes with them, so it is kept as a patch, byte for byte."""
    repo, builder = run.repos[0], room / "builder"
    if builder.is_dir():
        left = subprocess.run(["git", "-C", str(builder), "add", "-A"], capture_output=True)
        if not left.returncode:
            left = subprocess.run(["git", "-C", str(builder), "diff", "--cached", "--binary", "--no-ext-diff", "--no-textconv", "--no-color"], capture_output=True)
        if left.returncode:
            run.log(f"what the builder left could not be saved, so its worktree stays: {builder}")
            return
        if left.stdout:
            number = 1 + len(list((run.dir / record).glob("*.patch")))
            run.write(f"{record}/left-{number}.patch", left.stdout)
    for tree in (builder, room / "critic"):
        git(repo, "worktree", "remove", "--force", str(tree), check=False)
    shutil.rmtree(room, ignore_errors=True)
    git(repo, "worktree", "prune", check=False)


async def execute(run: Run) -> None:
    stem, wanted = tasklist(run)
    repo, branch, made = run.repos[0], wanted.get("branchName") or f"chief/{stem}", run.settings["branches"]
    base = made.get(branch, {}).get("base") or run.settings["base"] or git(repo, "branch", "--show-current")
    if not base:
        raise Stop("no branch is checked out to build from: name one with --base", stage="execute")
    if branch == base:
        raise Stop(f"{stem} names the base branch {base} as its own", stage="execute")
    git(repo, "rev-parse", "--verify", f"refs/heads/{base}")
    record = f"build/{stem}"
    exists = bool(git(repo, "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}", check=False))
    if exists and branch not in made:
        raise Stop(f"the branch {branch} is there already, and this run did not make it", stage="execute")
    if not exists and list((run.dir / record).glob("round-*/report.md")):
        raise Stop(f"{branch} is gone, merged or deleted since this run built it. --from execute builds it again", stage="execute")
    made[branch] = {"base": base, "stem": stem}
    run.save()
    run.write(f"{record}/tasklist.json", json.dumps(wanted, indent=2) + "\n")
    # A runner that was killed left its room behind, and its worktree still holds a branch.
    for tree, held in re.findall(r"^worktree (.+/gauntlet-runner-[^/]+)/builder\nHEAD .*\nbranch refs/heads/(.+)$", git(repo, "worktree", "list", "--porcelain"), re.M):
        if held in made:
            clear(run, Path(tree), f"build/{made[held]['stem']}")
    run.log(f"{stem} is built on {branch}, from {base}")
    done = (listed(run) / "completed").glob("*.json")
    waits = sorted({str(name) for name in wanted.get("dependsOn") or []} - {path.stem for path in done})
    if waits:
        run.log(f"NOTE: {stem} depends on {', '.join(waits)}, not merged as far as this repository says. The build has only what is on {base}")
    room = Path(tempfile.mkdtemp(prefix="gauntlet-runner-")).resolve()
    builder, judge = room / "builder", room / "critic"
    number = 1
    try:
        git(repo, "worktree", "add", *([] if exists else ["-b", branch]), str(builder), *([branch] if exists else [base]))
        for number in range(1, ROUNDS + 1):
            place = f"{record}/round-{number}"
            build, critic = requests(run, stem, branch, number, base, builder, judge)
            if not run.has(f"{place}/report.md"):
                await run.document(build, {"REPORT": f"{place}/report.md"})
            if not run.has(f"{place}/verdict.json"):
                if git(repo, "rev-parse", branch) == git(repo, "merge-base", branch, base):
                    found = verdict(json.dumps({"verdict": "revise", "findings": [{"id": "nothing-committed", "severity": "blocker", "claim": f"The builder committed nothing on {branch}"}]}), "build", number)
                else:
                    git(repo, "worktree", "add", "--detach", str(judge), branch)
                    try:
                        found = verdict(await run.ask(critic), "build", number)
                    finally:
                        git(repo, "worktree", "remove", "--force", str(judge), check=False)
                run.write(f"{place}/verdict.json", json.dumps(found, indent=2) + "\n")
            found = manifest.read(run.dir / place / "verdict.json")
            run.log(f"{stem} round {number}: {'pass' if manifest.passes(found) else 'revise'}, {len(found['findings'])} findings")
            if manifest.passes(found):
                break
        else:
            run.log(f"NOT PASSED: judging stopped at {ROUNDS} rounds, with {len(found['findings'])} findings open in {place}/verdict.json")
        run.log(f"{branch} is left for you: nothing was merged")
    finally:
        clear(run, room, record)
