# Native observation adapters

> **Status:** Current · **Updated:** 2026-12-28 · **Owner:** chief

Chief observes native coding tools without owning their execution loop. The adapters in
`collectors/observers/` only run read commands or read local state files, some of them undocumented
(the operator allowed that on 2026-12-24, strictly read-only). They do not
launch, resume, stop, queue, merge or edit an agent session.

Every adapter implements `collect(now) -> ObservationBatch`. Its records use the in-process
`chief.observation/1` projection. This projection is an ingestion boundary for chiefd, not a
replacement for the versioned public contracts in `packages/contracts/`.

| Adapter | Authority it reads | What it can claim |
|---|---|---|
| Claude Code | `claude agents --json --all` | Native session inventory and the status Claude reports at collection time. It gives no last activity, so that comes from the transcript |
| Claude Code files | `sessions/*.json` and `projects/*/*.jsonl` under `~/.claude` | Which sessions have a running process here, when each last wrote, its branch, and its loop: how often a timer has woken it, the next one, schedules and cloud timers. A repeating job is read in this machine's time zone |
| Codex | `state_*.sqlite`, `goals_*.sqlite`, `sessions/**/rollout-*.jsonl` and `session_index.jsonl` under `$CODEX_HOME` | Session identity, branch, model, how the last turn went, and its goal. A turn a usage limit or another error stopped is `failed` |
| OpenCode | `opencode.db` under `~/.local/share/opencode` | Session identity, parent session, model, cost, and how the last message went. It does not tell a finished `opencode run` from a session waiting for its next prompt, so both are `waiting` |
| Chief legacy | `$CHIEF_RUNS/*.run` and `*.events.jsonl` | Registry process liveness plus Chief's native event history |
| Tracker files | `state.json`, `ledger.json`, `RUNNING.md` under configured roots | Declared JSON state and file freshness |
| Git | `git log`, `status` and `worktree list --porcelain` | Repository/worktree topology, branch and dirty-file facts |

## What an undocumented file can prove

- **Nothing is written.** A database is opened as immutable when it is at rest and through its owner's
  shared memory when it is live. One left behind by a killed owner is read from a temporary copy.
- **A turn marked as running may be dead.** Codex, OpenCode and Claude Code all leave the mark behind when
  they are killed. An open turn counts as `active` only while something was written in the last 15 minutes;
  after that the session is `unknown`, and `livenessReason` says why. Only Claude Code records its process, so
  only there can a death on this machine be proven at once, and the session is `gone`. Claude removes that record when it next starts, and the
  15 minutes hold for that session too.
- **A timer counts for the session that holds it now.** `/clear` hands a session's schedules to a new
  transcript and `/exit` stops them, and Claude writes both down.
  `/branch` takes them along and `--fork-session` takes only the jobs of a session that is over. A durable job is read from the project's
  `.claude/scheduled_tasks.json`, because any session there may run it. One that another session cancelled or changed
  is cancelled or changed for the session that set it. A job in a session that nobody can show to
  be running is listed as Claude last left it, and is overdue once its time has passed. A finished Codex
  helper thread is over, like `codex exec`, and names its `parentId`.
- **A Codex branch is the one the thread started on.** Codex does not record a later checkout.
- **A file or database that cannot be read is an issue, not a guess.** The batch turns `degraded`, names it,
  and keeps what the others say. A line of a log this reader does not know is skipped, as most are; when that
  leaves nothing to say how the last turn went, the session is `unknown`.
- **Conversations stay where they are.** Prompts, replies, tool output, goal texts and a loop's prompt are
  never copied into a record. A session's title is, and so is the one-line reason Claude gives for a wakeup. Codex, OpenCode and Claude Code (for a session started in the background) may take a title from the first prompt.
- **Old sessions are counted, not listed:** 30 days for Codex and OpenCode, 14 for Claude Code.

When two adapters know one session, it is one record: the first adapter's status stands unless it is
`unknown`, and the second fills in what is missing. Checked against Claude Code 2.1, Codex 0.180 and
OpenCode 1.19.

## Status and freshness are separate

`status` answers what the source asserts about work: `active`, `waiting`, `paused`, `blocked`,
`complete`, `failed`, `gone`, or `unknown`. Unrecognized native words map to `unknown` rather than
the nearest-looking Chief state.

`freshness.state` answers how old the evidence is: `fresh`, `stale`, or `unknown`. Each record also
carries the source update time, age, threshold and reason. A stale active tracker remains `active`
with stale evidence; it is never silently changed to paused or failed. An old completed session can
be fresh when it came from a live inventory command. Git's last commit and a Markdown file's mtime
never establish process liveness.

An adapter batch is:

- `ok` when its authority was read and every record was understood;
- `degraded` when useful records exist but a capability is absent, rows were malformed, or the
  event history was truncated to the configured bound (sessions older than the window are only counted in a note);
- `unavailable` when its command or source root cannot be read.

An empty successful native inventory is different from an unavailable adapter. Consumers must
show the adapter issue instead of interpreting unavailable as zero active work.

## Collection

Call the module with only the sources the installation has configured:

```sh
python3 -m collectors.observers.collect \
  --claude \
  --claude-home ~/.claude \
  --codex-home ~/.codex \
  --opencode-home ~/.local/share/opencode \
  --chief-runs ~/.chief/runs \
  --tracker-root ~/insimul-loops/trackers \
  --tracker-root ~/vibe-trackers \
  --git-root ~/Development \
  --pretty
```

The result contains each adapter batch plus a flattened `observations` array for ingestion.
`nativeSessions` and `events` are portable projections using `chief.native-session/v1` and
`chief.normalized-event/v1`. A newly discovered session has an empty `links` array until a tracker
or operator manifest correlates it; the adapter never invents a lane or stage. The portfolio collector
adds `extensions.correlation` to each session: its project and branch, from the checkout that holds its
directory, and its loop run when the session's id, or a linked worktree it used while the loop was open,
names exactly one lane; a run that records the session for two lanes itself links both. A branch alone never links one, and neither does the main checkout.
A session that fits two lanes stays unlinked and says how many it fitted. Paths, thresholds
and sources are explicit inputs so tests and private installations do not depend on the developer
account running Chief.

The adapters intentionally avoid terminal scraping and
process-name heuristics. Tracker Markdown is indexed as a document with unknown status; prose is
not treated as a state machine. Chief event details remain human text and are never parsed to infer
new transitions. Why a provider refused a request is a field of its own, `attributes.refusal` on
the event: `transient`, `exhausted` (nothing left to spend) or `credential`, as Chief wrote it, and
null where the event does not say ([event reference](events.md)).
