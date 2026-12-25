# The gauntlet runner

> **Status:** Current · **Updated:** 2026-12-24 · **Owner:** chief

An **opt-in** package that plans a feature set on the Claude Agent SDK: it maps the code, writes a plan, has
strict critics judge it, revises it, and turns the result into a roadmap `chief gen` accepts. It can then
build one of those tasklists on a branch. It never merges.

It runs on its own. There is no `chief` command for it and `install.sh` does not install it. Chief only reads
the record it leaves behind. Design: [docs/explanation/console-runs.md](../../docs/explanation/console-runs.md).
Prompts: [`templates/console/`](../../templates/console/README.md).

**Runs cost money.** They are billed to a Claude Console organization's API credit. The one run measured so
far, of an earlier runner, cost $71.75. This package has been tested against a stub of the SDK and has not
yet made a paid run, so start with `--dry-run`, then `--to map`.

## Start

From a checkout of Chief, with [uv](https://docs.astral.sh/uv/) and Python 3.10 or later on macOS or Linux:

```bash
CLAUDE_CONFIG_DIR=~/.chief/claude-console claude /login    # once: choose the Console account
```

```bash
uv run --project apps/console-run gauntlet-runner --check
```

```bash
uv run --project apps/console-run gauntlet-runner ~/code/shop --brief brief.md --dry-run
```

```bash
uv run --project apps/console-run gauntlet-runner ~/code/shop --brief brief.md --to map
```

`--check` says which credential a run would use. `--dry-run` prints every prompt, its options and its cap, and
calls nothing. Each run prints its directory; name it to go on:

```bash
uv run --project apps/console-run gauntlet-runner --run-dir ~/code/shop/.chief/gauntlet-runner/2026-12-24T101500
```

To leave a long run alone, start it with `nohup`. Ctrl-C or a closed terminal stops it, and `--run-dir` goes on.
A run whose judging ends at the cap with findings open says NOT PASSED, and still exits 0.

A phase whose file is there is not run again, so you can correct a file by hand and go on from it. `--from plan`
runs that phase and the later ones again, and moves what they had written to `earlier/`. `--from gauntlet`
judges the plan as it stands, corrections included. More `--rounds` on a finished run go on judging, and a
revision brings a new final plan. A correction changes only what runs after it: once you correct `plan.md`
in a finished run, use `--from gauntlet` or `--from final`. `--from revise` judges again as well, because a
revision answers a judgement. `--to gauntlet` stops before a revision.

## Options

| Option | |
|---|---|
| `--mode plan`, `execute`, `plan+execute` | plan is the default; the other two need `--tasklist NN` |
| `--budget 50` | the most the whole run may spend, in dollars |
| `--phase-budget map=3,plan=15` | the most one call of a phase may spend |
| `--turns build=300` | the most turns one call of a phase may take |
| `--models critic=sonnet` | another model for a phase |
| `--subsystems cart,pay=src/pay:lib/pay` | what to map, one call each; otherwise the first repository's top folders. Files that lie beside them are then mapped by nobody: name them, as `root=main.py:setup.py` |
| `--lenses security,what-breaks` | which lenses judge; otherwise all of `templates/console/lenses/` |
| `--lens-file money.md` | a lens of your own |
| `--rounds 3` | the most rounds of judging |
| `--from`, `--to` | `map`, `synthesize`, `plan`, `gauntlet`, `revise`, `final`; `--from execute` builds again on the same branch |
| `--base main` | execute: the branch to build from; otherwise the one checked out when it builds. The run remembers it for the next tasklist |
| `--allow 'npm test:*'` | execute: a command the builder and its critic may run, once per command |
| `--lock ./heavy.sh` | execute: those commands are allowed only through this wrapper |
| `--keychain NAME` | an API key from this macOS Keychain item, in place of the sign-in; the run remembers the name |

The phases with a budget and a model are `map`, `synthesize`, `plan`, `critic`, `revise`, `final`, `build` and
`build-critic`. A brief may hold a line `lens-file: path` or `rules: path`, in lower case and relative to the brief. A file
that is not there stops the run before it starts.

## What it does with your money, your key and your code

- **Budget.** A call starts only when what is spent, plus the caps of the calls that are open, plus its own cap
  fits the budget. A call that ends without a figure counts for its whole cap. The SDK itself holds a call to
  its cap and looks between turns, so one call can pass it by the price of a turn.
- **Credit that runs out** pauses the run. Add credit and start it again with `--run-dir`.
- **Key.** The sign-in directory, or the key, goes to the SDK's process and nowhere else. A run refuses to start
  from a shell that has `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN` or `CLAUDE_CODE_OAUTH_TOKEN` set. Every other
  `*_API_KEY`, and the switch for a cloud provider, is blanked for the agents.
- **Reading phases** have no write tool: at most Read, Glob, Grep and five read-only git commands, with the
  options that write a file or start a program refused (and with them any `git grep` for a capital O). The Claude CLI enforces that list; it is not a sandbox.
- **The builder** edits in a worktree of its own, and runs git, `.chief/verify.sh` and what you `--allow`. Those
  commands run with your rights and are not sandboxed: a test you allow can do whatever a test can do.
- **Its worktree holds what is committed**, so nothing that is installed, such as `node_modules`. Allow the command
  that installs it too, as `--allow 'npm ci'`.
- **A tasklist that depends on another** is built from the base branch alone. The run says so when the other is not
  merged; merge that first, or name its branch with `--base`.
- **Execute mode never merges** and refuses a branch it did not make. The branch stays; the worktree goes, and
  what the builder left uncommitted, ignored files apart, is kept as `build/<tasklist>/left-<n>.patch`, and the
  next builder is told of it.

## Showing runs in the portfolio

Every run writes `loop-run.json`, a `chief.loop-run/v1` record. Name it in the portfolio's configuration:

```json
"private": { "root": "~/code", "loopRuns": "~/code/*/.chief/gauntlet-runner/*/loop-run.json" }
```

## Tests

`python3 -m unittest discover -s apps/console-run/tests` and `test/console-*.sh`, all against
`tests/stub/`. Nothing in them can spend anything.
