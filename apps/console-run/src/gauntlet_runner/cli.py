"""gauntlet-runner <repo>... --brief <file>: the entry point."""
from __future__ import annotations

import argparse
import asyncio
import fcntl
import json
import os
import re
import signal
import subprocess
import sys
from pathlib import Path
from typing import Any

from . import Stop, build, calls, credential, manifest
from .run import Run, mute, now


def pairs(text: str, number: bool = False) -> dict[str, Any]:
    found = {}
    for part in filter(None, text.split(",")):
        name, _, value = part.partition("=")
        if name not in calls.PHASES or not value:
            raise argparse.ArgumentTypeError(f"{part!r} is not <phase>=<value>; the phases are {', '.join(calls.PHASES)}")
        found[name] = float(value) if number else value
        if number and not 0 < found[name] < 1e6:
            raise argparse.ArgumentTypeError(f"{part!r} is not a number above zero")
    return found


def options() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="gauntlet-runner", description="Map, plan and judge a feature set on the Claude Agent SDK. It never merges.")
    parser.add_argument("repos", nargs="*", type=Path, metavar="repo", help="the repositories to read; the first holds the run")
    parser.add_argument("--brief", type=Path)
    parser.add_argument("--run-dir", type=Path, help="where the run is kept; name one that exists to go on with it")
    parser.add_argument("--mode", choices=("plan", "execute", "plan+execute"))
    parser.add_argument("--tasklist", metavar="NN", help="execute: the tasklist to build")
    parser.add_argument("--base", help="execute: the branch to build from (default: the one checked out)")
    parser.add_argument("--allow", action="append", metavar="COMMAND", help="execute: a test command the builder and its critic may run, as 'npm test:*'")
    parser.add_argument("--lock", help="execute: the wrapper every command allowed this way must go through")
    parser.add_argument("--budget", type=float, metavar="USD", help="the most the whole run may spend (default 50)")
    parser.add_argument("--phase-budget", type=lambda text: pairs(text, True), metavar="PHASE=USD,...", help="the most one call of a phase may spend")
    parser.add_argument("--models", type=pairs, metavar="PHASE=MODEL,...")
    parser.add_argument("--turns", type=lambda text: pairs(text, True), metavar="PHASE=N,...", help="the most turns one call of a phase may take")
    parser.add_argument("--subsystems", metavar="A,B=PATH:PATH", help="what to map, one call each (default: the first repository's top folders)")
    parser.add_argument("--lenses", help="which of the lenses judge (default: all)")
    parser.add_argument("--lens-file", action="append", type=Path, metavar="FILE", help="a lens of your own")
    parser.add_argument("--rounds", type=int, help="the most rounds of judging (default 3)")
    parser.add_argument("--from", dest="start", choices=calls.STAGES, help="run this phase and the later ones again; what they wrote is moved to earlier/")
    parser.add_argument("--to", choices=calls.STAGES[:-1], help="stop after this phase")
    parser.add_argument("--keychain", metavar="ITEM", help="read an API key from this macOS Keychain item in place of the Console sign-in")
    parser.add_argument("--dry-run", action="store_true", help="print every prompt and its options, and call nothing")
    parser.add_argument("--check", action="store_true", help="say which credential a run would use, and stop")
    return parser


def subsystems(text: str | None, repos: list[Path]) -> dict[str, list[str]]:
    if not text:
        listed = os.fsdecode(subprocess.run(["git", "-C", str(repos[0]), "ls-tree", "-d", "-z", "--name-only", "HEAD"], capture_output=True).stdout).split("\0")
        found = {}
        for folder in [name for name in listed if name and not name.startswith(".")] or ["."]:
            name = re.sub(r"[^\w.-]+", "-", folder if folder != "." else repos[0].name)
            while name in found:
                name += "-2"
            found[name] = [str(repos[0] / folder)]
        return found
    found = {}
    for part in filter(None, text.split(",")):
        name, _, paths = part.partition("=")
        name = name.strip()
        if not re.fullmatch(r"\w[\w.-]*", name):
            raise Stop(f"--subsystems: {name!r} cannot name a file")
        places = {path: [str(repo / path) for repo in repos if (repo / path).exists()] for path in (paths or name).split(":")}
        if paths and not all(places.values()):
            raise Stop(f"--subsystems: {part}: no such path in {', '.join(map(str, repos))}")
        found[name] = [place for there in places.values() for place in there] or [f"wherever {name} lives"]
    return found


def lenses(chosen: str | None, files: list[Path]) -> dict[str, str]:
    own = {path.stem: path for path in sorted((calls.TEMPLATES / "lenses").glob("*.md"))}
    unknown = [name for name in filter(None, (chosen or "").split(",")) if name not in own]
    if unknown:
        raise Stop(f"--lenses: no lens {unknown[0]!r}; there are {', '.join(own)}")
    found = {name: str(path) for name, path in own.items() if not chosen or name in chosen.split(",")}
    for path in files:
        if not path.is_file() or path.stem in found or not re.fullmatch(r"\w[\w.-]*", path.stem):
            raise Stop(f"lens file {path}: {'no such file' if not path.is_file() else 'its name is taken, or cannot name a file'}")
        found[path.stem] = str(path.resolve())
    return found


def text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        raise Stop(f"{path} cannot be read: {exc}") from None


def settle(args: argparse.Namespace) -> tuple[Path, dict[str, Any]]:
    """The run's directory and settings: those it has, with what this command line says over them."""
    old = args.run_dir and args.run_dir.expanduser().resolve()
    settings = json.loads(text(old / "run.json")) if old and (old / "run.json").is_file() else None
    repos = [str(repo.expanduser().resolve()) for repo in args.repos] or (settings or {}).get("repos", [])
    if not repos or not (settings or args.brief or args.mode == "execute"):
        raise Stop("name a repository and a --brief, or the --run-dir of a run to go on with")
    for repo in repos:
        if subprocess.run(["git", "-C", repo, "rev-parse", "HEAD"], capture_output=True).returncode:
            raise Stop(f"{repo} is not a git repository with a commit")
    folder = old or Path(repos[0]) / ".chief" / "gauntlet-runner" / now().replace(":", "").replace("Z", "")
    if settings is None:
        brief = text(args.brief) if args.brief else f"# Build {args.tasklist}\n"
        # A brief may name its own lens files and the rules that bind the plan, a line each.
        named = {key: [((args.brief or Path()).parent / value).resolve() for value in re.findall(rf"^{key}:[ \t]*(\S.*?)[ \t]*$", brief, re.M)] for key in ("lens-file", "rules")}
        for path in named["rules"]:
            if not path.is_file():
                raise Stop(f"the brief's line `rules:` names {path}, and there is no such file. The path is from the brief's folder; write rules that are not a file under another heading")
        heading = re.search(r"^#\s+(.+)$", brief, re.M)
        settings = {"project": Path(repos[0]).name, "title": heading[1].strip() if heading else args.brief.stem, "brief": brief, "rules": list(map(str, named["rules"])), "mode": "plan", "tasklist": None, "base": None, "keychain": None,
                    "allow": [], "lock": None, "budget": 50.0, "caps": {}, "models": {}, "turns": {}, "rounds": 3, "to": None, "invocations": [], "branches": {}, "again": {},
                    "subsystems": subsystems(args.subsystems, [Path(repo) for repo in repos]), "lenses": lenses(args.lenses, [*(args.lens_file or []), *named["lens-file"]])}
    elif args.subsystems or args.lenses or args.lens_file or args.brief:
        raise Stop("the brief, the subsystems and the lenses belong to a run from its start: begin a new one to change them")
    settings["repos"], settings["to"] = repos, args.to
    settings.update({key: value for key in ("mode", "tasklist", "base", "keychain", "allow", "lock", "budget", "rounds") if (value := getattr(args, key)) is not None})
    settings["caps"].update(args.phase_budget or {})
    settings["models"].update(args.models or {})
    settings["turns"].update({phase: max(1, int(turns)) for phase, turns in (args.turns or {}).items()})
    if not 0 < settings["budget"] < 1e6 or settings["rounds"] < 1:
        raise Stop("--budget is an amount in dollars, and --rounds at least 1")
    if settings["mode"] != "plan" and not settings["tasklist"]:
        raise Stop(f"--mode {settings['mode']} needs --tasklist NN")
    if settings["mode"] == "execute" and ((args.start or "execute") != "execute" or args.to or args.rounds):   # the run has built since it planned
        if args.mode:
            raise Stop(f"--mode execute only builds: --{'to' if args.to else 'rounds' if args.rounds else 'from'} is for a plan")
        settings["mode"] = "plan"
    if settings["mode"] == "plan" and args.start == "execute":
        raise Stop("--from execute needs --mode execute and --tasklist NN")
    if args.start and args.to and calls.STAGES.index(args.start) > calls.STAGES.index(args.to):
        raise Stop(f"--from {args.start} comes after --to {args.to}")
    return folder, settings


def rehearse(run: Run) -> None:
    settings = run.settings
    asked = []
    if settings["mode"] != "execute":
        asked = [run.map_call(name, paths) for name, paths in settings["subsystems"].items()] + [run.synthesize_call(), run.plan_call()]
        asked += [run.critic_call(lens, 1) for lens in settings["lenses"]] + [run.revise_call(1), run.final_call()]
    if settings["mode"] != "plan":
        asked += build.requests(run, settings["tasklist"], f"<the branch of {settings['tasklist']}>", 1, settings["base"] or "<the one checked out>", Path("<worktree>/builder"), Path("<worktree>/critic"))
    last = calls.STAGES.index(settings["to"] or "execute")
    for call in [call for call in asked if calls.STAGES.index(call.stage) <= last]:
        print(f"=== {call.label} · at most ${call.usd:g} ===\noptions {json.dumps(call.options, indent=2)}\nprompt\n{call.prompt}\n")
    print(f"Nothing was called. The run would stop at ${settings['budget']:g}.")


def observe(run: Run) -> bool:
    try:
        document = manifest.build(run.dir, now())
        wrong = manifest.problems(document)
        if wrong:
            raise Stop("the observation is not valid, so it was not written: " + "; ".join(wrong[:5]))
    except Exception as exc:  # noqa: BLE001 - a file corrected into something unreadable, or a record that is not valid
        run.away(["loop-run.json"])   # what it says is no longer so
        run.log(f"no observation: {exc}")
        return False
    run.write("loop-run.json", json.dumps(document, indent=2) + "\n")
    return True


def carry(run: Run, start: str | None) -> dict[str, str] | None:
    """Run what is asked, and return why it stopped short, if it did."""
    async def phases() -> None:
        # A signal ends the run like any other stop: the worktree goes and the observation is written.
        for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            if signal.getsignal(number) != signal.SIG_IGN:   # `nohup` means it
                asyncio.get_running_loop().add_signal_handler(number, asyncio.current_task().cancel)
        if run.settings["mode"] != "execute":
            await run.plan()
        if run.settings["mode"] != "plan" and not run.settings["to"]:
            await build.execute(run)

    try:
        if start:
            run.aside(start)
        observe(run)   # what the last invocation left may say `complete`; if this one is killed, nothing else corrects it
        asyncio.run(phases())
        return {"kind": "asked", "stage": "", "reason": f"Stopped after {run.settings['to']}, as asked"} if run.settings["to"] else None
    except Stop as stop:
        return {"kind": stop.kind, "stage": stop.stage or "", "reason": str(stop)}
    except (KeyboardInterrupt, asyncio.CancelledError):
        return {"kind": "paused", "stage": run.stage, "reason": "Interrupted"}
    except Exception as exc:  # noqa: BLE001 - whatever it is, the run is over and its record has to say so
        return {"kind": "failed", "stage": run.stage, "reason": f"{type(exc).__name__}: {exc}"}


def main(argv: list[str] | None = None) -> int:
    args = options().parse_intermixed_args(argv)
    try:
        if args.check:
            kept = args.run_dir and args.run_dir.expanduser() / "run.json"
            item = args.keychain or (json.loads(kept.read_text())["keychain"] if kept and kept.is_file() else None)
            print(f"credential: {credential.find(item).source}")
            return 0
        folder, settings = settle(args)
        if args.dry_run:
            try:
                rehearse(Run(folder, settings, None))
                sys.stdout.flush()
            except BrokenPipeError:   # `| head` has read enough
                mute()
            return 0
        run = Run(folder, settings, credential.find(settings["keychain"]))
        import claude_agent_sdk  # noqa: F401 - missing is said before anything is made
    except ImportError:
        print("gauntlet-runner: claude-agent-sdk is not installed. Start it with: uv run --project apps/console-run gauntlet-runner", file=sys.stderr)
        return 2
    except (Stop, ValueError) as exc:   # ValueError: a run.json that is no longer JSON
        print(f"gauntlet-runner: {f'{args.run_dir}/run.json: ' if not isinstance(exc, Stop) else ''}{exc}", file=sys.stderr)
        return 2
    folder.mkdir(parents=True, exist_ok=True)
    if folder.parent.name == "gauntlet-runner":   # inside a repository: a run is not part of it
        (folder.parent / ".gitignore").write_text("*\n")
    held = (folder / "log.txt").open("a")   # held to the end: two runners in one directory would each spend the budget
    try:
        fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print(f"gauntlet-runner: another runner is at work in {folder}", file=sys.stderr)
        return 2
    run.recover()
    if not run.has("brief.md"):
        run.write("brief.md", settings.pop("brief", f"# {settings['title']}\n"))
    killed = manifest.stamp(folder / "log.txt")
    for one in settings["invocations"]:
        if one.get("stopped", {}).get("kind") == "open":   # it was killed: the last thing it wrote is as late as it is known to have run
            one.update(ended=killed, guess=killed, stopped={"kind": "killed", "stage": "", "reason": "The runner was killed"})
    begun = now()
    settings["invocations"].append({"started": begun, "ended": begun, "guess": begun, "stopped": {"kind": "open", "stage": "", "reason": f"Started {begun}, and not ended when this was written"}})
    run.save()
    run.log(f"run {folder}")
    run.log(f"credential: {run.credential.source}")
    stopped = carry(run, args.start)
    settings["invocations"][-1] = {"started": begun, "ended": now(), **({"stopped": stopped} if stopped else {})}
    run.save()
    run.log(stopped["reason"] if stopped else "finished")
    run.log(f"${run.spent():.2f} of ${settings['budget']:g} spent")
    if not observe(run):
        return 1
    return 1 if stopped and stopped["kind"] != "asked" else 0
