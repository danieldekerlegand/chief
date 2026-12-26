# Loop status files (`chief track run`)

> **Status:** Current · **Updated:** 2026-12-25 · **Owner:** chief

A loop that opts in writes one file per run into its own repository, and Git carries it to wherever Chief reads
it. The file is a [`chief.loop-run/v1`](../../packages/contracts/loop-run.schema.json) record: its stages, critic
rounds, questions for the operator and the sessions that worked on it. Chief only reads it. Why it is done this
way is in [the design](../explanation/portable-gauntlet-observation.md).

Use it for a loop whose repository has no [README tracker](readme-tracker.md), or for a run that has stages of its
own. The same work reported to both is shown twice.

## Opting in

`chief track skill`, in the loop's repository, puts the instructions for Claude Code in
`.claude/skills/loop-status/SKILL.md`, and the script beside it as `scripts/roadmap-tracker.mjs` when it is not
there yet. The skill is chief's, like the script: running the command again replaces it. Commit both. Any other
harness, or a workflow script, runs the same commands: they need Node 18 and Git, and neither chief nor a tracker.

## Commands

`chief track run <command>`, or `node scripts/roadmap-tracker.mjs run <command>`:

| Command | Does |
|---|---|
| `start <lane> --title … --stages "id: Title; id: Title" [--summary …] [--project …]` | Begin a run. Refused while the lane has one that has not ended |
| `stage <lane> <stage> <status> [--title …] [--cap N] [--summary …]` | Move a stage, or add one. `not-started` · `queued` · `blocked` · `running` · `judging` · `paused` · `passed` · `capped` · `failed` · `skipped` |
| `round <lane> <stage> <status> [--score N] [--bar N] [--blockers N] [--majors N] [--note …] [--phase …]` | Begin a round (`queued` · `running` · `builder-complete` · `judging`), or give it its verdict (`passed` · `failed` · `void` · `capped`). A verdict with no round open is a round of its own, whose start is unknown |
| `evidence <lane> <file\|address> [--title …] [--caption …] [--stage …] [--kind …] [--file …] [--public yes]` | Attach something to look at, and [its hash](#evidence) |
| `report <lane> [--status active\|paused\|blocked] [--summary …] [--active-seconds N]` | Say how the run stands |
| `ask <lane> <question> --question … --options "id: Label; id: Label" [--title …] [--stage …]` | Put a question to the operator. The stage it holds up is `blocked` |
| `answer <lane> <question> <option>` | Record what the operator said |
| `finish <lane> <complete\|incomplete\|cancelled> [--summary …] [--active-seconds N]` | End the run. `complete` is refused while a stage or a question is open. The others withdraw an open question, for the next run to ask again |

In Claude Code each command records which session reports, by itself; `--session none` leaves it out. Any other
harness gives both `--session <id>`, its own id for the session, and `--harness`: `codex`, `opencode`, `chief`,
`devin`, `amp` or `other`. A command that is refused exits 2 and changes nothing.

## Evidence

`run evidence web shots/after.png --stage map --title "The new map"` attaches a file to the run, and to the stage's last
round when `--stage` names one. The record holds its SHA-256, kind, media type and time.

- **A file** is copied to `.github/loop-runs/<run>/`, beside the record, so Git carries both. It may have 5 MB. A hidden
  file such as `.env`, one in a hidden folder, or one with the name of a key such as `id_rsa` or `server.pem`, is refused. The first file brings a `.gitignore` and a
  `.gitattributes` for `.github/loop-runs/`, so that Git takes a log your repository ignores elsewhere and changes no
  line ending. When Git ignores the file where it lies, the command says that this copy is carried. A file that holds a
  private key, or a token of GitHub, AWS, Slack or Anthropic, is refused too; no other secret is recognised. To put back a copy that was lost, attach the same file again. A later round
  may have the same file as an earlier one. If Git would still ignore the file, the command says so.
- **An address** (`https`, `s3`, `gs`, `az`, `r2`, `b2`) is for what is too large for Git and lies in your own storage.
  Only the address is recorded. `--file <local copy>` adds the hash of what you uploaded. An address that holds a
  password or a signature is refused, for the record is as public as the repository. Any other `?…` or `#…` needs
  `--public yes`, your word that anyone may have it. The observatory shows an address as a link and loads nothing from it.

`--kind` is `report`, `log`, `document`, `image`, `video`, `artifact`, `commit`, `test` or `link`, and follows from the file's name when it
is left out. Look through a log for secrets before you attach it.

Chief uploads and fetches nothing. When it reads a run it hashes the files beside the record again, and the observatory says of each
whether it is as recorded, changed since, or gone. What lies at an address, or is over 64 MB, is not checked. The observatory opens a
file only if it is named in the record and lies in the record's own folder; an HTML page is shown as its text.

## When the session stops

A session that hits a usage limit cannot report it, and its loop goes on saying `active`. `chief track hooks` adds
five [Claude Code hooks](https://code.claude.com/docs/en/hooks) to the repository's `.claude/settings.json`, for you
to commit. Other settings stay as they are. They call the repository's own copy of the script:

| When | Then |
|---|---|
| The session's turn fails, at a usage limit for one (`StopFailure`) | The loop is `paused`, with the reason |
| The session ends (`SessionEnd`) | The same |
| The turn is over, nothing runs in the background, and no wakeup or schedule will start another (`Stop`) | The same |
| A subagent starts and is done (`SubagentStart`, `SubagentStop`) | It is recorded with the run, and with the stage and round that were open when it was sent. With several open, only with the run, and when the session has several runs, not at all |

This holds for a run's file and for a loop in the [README tracker](readme-tracker.md) alike, and only for a loop that this
session was the last to report, by what the record says once it is pulled. It finds the loop in any worktree of the
repository, wherever the session stands, and in the main checkout once that worktree is merged and removed. It does not
look in another repository or clone.

The loop's next report makes it `active` again. In the tracker a `round` or `set` from the same session is one too; with
several loops, for the loop's own item. A session that takes the loop over says so with `loop` first, and an answer you
give in a terminal is not a report of the loop. When a hook cannot tell whether a session
will go on, it says nothing: a session that has ever asked something outside itself to start it again, a scheduled task or
a watched pull request for one, is not taken for halted at the end of a turn. It never stops or starts a session, and never fails one.

What a hook writes is in the working copy until somebody commits it: a session that has ended does not. The next one commits it before it pulls. On the same
machine Chief reads it all the same, where that working copy [is named](#reading-them). A session that was killed says nothing. One that you interrupted is not taken for halted: you are there, and it mostly goes on. Where another
`Stop` hook keeps a session going, the loop reads `paused` until its next report.
Which session reported last is kept in the repository's Git directory (`roadmap-loops-….json`), and is not committed.

## What stays unknown

The writer records what it is told and when. Time at work (`runtime.activeSeconds`) is `null` until the loop
says it, and approximate then. Time paused is always `null`: a session that dies says nothing about when. A session's
status is `unknown`, because only its harness knows whether it still runs. A round left open when the run ends is
`unknown` too.

Without the hooks, a run whose loop died still reads `active` in the file. The observatory shows when it last reported, and the next
session in that lane goes on with the run or ends it.

A run has one writer. Where two branches wrote the same run all the same, and Git reports a conflict in its file,
keep the copy of the session that goes on with it: `git checkout --ours` or `--theirs`, then `git add`.

## Reading them

Name the files in the collector's configuration, narrowly. That is the switch: without it Chief reads none of
those in a repository.

```json
{"private": {"root": "~/Development/private", "loopRuns": [
  "~/Development/*/.github/loop-runs/*.json",
  "~/Development/*/.claude/worktrees/*/.github/loop-runs/*.json"
]}}
```

The second pattern is for loops that work in Claude Code's worktrees. Chief reads working copies and fetches nothing: a
run on another machine or branch appears once a checkout that is named here holds it.

`private.root` has to be a folder that exists. A file that is not a valid record is named on the Sources page, with the reason. Two checkouts of one repository
hold the same runs, and of each run the copy written last counts. The portfolio board lists the runs that have not
ended, and one that was given up as `incomplete` until its lane begins another.

To check a file by hand:

```sh
python3 collectors/gauntlet/validate_observation.py path/to/.github/loop-runs/web-20261225t074413z.json
```
