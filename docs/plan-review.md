# Plan review — the checkpoint between criteria and code

Chief's default loop goes straight from a story's acceptance criteria to a commit.
That is the right shape for most tasklists, and it is why the default here is **off**.
But it means the first human-readable artifact of a large or architectural story is
the diff — and by then the misunderstanding has already been written down a few
hundred times.

**Plan review** is the opt-in checkpoint that fixes that. When a tasklist sets
`"review": "plan"`, each story gets one extra turn *before* any edit: the agent writes
a structured **plan artifact** — the files it will touch, what each change is, and the
checks it will run — and only then implements. The leverage is the point: steering a
ten-line plan is cheap, and it is upstream of every line the plan would have produced.

Everything below is what the engine does today. Enabling it is a one-word,
reviewable diff on the tasklist; nothing changes for a tasklist that does not.

## Enabling it

```jsonc
{
  "branchName": "chief/42-storage-rewrite",
  "review": "plan",          // "plan" | "none" (default "none")
  "userStories": [ … ]
}
```

`$CHIEF_REVIEW` overrides the tasklist for one run (`CHIEF_REVIEW=plan`,
`CHIEF_REVIEW=none`) — the seam a host embedding chief uses. Any value other than
`plan` is off.

## The plan artifact

One file per story, written by the PLAN turn:

```
.chief/state/plans/<story-id>.plan.json
```

`.chief/state/` is the same gitignored, filesystem-resumable state the runtime PRD and
the progress log live in, so the path honours `$CHIEF_STATE_DIR` when a project
relocates it. Inside the driver, that resolves per-worktree — plans are as isolated as
everything else a parallel run touches.

```json
{
  "story": "US-3",
  "summary": "Move the blob index behind a trait so the S3 and local backends stop diverging.",
  "changes": [
    { "path": "src/store/mod.rs",   "action": "modify", "change": "Extract the four index methods into a `BlobIndex` trait; keep the concrete struct as the local impl." },
    { "path": "src/store/s3.rs",    "action": "create", "change": "S3 impl of `BlobIndex`, sharing the retry helper already in `net::retry`." },
    { "path": "src/store/legacy.rs","action": "delete", "change": "Dead since the v2 migration; its one caller moves to the trait." }
  ],
  "verification": [
    { "phase": "build", "command": "cargo build" },
    { "phase": "test",  "command": "cargo test store::" }
  ]
}
```

Required, and checked by the engine:

| field | rule |
|---|---|
| `story` | must equal the id of the story being planned |
| `summary` | non-empty string |
| `changes` | non-empty array; each entry has `path`, `action` (`create`/`modify`/`delete`), and `change`, all non-empty |
| `verification` | non-empty array; each entry has `phase` and `command`, both non-empty |

Extra keys (`risks`, `openQuestions`, `alternatives`) are preserved and shown to a
reviewer. They are the right place for a decision the plan is genuinely unsure about.

## What a PLAN turn is, and what it costs

- It is **one iteration**, taken from the same budget as any other, and it happens
  only for a story whose plan is not already on disk and valid.
- The agent is told to write the artifact and **nothing else** — no edits, no commits,
  no `passes` flips. A completion token emitted on a plan turn is ignored and said out
  loud in the log, because a plan turn cannot finish a tasklist.
- It is **idempotent across restarts**. The decision "plan or implement?" is re-derived
  each iteration from state on disk (the tasklist's `review` field, and whether the
  artifact exists and parses), so a resumed run never re-buys a plan it already has.
  The driver mirrors `plans/` into `.chief/state/snapshots/<name>.plans/` after every
  worker, and restores it when seeding the worktree — so the plan survives the
  worktree being rebuilt, not just the process dying.

## When the plan is malformed

A plan turn that writes no artifact, or one that fails the table above, **stops the
tasklist**. It does not fall through to implementation — that is the single outcome
the whole checkpoint exists to prevent.

| surface | value |
|---|---|
| `agent.sh` exit code | `4` |
| `<name>.status` | `PLAN-INVALID <passing>/<total>` |
| scheduler state | `failed` (branch **and** worktree kept for re-engagement) |
| `chief ps` / `monitor` phase | `plan-invalid` |
| headless `outcome` | `plan-invalid` |
| events | `story.plan-invalid` (story scope) then `tasklist.plan-invalid` (tasklist scope) |

It is deliberately **not** retried, by either the loop or the scheduler's
retry-on-failure budget. The three statuses that are retried (`VERIFY-FAILED`,
`MERGE-CONFLICT`, `REBASE-CONFLICT`) are transient-shaped. A plan that would not form
is usually a story whose criteria the agent could not turn into a file list — another
attempt spends a turn to reach the same wall, and buries the one signal worth reading.
Fix the story text (or the plan) and re-run; the branch is exactly where it was.

A successful plan turn is the mirror image: phase `plan-ready`, a `story.plan-ready`
event, the stall counter reset, and the next iteration implements it.

## Related

- [tasklist-schema.md](tasklist-schema.md) — the rest of the tasklist fields
- [events.md](events.md) — the `story.plan-*` / `tasklist.plan-invalid` contract
- [monitoring.md](monitoring.md) — the phase vocabulary `chief ps` renders
