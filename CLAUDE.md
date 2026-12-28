# CLAUDE.md — chief (observatory for agentic development, and its tasklist runner)

Chief is the **development-operations monorepo**, and it is **observer-first**: it shows what native
coding harnesses (Claude Code, Codex, OpenCode, Devin…) are running, paused, blocked, deciding and
proving, by reading each one's own state **read-only**
([decision](docs/decisions/native-harness-observer-first.md)). Two halves, one repository:

- **The observatory**: `collectors/` read sources into the `packages/contracts` records, `services/chiefd`
  serves them, `apps/` display them. An adapter never writes to a harness, never starts, stops or steers a
  session, and reports an unknown as unknown rather than inferring it.
- **The runner**: a dependency-free Bash engine (`bin/chief` + `engine/*.sh`) that drives an agent through
  **implement → verify → commit → merge**, one user story at a time, with git-worktree-isolated
  parallelism. It is a supported **compatibility** path; nothing in the observatory may become its
  dependency. Chief is **self-hosting**: tasklists live in `tasks/chief/*.json`.

The plan is `ROADMAP.md`; the item-by-item tracker is the README section rendered from
`.github/roadmap/roadmap.json`, and a long-running loop follows `.github/roadmap/LOOP.md`. The inter-repo
picture is in `../CLAUDE.md`; the tasklist schema and the parallel-safety model are in `docs/`.

## What belongs here

- The **engine** (`engine/driver.sh` scheduler+worker, `engine/agent.sh` one iteration,
  `engine/monitor.sh` run registry, `engine/lib.sh` shared helpers, `engine/live.sh` per-tasklist
  liveliness records, `engine/events.sh` the NDJSON event stream, `engine/reap.sh` orphan reaping,
  `engine/ledger.sh` the recorded descendant tree that reaping's fourth key reads)
  and the **CLI** (`bin/chief`), including the roadmap → tasklists generator
  (`engine/gen.sh`, `chief gen` — input contract in `docs/reference/roadmap-input.md`).
- The hermetic **test suite** (`test/*.sh`), the `chief init` **templates** (`templates/`), and the
  **docs** (`docs/`).
- Reusable development-operations applications under `apps/` (`view` must stay read-only and link nothing else of
  Chief's: `apps/view/tests/isolation.rs`), portable schemas under `packages/`,
  read-only source adapters under `collectors/`, and the local API under `services/`. The generated
  workspace snapshot is private local data and never committed.

## What does NOT belong here

- Product or ecosystem logic. Chief observes and runs other repos' work; it doesn't implement it.
- Contract definitions — those live in `../koine`. Chief only needs to read a tasklist's schema.
- Workspace-specific strategy, private repository metadata, transcripts, screenshots, or commercial
  findings. Those are configured data sources, not monorepo source.

## Your task (per runner iteration)

This section is for an agent chief launched on a tasklist. A roadmap loop follows
`.github/roadmap/LOOP.md` instead; the gates below bind both.

1. Read the target **tasklist** JSON in `tasks/chief/` and the worktree's `progress.txt` / prior
   notes for established patterns.
2. Check out the tasklist's **`branchName`** (`chief/NN-slug`) from `$CHIEF_BASE_BRANCH` (usually
   `main`) — the engine does this for you inside the worktree.
3. Pick the **highest-priority `userStory` where `passes:false`**. Implement **exactly one**.
4. Run the **gate for the area you touched** (see the table) and make it green — locally, before
   committing. A red tree compounds across fresh-context iterations.
5. Commit `feat: [US-x] - <Story Title>`, body ending with your harness's own `Co-Authored-By:`
   trailer.
6. Flip that story's **`passes:true`** and append a short note to `progress.txt` (what you did +
   any reusable pattern; update the nearest `CLAUDE.md` if the pattern is durable).
7. **Stop condition:** when every `userStory` has `passes:true`, emit `<promise>COMPLETE</promise>`.
   Never emit it with commit-free work — the engine's EMPTY-NO-WORK guard will reject it anyway.

## Quality gates

`.chief/verify.sh` runs the matching subset automatically at merge — it's path-scoped, so you only
pay for what you changed. A tasklist may override it with its own `"verify":[...]` array.

Run the FULL gate as **`chief verify`**, never as a bare `.chief/verify.sh`: chief runs the same
hook again at the end of the turn and again at merge, and only `chief verify` records the verdict
those two reads are served from. It records for HEAD's tree only, so commit first, then verify.

| Area | Gate |
|---|---|
| Shell engine (`bin/chief`, `engine/*.sh`, `install.sh`, `test/*.sh`) | `bash -n` clean + `shellcheck -S error` clean; behavioral core `test/{smoke,ratelimit,noworkguard}.sh` green |
| Engine version discipline | editing `bin/`/`engine/`/`install.sh` **must** bump `VERSION` (`test/version-bump.sh`) |
| Docs vs engine (`README.md`, `ROADMAP.md`, `VERSION`, `bin/chief`, `tasks/chief/completed/`) | README's **and** ROADMAP's bold `**vX.Y.Z**` == `VERSION`; README's command table covers every `bin/chief` subcommand; ROADMAP names every merged tasklist stem in `completed/`, and its bold `**N tasklists merged**` equals the records there (`test/doc-sync.sh`). The roadmap half was added by `114` because `86` gated the README and stopped there — and the roadmap is the file that then rotted, to `v0.8.0` beside a `VERSION` of `0.8.94` with 21 merged bands invisible, while the gated README stayed correct to the patch. **Retiring a tasklist is now a roadmap edit**: a record in `completed/` that `ROADMAP.md` never names fails CI. |
| Tasklists (`tasks/chief/*.json`) | valid JSON (`jq -e .`); `branchName == chief/NN-slug`; `mergedToMain:false` until merged; no acceptance criterion naming another repo unless `crossRepo` declares it (`chief lint`) |
| Collectors, services, contracts and apps (`collectors/`, `services/`, `packages/`, `apps/`) | `test/python-suites.sh`: every tracked `test_*.py` directory (discovered, never listed; a zero-test suite fails), `node --check` on every app script, and the example configuration collected into a valid snapshot |
| chief-view and forge (`apps/view`, `apps/forge`) | `cargo clippy --all-targets -- -D warnings` and `cargo test` in `apps/view/net` and `apps/view`; `test/view.sh` (installing it); `test/forge.sh`. The page's tests are in `test/python-suites.sh` |

Notes: the behavioral tests install chief from **`git rev-parse HEAD`**, not from your working
tree — an uncommitted `engine/` edit is invisible to them. Commit first, then run the test, then
`--amend`; or source `engine/reap.sh` (etc.) straight from the worktree to smoke-test before
committing. `test/version-bump.sh` reads history the same way — it diffs the last commit touching
`VERSION` against HEAD, so an *uncommitted* bump still fails it, and any follow-up commit touching
`engine/`/`bin/`/`scripts/`/`install.sh` (a ratchet-clearing refactor counts) re-stales `VERSION`.
Bump `VERSION` and README's bold `**vX.Y.Z**` together — bumping one alone just trades a
version-bump block for a `doc-sync` one. `shellcheck` is enforced in CI (`.github/workflows/ci.yml`) and skipped locally if absent —
install it for parity. The behavioral subset is hermetic (a scripted fake `claude` on `PATH`, temp
prefixes — it never touches your real `~/.chief`); set `CHIEF_VERIFY_TESTS=0` to skip it while
iterating. `monitor.sh` is intentionally out of the auto-gate (timing-sensitive under parallel load)
but stays in CI and the full suite.

## Stack

- **Runner:** Bash 3.2+ (engine + tests) and JSON tasklists. Tooling: `git`, `jq`, `shellcheck`.
- **Observatory:** Python 3, standard library only (collectors, chiefd) · static HTML/JS/CSS with no build
  step (`apps/portfolio`) · Tauri/Rust (`apps/desktop`). Tooling: `python3`, `node`.

## Layout

```
apps/
  portfolio/         #   the observatory web app: static HTML/JS/CSS over chiefd's API or a snapshot;
                     #   demo/ makes an invented, full workspace to look at and to test against
  desktop/           #   Tauri tray shell; bundles chiefd as a sidecar
collectors/
  observers/         #   one read-only adapter per source (chief · claude · codex · git · tracker), each
                     #   returning records plus an explicit ok/degraded/unavailable status
  portfolio/         #   merges projects, roadmaps, runs and observations into one snapshot;
                     #   tracker_sites.py reads loop pages, correlate.py joins sessions to loops
  gauntlet/          #   validate_observation.py gates the observed chief.* records,
                     #   validate_tracker.py the README tracker's state, and format.py
services/chiefd/     # local API, SSE updates, SQLite history
packages/contracts/  # the chief.*/v1 JSON Schemas and their fixtures
scripts/             # repo checks and generators; roadmap-tracker.mjs is the ORIGINAL other repos vendor
.github/roadmap/     # the tracker's state, rendered bars, shots, and LOOP.md
bin/chief            # CLI: init · gen <roadmap.json> · lint · run [-p N] [-n] [--no-merge] [--merge-batch[=N]] [--headless] [--parked] [names…] · list · status [--blocked] [--all] [--json] [--enforce-order] · ps · monitor · logs · events · usage · models · reap · quality · verify · cigate · track · retire · offer [--parked] · approve · decide · pause · resume · version · update
                     #   (2026-09-04: the seven arms this line had never grown — events · usage ·
                     #   quality · cigate · retire · approve · decide. test/doc-sync.sh gates the
                     #   README's command table against this dispatch and nothing gates THIS line,
                     #   which is exactly why it was the one that rotted)
engine/
  driver.sh          #   scheduler + per-tasklist worker: worktree → agent loop → rebase → verify → merge
  agent.sh           #   one agent iteration (implement a single story)
  monitor.sh         #   active-run registry view  (chief ps / chief monitor). `once` renders and
                     #   returns; `watch` LOOPS, and a looping viewer must not outlive the terminal
                     #   that asked for it — it checks its tty and its parent once per tick and exits
                     #   when either is gone. bin/chief EXECs into it, and the tick is bash's own
                     #   `read` timeout, so one view is ONE process instead of wrapper + watcher + a
                     #   forked `sleep` per second
  lib.sh             #   shared helpers: run_verify / verify_branch, locks, state I/O
  paths.sh           #   host-wide state paths (prefix · runs · repos · worktree root), resolved
                     #   in one place — container-safe when $HOME is unset/read-only
  gitenv.sh          #   the git a CONTAINER hands us: safe.directory for a repo owned by another
                     #   uid ($CHIEF_GIT_SAFE_DIRECTORY), a committer identity when git can't find one
  decision.sh        #   the DECISION tasklist and its verdict, both halves in one file because
                     #   106 shipped only one of them: `chief decide` WROTE `.verdict` and the
                     #   driver's halt parked unconditionally, so recording a verdict left the
                     #   tasklist exactly where it was plus a field nothing read. is_decision_tasklist ·
                     #   decision_verdict_file/json (where the durable record lives and what shape
                     #   it is) · decision_stories_id (the BINDING — a projection over
                     #   {id,title,acceptanceCriteria}, so a verdict recorded against one brief
                     #   cannot authorise its re-worded successor, exactly as review.sh binds a
                     #   plan approval) · decision_verdict_set (the reader) · decision_stop (the
                     #   halt, and the one thing that lifts it). The record is `.chief/state/
                     #   decisions/<name>.json` and NOT the tasklist JSON — see the durable-state
                     #   invariant below for the two ways that loses a verdict
  crossrepo.sh       #   resolving a "<repo>:<stem>" REFERENCE to another repo's tasklist — the
                     #   lookup every cross-repo dependsOn has always used, lifted out of the
                     #   driver so the AUTHORING-time gates run the same one. Chief reads exactly
                     #   one file across the boundary (the merged completed/<stem>.json) and never
                     #   schedules, branches or merges in another repo. Every helper a hot loop
                     #   calls comes as a SET-A-GLOBAL / PRINT-IT pair (dep_record_set /
                     #   dep_record): `$(f)` is a FORK, and a portfolio report resolving one edge
                     #   per tasklist pays it thousands of times. The completed/ INDEX — one jq
                     #   per directory behind is_recorded_done instead of one per edge — is
                     #   opt-in for the reason it is not the default: a one-shot READER may cache
                     #   the merge verdict, the SCHEDULER may not, because a run asks the same
                     #   question over hours during which records are appearing
  counterpart.sh     #   the MARKER LINK: a tasklist that is a placeholder for work owned and built
                     #   in ANOTHER repo declares the tasklist that will complete it —
                     #   "downstreamCounterpart": ["agora:75-..."], the forward half of the
                     #   hand-authored supersededBy. A FIELD, because prose is not checkable: a
                     #   counterpart named only in the description is invisible and the gate SAYS
                     #   so rather than reporting clean. `chief lint` resolves each declaration
                     #   through crossrepo.sh, so a pointer to nothing fails instead of reading as
                     #   checked. Then it FOLLOWS the link: a counterpart carrying mergedToMain
                     #   while its marker is still live is REPORTED — marker, counterpart, merge
                     #   sha — and nothing else is. In flight, filed-without-mergedToMain, and an
                     #   already-superseded marker are all silent; a repo not checked out here
                     #   degrades to one unresolvable line and the rest of the scan still runs.
                     #   It REPORTS — `chief lint` and `chief list` both exit 0 on a finding and a
                     #   run still schedules the marker — and it runs in `chief list` because that
                     #   is where the backlog is READ; a check only answering on demand caught
                     #   none of koine's five. The block names the retirement ORDERING in the same
                     #   breath (repoint dependents FIRST, then stamp supersededBy and file),
                     #   because a filed marker carries no mergedToMain and blocks its dependents
                     #   forever on a record that can never be stamped
  claims.sh          #   the DOCUMENT CLAIM: counterpart.sh one register up. A TASKLIST can name
                     #   the tasklist that completes it; nothing let a DOCUMENT name the
                     #   downstream tree it asserts something about, and the obligation runs
                     #   the wrong way to fix itself — agora has no reason to know koine wrote
                     #   a gate against agora's tree. Measured: koine's kcs-encoding-gate doc
                     #   said three tests had no encoding; agora encoded all three 49 MINUTES
                     #   later, and koine carried the claim into two authored tasklists a week
                     #   on. So `.chief/claims.json` declares {document, claim, repo, path} and
                     #   the repo half goes through crossrepo.sh's `resolve_repo` — the same
                     #   lookup dependsOn and downstreamCounterpart use, because a second
                     #   resolver drifting from the first IS the bug class. The vocabulary is
                     #   TWO predicates over a path (`present` · `absent`) and stays that small
                     #   on purpose: a claim that cannot be reduced to a predicate stays prose
                     #   and stays INVISIBLE, exactly as an undeclared counterpart does
  criteria.sh        #   the SCOPE rule on acceptance criteria: a criterion naming ANOTHER repo
                     #   (argos:82 · argos/tasks/… · ../pinakes/…) cannot be met from this
                     #   worktree — warns in `chief gen`, fails `chief lint`, and stops a run as
                     #   UNSATISFIABLE before the first agent turn unless "crossRepo" declares it
  admit.sh           #   MID-RUN ADMISSION: the only way a LIVE run's work set may widen
                     #   (`chief offer`). A run's set was frozen at launch, so work authored
                     #   while it ran could only be added by KILLING the run — an operator did
                     #   exactly that on 2026-09-16, discarding an in-flight agent turn, because
                     #   driver.lock refuses a second driver. THE RULES ARE THE FEATURE: a
                     #   tasklist may join only if it would have been legal AT LAUNCH (exists ·
                     #   not parked · not already in the run · not already merged · passes the
                     #   same `chief lint` · deps satisfiable by something merged or something in
                     #   the WIDENED run), and everything else is refused with the reason.
                     #   CHECKED TWICE, and both askings call ONE function: at the keyboard so
                     #   the operator hears no immediately, and again at admission because the
                     #   gap between them is a gap in which the tasklist can be parked, edited or
                     #   merged by a sibling run. MERGED IS ASKED BEFORE EXISTS, or every
                     #   already-merged name refuses as "no such tasklist" — a merged tasklist
                     #   has no live JSON left, it IS the completed/ record. The window OPENS
                     #   when the scheduler enters its loop and SHUTS when it leaves: outside it
                     #   there is no set to widen, only an outcome being computed, and a request
                     #   arriving then is refused with that reason rather than half-joining a
                     #   finished run. A request is addressed to ONE run by pid, so one made of a
                     #   run that has since ended is dropped and REPORTED — absorbing it would be
                     #   the silent auto-scan this refuses to be. Not a second driver, not a
                     #   watcher, not a reordering, and never a raised ceiling.
                     #   docs/reference/mid-run-admission.md
  deps.sh            #   DEPENDENCY RESOLUTION, extracted from driver.sh so there is exactly ONE
                     #   answer to "is this tasklist's dependsOn satisfied": deps_of · dep_record ·
                     #   is_recorded_done · the cross-repo <repo>:<stem> resolution. Functions over
                     #   four globals the CALLER owns ($REPO/$TASKS_REL/$SRC/$COMPLETED — deps_scope
                     #   sets them per repo); it establishes no environment of its own. driver.sh
                     #   sources it to decide what to LAUNCH, status.sh to decide what to REPORT
  status.sh          #   `chief status` — what is LEFT and what can START NOW. The scheduler's gate
                     #   run in REPORT mode: remaining (live/parked), runnable vs blocked, completed
                     #   counted separately as history. Runnable means what it means to the driver,
                     #   because it IS deps.sh — a private copy would drift and then name work as
                     #   startable that a run would refuse to start. Degrades on malformed input into
                     #   a `problems` section rather than aborting, and always exits 0.
                     #   SCOPE is resolved WITHOUT load_project (whose hard exit is right for `run`
                     #   and wrong for a report): inside a repo -> that repo; above several -> a
                     #   depth-limited WALK of the tree, unioned with the registry entries under it;
                     #   --all -> the registry. A repo is one whose ROOT the walk finds, so a nested
                     #   tasks/chief (examples/minimal) is never a second backlog; walk and registry
                     #   are reconciled by RESOLVED ABSOLUTE PATH so a symlink or trailing slash
                     #   cannot mint a phantom; worktrees, ignore-listed subtrees ($CHIEF_PREFIX/
                     #   ignore) and stale registry entries are REPORTED, never silently dropped —
                     #   a repo missing from a total reads exactly like a repo with no work.
                     #   CATEGORIES are REPORTED, never adopted: `category` is an OPAQUE
                     #   string chief holds no vocabulary for. A project declares its own
                     #   ordering (CHIEF_CATEGORIES in .chief/config, READ AS A LINE — a
                     #   portfolio report must not SOURCE N repos' bash); without one rows
                     #   order by count and no ordering is claimed. Plain status always
                     #   exits 0 — only the opt-in --enforce-order can fail, and only on
                     #   the project's OWN declared rule. TWO RENDERS, ONE SCAN: --json
                     #   emits the whole report as one document on stdout with every note
                     #   on stderr (`chief events`' discipline), serializing the same
                     #   accumulators rather than re-counting. --blocked also aggregates
                     #   by EDGE — holds / releases / cascade, three numbers kept apart,
                     #   ranked highest first — because "82 blocked" is a number and
                     #   "these merges release 82" is a plan. Reads one jq per DIRECTORY,
                     #   not per record: 1,040 records went 2,576 forks and 23s -> 32 and
                     #   2s (test/status-perf.sh asserts the FORK count as well as the
                     #   clock, and is out of the merge gate like monitor.sh because only
                     #   the clock half is load-sensitive). A PARK carries a REASON on the
                     #   same terms: "parked":true is what the SCHEDULER reads and is
                     #   untouched, "parkedReason" is the string a person needs, and it is
                     #   never mandatory. One reader serves both declarations
                     #   (config_list · reconcile_decls · breakdown_rows), so
                     #   CHIEF_PARK_REASONS behaves exactly as CHIEF_CATEGORIES does —
                     #   including that entries are TOKENS, so a multi-word reason is
                     #   reportable but not declarable. A reason with no flag is a park
                     #   that never happened: it is LIVE, and named in `problems`. And the
                     #   park is reported where it is MET — naming a parked tasklist in
                     #   `chief run` prints its reason and schedules nothing (`--parked`
                     #   runs it anyway; that override used to be the silent default), and
                     #   a bare run in an all-parked repo names the parks rather than
                     #   reporting that everything is complete
  measure.sh         #   the BAR rule on acceptance criteria: a story claiming a checkable bar
                     #   ("green" · "exit 0" · "the baseline to beat is 77 failed") must record the
                     #   value it OBSERVED in `notes`, or it ends `unverified` — not passing, not
                     #   silently ignored. Chief requires the measurement; it never judges it.
                     #   That stop OUTLIVES its run: `$SNAP/<name>.unverified.md` is the
                     #   verify-failed log's twin, and the resume reads it as a THIRD re-engage
                     #   arm — an all-pass branch carrying one is not finished, so the agent is
                     #   engaged with the demoted stories back at passes:false and the report in
                     #   its prompt. Cleared at both merge sites, or a finished tasklist would
                     #   buy a wasted agent turn on every future resume
  research.sh        #   the RESEARCH PHASE contract: the four required sections of the per-tasklist
                     #   research document, its validator, and the sub-agent structured-output prompt.
                     #   Runs ONCE per tasklist before the first story (opt-in: "research":true /
                     #   CHIEF_RESEARCH=1); the document is persisted, human-editable and reused, never
                     #   regenerated. agent.sh dispatches it; a failure is exit 6 -> RESEARCH-FAILED
  mergequeue.sh      #   the OPT-IN batch merge queue: stack N merge-ready branches on the base and
                     #   verify the batch TIP ONCE instead of paying the gate N times. OFF by default
                     #   (`chief run --merge-batch[=N]` / CHIEF_MERGE_BATCH) — the serialized
                     #   rebase -> re-verify -> --no-ff floor stays the correctness guarantee, and a
                     #   batch of one IS that floor. A red tip names no culprit, so it is BISECTED
                     #   (binary search over the stacked prefixes -> confirm the suspect ALONE on the
                     #   base -> blame it VERIFY-FAILED, merge the proven-green prefix, re-form a
                     #   batch from the survivors). A confirming run that DISAGREES with the bisect —
                     #   flaky gate, or a joint failure — abandons it: every branch is restored to
                     #   the sha its worker finished on and re-run serially. Bisect assumes the gate
                     #   is a deterministic function of the tree; CHIEF_MERGE_BATCH_BISECT=0 opts out
  concurrency.sh     #   the HOST-WIDE machine view: a READER over the same run registry `chief ps`
                     #   uses, owning no lock, daemon or second state store. A driver pid is the
                     #   authority for whether a record is live; the tasklist live records then say
                     #   whether that driver is spending an AGENT TURN or running a GATE — two
                     #   budgets, because they cost different things. Sets globals rather than
                     #   printing: every display line here is a `$( )`, and a global written inside
                     #   one is lost, so `render` and the driver's banner sample the load ONCE in
                     #   the parent before anything reads
  budget.sh          #   the DIFF-SIZE BUDGET: how large one STORY's change was allowed to get,
                     #   measured on the branch about to merge. The other half of zones.sh's
                     #   finding — change size is the lever an orchestrator actually controls.
                     #   WARNS by default and blocks only on request, because a rename sweep, a
                     #   codemod and a real refactor are all legitimately big and a gate that
                     #   stops them is a gate that gets turned off
  surface.sh         #   WHAT WITHIN A WATCHED PATH IS LOAD-BEARING — zones.sh's third matcher,
                     #   `surface:<glob>:<ere>`. The defect it repairs is GRANULARITY, not the
                     #   hold: a `path:` glob cannot tell "added a routine consumer under a
                     #   watched path" from "changed the surface that path guards", so every
                     #   hold read as noise and every hold was APPROVED UNREAD — and on
                     #   2026-09-10 every `review` rule in two downstream registries was
                     #   rewritten to `serialize` on one day. So a zone can say what within
                     #   the path it cares about: the rule matches when the branch's DIFF to a
                     #   matching file adds or removes a line matching the ERE. The diff and
                     #   not the file's content, because matching a regex against the file as
                     #   it now stands holds every branch that touched a file which HAPPENS to
                     #   contain a declaration — the file-level rule again, wearing a regex.
                     #   BOTH SIGNS: deleting a declaration is the most consequential edit to
                     #   one. The REGEX REACHES AWK THROUGH ENVIRON, never `-v`, which
                     #   escape-processes its value: `-v re='^[a-z_]+\(\)'` arrives as
                     #   `^[a-z_]+()`, an empty group matching EVERY line, silently restoring
                     #   the coarse rule it replaced. FAILS CLOSED — an unreadable diff (rc 2)
                     #   or an unsourced module (rc 127) falls back to the coarse `path:` half
                     #   rather than to no rule, so the catch-all arm in zones_match is the
                     #   fail-closed one and only an explicit rc 3 skips the rule. Glob
                     #   semantics stay zones.sh's (zones_path_match), never a second copy.
                     #   The old forms keep their meaning exactly and re-arming stays the
                     #   one-word `serialize` -> `review` edit; narrowing is separate and
                     #   opt-in. It targets holds more precisely — it does not judge whether a
                     #   design is right. MEASURED rather than asserted, in both directions:
                     #   scripts/zone-friction.sh replays a before/after registry pair over a
                     #   repo's first-parent merges and reports the holds that SURVIVE the
                     #   narrowing beside the ones RELEASED, using the gate's own zones_match
                     #   (a measurement with its own copy of the rule measures the copy). Over
                     #   this repo's 54 merges, 2026-08-01..09-12: the contended exit-code
                     #   namespace (`surface:engine/driver.sh:^AGENT_RC_`) falls 31 holds ->
                     #   4, and the 4 are exactly the merges that claimed a code; "any
                     #   declaration under engine/" (`^[a-z_][a-z_0-9]*\(\)`) falls 47 -> 43,
                     #   which in a repo whose every tasklist authors engine functions is the
                     #   coarse glob spelled longer. So the ERE must name the CONTENDED
                     #   declaration, not every declaration — and the harness prints that
                     #   verdict itself (a band, not `released > 0`), because a report whose
                     #   conclusion has to be read out of two numbers is the unread hold again
  zones.sh           #   the OVERLAP ZONE REGISTRY, a policy layer ABOVE the merge floor. The floor
                     #   catches TEXTUAL interference (rebase conflict) and staleness (verify
                     #   failure); it says nothing about two branches whose DESIGNS disagree — both
                     #   rebase clean, both verify green, the result is still wrong. No automated
                     #   gate detects that, so a declared domain holds the branch for `chief approve`.
                     #   AND THE HOLD HAS TO BE READABLE, or it is approved unread: zones_emit
                     #   reports EVERY hit a zone matched (zones_path_hits · SURFACE_HITS), one
                     #   TSV line each, because "changed something under engine/" is the same
                     #   sentence for one file and for thirty. The operator's reason rides the
                     #   zone's FIRST line only. Past ZONES_HIT_LIMIT the list is CUT and the cut
                     #   DECLARES itself — how many more, how many in total, and a `set id` over
                     #   the WHOLE match, which is the load-bearing half: zones_digest binds the
                     #   approval to the emitted lines, so binding to what survived truncation
                     #   alone would let a later change rewriting a different ten of the same
                     #   thirty surfaces reuse the old YES (resolution_holds' rule, same reason).
                     #   All four report sites — worker log, request JSON, run summary,
                     #   `chief approve --list` — render that ONE list, which is what keeps them
                     #   from drifting into three and one
  resolution.sh      #   WHAT A CONFLICT RESOLUTION DELETED — the third shape, and the one the
                     #   floor is blind to BY CONSTRUCTION. The floor catches textual
                     #   interference and staleness; it never compares what a rebase REMOVED
                     #   against what landed on the base while the branch was in flight. Measured
                     #   downstream: an 8-day-stale branch conflicted, the resolution kept the
                     #   BRANCH's copy of two whole files, and seven merged tasklists' work went
                     #   with them (registered commands 68 -> 44). Every gate was green because a
                     #   deleted test cannot fail and an undeclared module is not compiled. Chief
                     #   still never resolves a conflict itself — it HANDS OFF, in integrate_base's
                     #   conflict arm and in conflict_report's runbook, and the branch comes back
                     #   ALREADY rebased, so the floor's own rebase takes the "strictly ahead"
                     #   no-op arm and never sees it. Nothing chief kept could answer the question
                     #   afterwards (the base sha at `worktree add` is written nowhere;
                     #   `.integrated-base` is a THROTTLE key inside the worktree run_worker
                     #   deletes; `pre_mb` is read AFTER the agent rebased; the reflog is not
                     #   chief's to rely on), so the (fork, pre-rebase tip) pair is RECORDED at
                     #   each handoff — under $STATE, plus a PIN REF, because after the rebase
                     #   those commits are unreachable and gc's to take. A line is a deletion when
                     #   the post-rebase diff removes it, the pre-rebase diff did NOT, the base has
                     #   it, and the tip no longer does — the fourth clause settles the MOVE edge
                     #   for free. Removals are NET of re-adds: a file whose last line lacked a
                     #   trailing newline has that line rewritten by any append, and counting the
                     #   removal half alone flags it everywhere. The post-resolution-commit edge is
                     #   excluded PRECISELY — a rebase preserves author date/author/subject, so the
                     #   window ends at the newest REPLAYED commit and the story the agent went on
                     #   to implement is out of scope. Binary and renamed paths are UNCHECKED, never
                     #   silently clean. It sees deleted LINES, not broken meaning. The
                     #   finding then HOLDS the merge, through zones_merge_gate and in
                     #   budget.sh's zone shape — one request, one checksum, one
                     #   `chief approve` — with one difference from both of its neighbours:
                     #   a `review` zone and CHIEF_DIFF_BUDGET=block are OPT-IN and this rule
                     #   is ALWAYS ARMED (no zones.conf, all-`serialize`, budget warn/off —
                     #   it holds anyway), because it does not report a preference about
                     #   where review is warranted, it reports that merged work would be
                     #   UNDONE. The binding is over the FLAGGED LINES, which is why the
                     #   truncated list still carries an id of the whole finding: bind to
                     #   what survived truncation and a re-resolution erasing a different
                     #   set of the same size reuses the old YES. zones_clear_record deletes
                     #   the verdict on merge, so zones_stamp_record folds it into
                     #   completed/<name>.json first (who · when · note · the lines it
                     #   covered). Run on EVERY merge, not conditionally: no record is one
                     #   file-existence test, 0 git (~0.8ms); a recorded one is ~1.0s / 61
                     #   git on a 12-file branch, against a merge phase that just paid the
                     #   whole verify gate. It also writes the INSTRUCTION half at both
                     #   handoffs (resolution_keep_base_requirement ·
                     #   resolution_base_side_diff): the note and the runbook SHOW
                     #   `git diff <fork>..<base>` per conflicted file, because the
                     #   base-side work the incident erased was in the same FILES but
                     #   not in the conflicted HUNKS and so was never on screen — a
                     #   rule discovered only as a merge block is a rule nobody was
                     #   told. docs/reference/resolution-deletions.md
  review.sh          #   the HUMAN half of the plan checkpoint (docs/plan-review.md): a person reads
                     #   the plan artifact and only an APPROVED plan reaches implementation. The
                     #   review SURFACE is adopted, not built (plannotator's one-shot approval gate),
                     #   and an approval is bound by checksum to the plan it approved
  terminal.sh        #   A STORY WHOSE CORRECT ANSWER IS `false`. Chief had one notion of done —
                     #   every story passes:true — so a story whose honest measured result is
                     #   NEGATIVE made its tasklist permanently uncompletable. `terminalFalse` is
                     #   the hand-authored declaration that a negative finding IS the deliverable
  repeat.sh          #   the SAFETY NET for terminal.sh's declaration, because the tasklist that
                     #   needs it is exactly the one nobody thought to write it on: a story
                     #   recording the SAME outcome at REPEAT_LIMIT consecutive iteration
                     #   boundaries stops as CANNOT-COMPLETE. Invisible to the stall counter,
                     #   which is the whole reason it is its own module — commits landed on every
                     #   one of those iterations
  retire.sh          #   RETIRING A TASKLIST WHOSE ANSWER WAS NO (`chief retire --negative`), the
                     #   command the 59-iteration incident had nowhere to land: delivered stories
                     #   passed, the remaining one terminated false and carries its measurement.
                     #   REFUSES a tasklist that is merely unfinished, and one live tasklists still
                     #   depend on — a record with no mergedToMain satisfies no dependency edge
  quality.sh         #   DETERMINISTIC code-quality metrics and the RATCHET over them (`chief
                     #   quality`), the merge gate's second axis: verify.sh answers only "did the
                     #   gates exit 0", and the maintainability damage shows up in weeks. Every
                     #   number is awk over text — NO model judgment, and no hidden zeroes
  cigate.sh          #   A GATE THAT DID NOT RUN IS NOT A GATE THAT PASSED (`chief cigate`).
                     #   Measured across this portfolio 2026-08-25: every private repo's CI was
                     #   dead and all three failures were byte-identical billing refusals, not code.
                     #   Three states — RAN AND PASSED · RAN AND FAILED · DID NOT RUN — and the
                     #   third is the one a green-or-red vocabulary cannot say
  preset.sh          #   named run PRESETS: one switch resolving to a full provider · model ·
                     #   endpoint bundle over the EXISTING provider seam, so the dry-run line, ps,
                     #   monitor and the events keep reporting the plain resolved provider·model.
                     #   A preset is NOT a provider, which is why endpoint/credential wiring lives
                     #   here and never in a new dispatch case
  gen.sh             #   ROADMAP → TASKLISTS (`chief gen`): one schema-valid tasks/chief/NN-slug.json
                     #   per roadmap item. The operation an EMBEDDING HOST calls to author tasklists
                     #   programmatically, so its INPUT SHAPE IS A PUBLISHED CONTRACT
                     #   (docs/reference/roadmap-input.md), not an internal detail
  instructions.md    #   the generic agent loop injected into every story turn; plan-instructions.md
                     #   is the same for a PLAN turn. Prose, not code — but templates/agent-context.md
                     #   QUOTES these headings verbatim while explaining them, so a behavioural test
                     #   must never assert on a heading that appears in both
  live.sh            #   per-tasklist liveliness record (iteration · story · phase · last activity), read by ps/monitor
  events.sh          #   append-only NDJSON event stream ($CHIEF_RUNS/<run-id>.events.jsonl) — a projection
                     #   of the transitions above, for embedding hosts to subscribe to
  sweep.sh           #   the DISK half of reaping: what chief CAUSED TO BE BUILT inside a worktree
                     #   goes with the worktree. A TABLE of toolchain artifact dirs (target/ ·
                     #   node_modules/ · .venv/ · build/) — adding a toolchain is a row. Runs
                     #   immediately before every worktree removal, because removal is best-effort
                     #   at every site and a removal that loses is how a finished run strands
                     #   gigabytes. `chief_sweep_candidate ROOT WT PATH` is a PURE function of
                     #   three paths and the whole safety argument: a shared CARGO_TARGET_DIR, a
                     #   symlink, a sibling worktree, a `..` escape are all REFUSED with a stated
                     #   reason, never followed. Bytes reclaimed are reported per worktree and
                     #   totalled in the run summary. `chief_sweep_disk` is the same thing for
                     #   the DEBT already on the fleet — every worktree with no live run behind
                     #   it — and takes the liveness predicate as a FUNCTION NAME, because that
                     #   rule is reap.sh's (registry + process table) while the rm is this
                     #   module's. Liveness AND an idle-age floor, so a run between iterations
                     #   is safe; an unanswerable mtime reads as "leave it alone", never as old.
                     #   CHIEF_SWEEP=0 opts out
  accounts.sh        #   which LISTED account a run starts on ($CHIEF_PREFIX/accounts.list; no list, no
                     #   change). What is known of an account is what chief's own event logs say: which
                     #   one a run was on, and until when a limit shuts it. It never opens an env file
  otlp.sh            #   one run's event log as an OpenTelemetry trace (`chief events --otlp`): a PROJECTION
                     #   of events.sh's stream, printed and never SENT. A turn is a span only when its
                     #   provider gave a duration — a start chief made up would look like a measured one.
                     #   And chief_figures: every run on the host as gauges for Prometheus or OTLP
                     #   (`chief usage --prometheus|--otlp`). The jq both share is CHIEF_SIGNALS_JQ, and
                     #   it runs on jq 1.6, where a variable may not be named after a keyword
  reap.sh            #   find + reap ORPHANED chief processes, in TWO KINDS reported separately
                     #   because they cost different things to end: agent WORK (a process tree with
                     #   no live, registered run behind it) and an abandoned VIEW (a `chief monitor`
                     #   watcher that outlived its terminal). A view matches NONE of the work keys
                     #   — no run marker, no inherited id, a cwd wherever the operator stood — so
                     #   the sweep reported "no orphaned chief processes" with nine of them running.
                     #   It gets its OWN key (chief's `monitor.sh watch` argv, re-parented to PID 1),
                     #   is never narrowed by --scope (it belongs to no run) and never consults the
                     #   registry; a watcher whose parent is still alive is not touched by EITHER
                     #   half, which is also new — the cwd key used to claim one started inside a
                     #   worktree. PID 1 that is not a system init DECLINES rather than guesses.
                     #   Also the PID-NAMESPACE token every pid-keyed record carries, so a shared prefix
                     #   across containers is never read as "that pid is dead". `chief reap` runs the
                     #   DISK pass too (--no-disk / --disk-only / --disk-age), under the same
                     #   foreign-registry refusal — misreading a live run there deletes a build
  ledger.sh          #   KEY 4: the DESCENDANT LEDGER, and the only key that is a RECORD rather
                     #   than a SEARCH. Keys 1-3 ask the process table (cwd · argv · inherited
                     #   $CHIEF_RUN_ID), and the shape key 3 exists for — chdir'd OUT of the
                     #   worktree AND wearing a boring argv — is unanswerable on macOS, where
                     #   SIP accepts `ps -E` and prints no environment. So key 3 is INERT here
                     #   and that shape had no key at all: found in the field 2026-09-11,
                     #   `UnrealEditor-Cmd -unattended` from a downstream tasklist's run, PPID 1, 78
                     #   minutes old, 199% CPU, ignoring SIGTERM. A PPID walk cannot reach it
                     #   either — re-parented to launchd, there is no edge back to chief — so
                     #   the tree is recorded WHILE IT IS STILL CONNECTED: the driver writes
                     #   $CHIEF_RUNS/<pid>.ledger (pid · start time · command per descendant)
                     #   once per scheduler poll, and a still-live pid in a DEAD run's ledger is
                     #   a candidate whatever its cwd, argv and environment now say. PID REUSE
                     #   is the failure to refuse, so an entry whose pid is alive with a
                     #   DIFFERENT start time is reported LEFT ALONE and never signalled — and
                     #   both sides of that comparison go through ONE function
                     #   (chief_ledger_starttime), because a second reader spelling the token
                     #   differently does not degrade, it INVERTS. The bound is the cadence:
                     #   what is spawned, orphaned AND abandoned inside one poll was never
                     #   recorded. EARNED, not inherited — it holds what the driver's own tree
                     #   held, so it needs none of key 3's three gates. The snapshot must not
                     #   record ITSELF: `$(ps …)` is captured to a variable and a `kill -0`
                     #   builtin drops the two processes that took it, or every ledger would
                     #   name them and none could be read as what the run was doing
templates/           # scaffolded into a repo by `chief init` (config · verify.sh · agent-context.md · tasklist.example.json · quality.conf · zones.conf)
tasks/chief/         # THIS repo's own tasklists (self-hosting), ordered by numeric band
  completed/         #   merged tasklists (each stamped mergedToMain)
test/*.sh            # hermetic behavioral suite (fake claude on PATH; needs git + jq)
                     #   lib.sh — SOURCED BY EVERY TEST, folded ONTO the `ROOT=` line itself
                     #   (`ROOT="$(…)"; . "$ROOT/test/lib.sh"`) rather than added beneath
                     #   it, because the quality ratchet's duplication window is SIX
                     #   normalized lines and the suite's copy-pasted preamble (set -e ·
                     #   ROOT · WORK=mktemp · trap · export GIT_AUTHOR…) was already FIVE:
                     #   one inserted line took duplicate_blocks 224 -> 235 against a
                     #   tolerance of 0 and blocked the merge. Folding keeps the line count
                     #   unchanged, and it is the honest shape anyway — the helper needs
                     #   $ROOT, so the two are one statement (doc-claims.sh's `; export
                     #   ROOT` is the same idiom). Adding a SECOND shared preamble line to
                     #   these files will trip the same gate; the way out is to collapse
                     #   the preamble into the helper, not to loosen the tolerance. It
                     #   acts at SOURCE TIME rather than exposing a function a test must
                     #   remember to call: the defect it exists for is a test reading a host
                     #   input NOBODY THOUGHT ABOUT, and an opt-in rule is exactly the rule
                     #   such a test does not opt into. HERMETIC IN STATE IS NOT HERMETIC IN
                     #   THE HOST — the third register of bystander.sh's sentence (nor in
                     #   PROCESSES) and suspectlimit.sh's (nor in ENV). FIVE host inputs
                     #   now, and the FOURTH is the only one that is a WRITE: the per-run
                     #   POINTERS the caller hands us in the environment. `chief verify`
                     #   runs this suite from inside an agent turn, and the driver exports
                     #   that run's own absolute paths into it — 36 CHIEF_* variables, of
                     #   which agent.sh reads five. MEASURED 2026-09-19, from inside this
                     #   repo's run of 128, by aiming each at a canary and running three
                     #   UNMODIFIED tests (ratelimit · provider-unavailable · provider):
                     #   all three PASSED and between them they rewrote the run's live
                     #   record to a one-story fixture's shape (`total:1 · noturn:3/3` —
                     #   the observation 128/US-4 was authored to explain), appended 55
                     #   event lines carrying the REAL runId, repo and tasklist name
                     #   (including an HTTP 401 `the credential is wrong, revoked` that a
                     #   subscriber cannot tell from its own), replaced
                     #   snapshots/128-….json with `{"branchName":"chief/provider"…}` —
                     #   the ONLY per-story record a `repo:<sub>` tasklist has — and RAN
                     #   the iteration hook, a real `driver.sh --integrate-base` against
                     #   the real branch, worktree and repo. It runs the other way too:
                     #   agent.sh SEEDS from $CHIEF_PRD_SNAPSHOT, so two tests sharing one
                     #   inherited snapshot contaminated each other in that measurement.
                     #   A DENYLIST IS THE WRONG SHAPE — this file exists for inputs nobody
                     #   thought about and the driver's export set grows — so EVERY CHIEF_*
                     #   in the environment goes and what stays is NAMED: CHIEF_TEST_* (the
                     #   suite's own namespace) · CHIEF_BYSTANDER_TESTS (scrub it and the
                     #   merge gate's behavioural block runs EMPTY, reporting PASS) ·
                     #   CHIEF_VERIFY_TESTS · the CHIEF_MACHINE_* / CHIEF_LOAD_AVERAGE
                     #   capacity NUMBERS. With one hand-named exception that proves the
                     #   family match is a guess: CHIEF_MACHINE_BUDGET_LOG is not a number,
                     #   it is the live run's hold log, and it was measured surviving.
                     #   Every fixture already
                     #   points $CHIEF_RUNS/$CHIEF_REPOS/$CHIEF_PREFIX at its own temp tree,
                     #   but a fixture run's SCHEDULER read the host's one-minute LOAD
                     #   AVERAGE: measured 2026-09-18 on a host with three other chief runs
                     #   live over 14 cores, suspectlimit.sh took SIX HOURS logging `⏸ machine
                     #   budget hold — machine load: load average 17.04 over 14 core(s)`, and
                     #   the eventual red named a file that had already printed PASS. So
                     #   CHIEF_MACHINE_LOAD_LIMIT resolves to `off` — `off` and not a higher
                     #   number, because a number is a bet about a host that is a 2-core CI
                     #   runner here and a loaded 14-core workstation there. AN EXPLICIT
                     #   REQUEST WINS (`${VAR:-}`), which is what makes it safe to apply to
                     #   every test: the five tests whose SUBJECT is capacity admission pin their
                     #   own inputs, and so may an operator. The two budgets that count
                     #   chief's OWN records are left alone — a fixture's registry is its own
                     #   temp tree, so those hold only against work it launched itself.
                     #   The second host input is the WORKTREE ROOT, resolved
                     #   CHIEF_WORKTREE_ROOT -> $CHIEF_PREFIX/worktrees ->
                     #   $HOME/.chief/worktrees, of which 27 scripts pinned NEITHER end: their
                     #   fixture runs walked the operator's real worktrees in the startup sweep
                     #   (printing a keep-or-reclaim verdict on other repos' live work) and left
                     #   an empty husk per run, one per fresh mktemp repo path, forever — 136
                     #   directories on the incident host, 129 of them husks. lib.sh pins the
                     #   PREFIX and not the worktree root, because the root is the LAST word and
                     #   would overrule the dozen tests that pin the tree themselves a few lines
                     #   later (pause · plan-review · overlap-zones read
                     #   $CHIEF_PREFIX/worktrees/*/<name>; the four reap fixtures BUILD the tree
                     #   the sweep under test walks). And it pins it UNCONDITIONALLY, which is
                     #   the one default here that does not wear `${VAR:-}`: the suite's most
                     #   common caller is `chief verify`, whose driver exports
                     #   CHIEF_PREFIX=~/.chief into every hook, so the silence a `:-` fills is
                     #   never silent and the ambient value IS the defect. An explicit request
                     #   gets a name of its own ($CHIEF_TEST_PREFIX); a test wanting its own
                     #   prefix just assigns one after sourcing, as 70 already do. Nothing is
                     #   created — paths.sh resolves and never mkdirs — so a test that starts no
                     #   driver leaves nothing at all, and the one husk a driver-running test
                     #   does leave is reclaimed by the NEXT test to source lib.sh (pid-keyed
                     #   name, owned by us, not a symlink, pid dead) rather than by a trap, since
                     #   every script replaces the EXIT trap a line or two below.
                     #   The THIRD host input is the one the suite GIVES BACK — its litter
                     #   when it is interrupted, which is the normal end of a long verify.
                     #   lib.sh traps INT · TERM · HUP once, and each handler restores the
                     #   default disposition and calls `exit 128+n`: bash then runs the
                     #   script's OWN EXIT trap, `$?` at its entry is the status `exit` was
                     #   given, and every cleanup keeps doing exactly what it already does.
                     #   One rule instead of three signals × every file — and the
                     #   trap survives their setup for the same reason the exports do, since
                     #   `trap … EXIT` replaces EXIT and nothing else. WHAT IT IS WORTH HAD
                     #   TO BE MEASURED: the obvious premise is FALSE for bash — on 3.2.57
                     #   an untrapped INT/TERM/HUP runs the EXIT trap on its way out, so
                     #   `$WORK` was never what an interrupted run stranded. Two things
                     #   were: lib.sh's own PREFIX ROOT, which no test's EXIT trap has heard
                     #   of (structural, true on every bash), and the STATUS — a
                     #   pid-addressed SIGINT with nothing trapped exits the shell ZERO, so
                     #   all.sh, bystander.sh and verify.sh all read a killed test as a
                     #   PASS. THE BOUND: bash defers a trap handler while a FOREGROUND
                     #   child runs, so a signal sent to a test's pid alone is acted on when
                     #   that child returns; a Ctrl-C and a group kill reach the child too,
                     #   and signalling processes this file did not start is the 2026-08-17
                     #   incident in miniature. AND A CLEANUP MUST BE ABLE TO REACH ITS
                     #   `rm -rf`: sixteen of these scripts clean up under `set -euo
                     #   pipefail`, where an AND-list whose left side fails returns non-zero
                     #   and ENDS THE SHELL inside the handler — `[ -n "$HOLDER_PID" ] &&
                     #   kill …` with the holder not yet started was the one tree that
                     #   survived an interrupted `test/all.sh`. Write `[ -z … ] || …` or end
                     #   it `|| true`; test/signal-cleanup.sh PART D scans for the shape
                     #   host-isolation.sh — lib.sh's guard, through the REAL driver, because
                     #   "the predicate returned 0" and "the run launched with nobody asked"
                     #   are different claims. PART B is why PART A means anything: the load
                     #   rule only defers to the machine while CHIEF has a gate in flight, so
                     #   "no hold in the log" also passes when nothing could ever have held —
                     #   both parts stage the same live gate and the same synthetic load of
                     #   62, and the only difference is lib.sh's one line. The mutation check
                     #   is a CONFIGURATION (CHIEF_MACHINE_LOAD_LIMIT=4 restores the pre-lib.sh
                     #   reading exactly) rather than a neutered copy of the engine. PARTS D/E
                     #   are the WORKTREE ROOT on the same terms — every `>> startup:` line the
                     #   run's sweep printed must name a path inside this test's own temp trees,
                     #   and PART E takes the prefix away (`env -u CHIEF_PREFIX`, $HOME = a
                     #   decoy tree) so the same fixture walks $HOME/.chief/worktrees and the
                     #   check NAMES it. Both halves PLANT a worktree-shaped directory at the
                     #   <root>/<repo>/<wt> depth the sweep's path verdict accepts, because an
                     #   empty root prints a summary and no verdict line, and "nothing fell
                     #   outside" passes loudest on a sweep that judged nothing. The control's
                     #   $HOME is a temp tree of the test's own: a control for "a fixture reads
                     #   the real ~/.chief" may not itself read the real ~/.chief. PARTS F/G/H
                     #   are the fourth input, and F's roster is DERIVED FROM driver.sh rather
                     #   than copied: two parsers, one per shape the driver uses (the agent
                     #   invocation block's `VAR=… agent.sh` prefix, and the five it exports
                     #   outright into run_worker), a floor on the count and five names
                     #   asserted individually, so an anchor that moves FAILS instead of
                     #   quietly narrowing. A hand-kept list is a list that stops naming the
                     #   newest export the day after it lands. G is the consequence — two
                     #   fixtures drive engine/agent.sh the way twenty-six scripts here do,
                     #   with every pointer aimed at a canary laid out as a live run's state
                     #   root — and the SECOND fixture exists because a refusal never reaches
                     #   an iteration boundary and a turn that reports COMPLETE leaves the
                     #   loop ABOVE one, so the snapshot and hook writes are unreachable from
                     #   either alone; it takes TWO turns. H is the mutation control and here
                     #   it has to be a NEUTERED COPY of lib.sh, not PART B's configuration:
                     #   what was added is a rule, not a default, so no value restores the old
                     #   reading. It reproduces all four writes and is asserted BY NAME on the
                     #   two that matter (live record · PRD snapshot), because "something
                     #   moved" is also satisfied by the one write that is merely untidy
                     #   signal-cleanup.sh — the same claim for the third input, and it
                     #   asserts the DIRECTORY rather than the trap: three signals × the
                     #   four EXIT-trap shapes that actually occur here, each victim given
                     #   a $TMPDIR OF ITS OWN so "nothing survived" is counted and not
                     #   estimated on a shared /tmp, and each delivered TO THE GROUP,
                     #   which is what a Ctrl-C is. PART B is the mutation control — the
                     #   same victims against a copy of lib.sh with those three trap lines
                     #   deleted must leave the prefix root behind — and PART C pins the
                     #   deferral bound as a FLOOR on elapsed time, which needs no
                     #   calibration against the host. It also names the FIFTH host
                     #   input, because it was the file the input made lie: a signal
                     #   you cannot RECEIVE. `chief_test_restore_int` re-execs
                     #   through perl for the INT cases, the victim carries its OWN
                     #   deliverability probe so "it exited 0" can never read as
                     #   "the trap did not fire", and an unrestorable SIGINT skips
                     #   those four cases OUT LOUD rather than accusing lib.sh
                     #   bystander.sh — runs the behavioural block with a decoy run from ANOTHER
                     #   install alive, and fails the test that signals it (hermetic in STATE is
                     #   not hermetic in PROCESSES); it IS verify.sh's behavioural block
                     #   monitor-orphan.sh — the abandoned VIEW, both halves against a real
                     #   watcher: it self-exits when its terminal dies, and while it is still
                     #   alive `chief reap` reports it under [view] and never as agent work.
                     #   REPRODUCES first — it neuters watch_should_stop in a copy of the
                     #   engine (not `git show HEAD~N`: CI clones shallow) and asserts THAT
                     #   watcher survives, so the file cannot pass by restating behaviour that
                     #   always worked. In all.sh + CI but NOT the merge gate, like monitor.sh:
                     #   it asserts on refresh intervals and verify runs under parallel load
                     #   verify-cache.sh — the AGENT BOUNDARY's half of the verdict cache
                     #   (_agent_verify_final's verify_cache_try), driving engine/agent.sh
                     #   DIRECTLY against a scratch repo — no driver, one second, and the
                     #   assertion is the number of times the HOOK ITSELF executed, never a
                     #   log line. Its hook lives OUTSIDE the repo (via $CHIEF_VERIFY_HOOK)
                     #   so the `tree.base.hook.subs` key's components can be moved one at a
                     #   time. REPRODUCES first, like monitor-orphan.sh
                     #   doc-claims.sh — engine/claims.sh against the incident it exists
                     #   for: koine's document claiming an agora path is ABSENT, an agora
                     #   tree where it EXISTS, and the assertion that the report names the
                     #   DOCUMENT and the PATH. Half the file is NEGATIVE CONTROL, because
                     #   this checker runs against repos that legitimately drift — a claim
                     #   that still holds prints nothing AND the count sentence proves it
                     #   was read, an unresolvable repo stays a `?`, and "no registry costs
                     #   nothing" is measured as jq INVOCATIONS under a shimmed jq (the
                     #   with-registry probe runs first, or the counter could be dead)
                     #   merge-checkout.sh — the BASE CHECKOUT half of the merge, both
                     #   claims, deterministically: a `git` shim holds a real
                     #   .git/index.lock across `checkout <base>`. Held for ONE attempt,
                     #   work_checkout retries and the tasklist merges (the flake);
                     #   held for every attempt, the tasklist ends CHECKOUT-FAILED with
                     #   no merge commit, no completed/ record and NO retire commit
                     #   stranded on the branch. MUTATION-CHECKED both ways — on the
                     #   unfixed engine both parts report `MERGED @<branch tip>`
                     #   resolution-incident.sh — the INCIDENT through the real driver,
                     #   where resolution-deletions.sh is the module alone: a stale branch,
                     #   a pickup conflict, an agent that keeps the BRANCH's copy of the
                     #   whole file (`git checkout --theirs`, the mechanism and not a
                     #   simulation of its outcome), a GREEN gate — and no merge. Its
                     #   negative controls cost more than its positive one: a branch whose
                     #   own intent is a DELETION, resolved correctly, must merge untouched.
                     #   MUTATION-CHECKED — with resolution_deletions() neutered in a copy
                     #   of the engine the same fixture MERGES and the sibling's line is
                     #   gone from main, so the assertion fails on the detector rather than
                     #   on behaviour that always worked
                     #   reap-escaped.sh — the FIELD shape, built: a descendant that leaves
                     #   the worktree, execs a boring argv, ignores TERM and is re-parented
                     #   to PID 1 when its driver is SIGKILLed with the run file still
                     #   reading `running`. It asks the FOUR keys one at a time and PRINTS
                     #   each answer, so the log records which key saw it on which platform
                     #   instead of inferring either — and it is SKIPPED NOWHERE, a skip
                     #   being how the hole stayed invisible for as long as it did. It
                     #   records its tree by calling the engine's own
                     #   chief_ledger_snapshot, not by hand-writing a file, so it cannot
                     #   pass against a format only the test knows how to produce; a
                     #   sibling that STAYS in the worktree is the positive control, so "the
                     #   escapee was not named" can never read as "the sweep never ran".
                     #   PART B plants the entry the start-time check exists for — alive pid,
                     #   wrong start time — and pins that it is REPORTED and LEFT ALONE
                     #   admission-refusals.sh — mid-run admission's NOs, where
                     #   mid-run-admission.sh has its YES: each refusal as its own
                     #   case (parked · unknown · already in the run · already
                     #   merged · lint · a dependency neither merged nor in the
                     #   widened set · a request arriving once the run stopped
                     #   scheduling), asserted by its REASON and by the QUEUE —
                     #   a name told no at the keyboard that is recorded anyway
                     #   is answered again at the run's next boundary. The window
                     #   case shuts the window while the pid STAYS ALIVE, which
                     #   is the discrimination the timing rule actually makes and
                     #   one a test that killed the driver cannot make. SABOTAGE
                     #   CONTROL in both registers: with admit_check neutered in
                     #   a copy of the engine every refusal is accepted and
                     #   queued, and through the real driver the parked tasklist
                     #   joins and MERGES
                     #   zone-friction.sh — the granularity distinction as an OUTCOME, through
                     #   the real driver, where zone-surface.sh asserts the matcher's own
                     #   output: "the rule did not match" and "the branch merged with nobody
                     #   asked" are different claims and only the second is the feature. One
                     #   registry, one run, two tasklists — the consumer merges unheld, the
                     #   declaration it CALLS is held with both signs of its rename named in
                     #   all four report sites, one approve releases it. REPRODUCES first:
                     #   PART B neuters surface_match in a COPY of the engine (rc 2, the
                     #   engine's own documented fall-back to the coarse rule = the pre-910
                     #   rule) and the same consumer branch is held again. PART C runs the
                     #   measurement over PART A's OWN merges and pins that the repo it
                     #   measured is byte-identical afterwards
docs/                # Diataxis, per the ecosystem documentation standard, and docs/README.md is
                     # the map: A DOCUMENT NOT LINKED THERE DOES NOT EXIST. guides/ (containers ·
                     # headless-invocation · local-inference-preset · monitoring · providers) ·
                     # reference/ (tasklist-schema · roadmap-input · status · verify-hook · events ·
                     # concurrency · cross-repo-dependencies · decision-tasklists · diff-budget ·
                     # overlap-zones · provider-unavailability · account-credentials · usage) ·
                     # explanation/ (drivers-and-safety = the parallel-safety model · dead-code-audit) ·
                     # decisions/ (immutable; superseded by a successor, never edited in place).
                     # research-phase.md and plan-review.md (the two opt-in review checkpoints) sit at
                     # the docs/ ROOT as a declared exception — they are cited by bare path from ~30
                     # places in bin/ and engine/, so moving them is an engine change that would owe a
                     # VERSION bump no engine consumer could act on. The reasoning is written down in
                     # docs/README.md rather than left for a reader to wonder about
.chief/              # created by `chief init`: config · verify.sh · agent-context.md · quality.conf · state/ (gitignored)
VERSION              # engine version — bump on any engine/bin/install change
```

## Conventions & invariants

- **Tasklists:** `tasks/chief/NN-slug.json`, ordered by numeric band. `branchName` is `chief/NN-slug`;
  `dependsOn` names the numbered stem (cross-repo: `repo:stem`); `touches` lists conflict domains the
  parallel scheduler serializes on. A finished tasklist moves to `tasks/chief/completed/` with a
  `mergedToMain` field. **A `completed/` record means it merged — verify the actual code/submodule
  changes, not just the `passes` flags** (a doc-only merge that flipped every flag built nothing).
- **One story per iteration; keep `main` green.** The engine merges with `--no-ff` only after a clean
  rebase + a green `verify.sh`; a non-zero verify leaves the branch as `VERIFY-FAILED` for re-engagement.
- **Durable per-tasklist state lives OUTSIDE the worktree.** `run_worker` does `rm -rf "$wt"` at the
  top of every run, so anything written only under `$wt/.chief/state/` is rebuilt by each resumed run.
  The working shape: the driver owns an absolute path under `$STATE_ROOT`, hands it down as an env var
  (`CHIEF_PAUSE_FILE`, `CHIEF_RESEARCH_FILE`, `CHIEF_PRD_SNAPSHOT`), and `agent.sh` seeds FROM it and
  promotes back TO it the moment the artifact is valid — not at the end of the loop, or a mid-run death
  loses it. **For a `repo:<sub>` tasklist that snapshot IS the per-story record** — its tasklist is in the
  parent and its work branch in the submodule, so neither side commits "2 of 3" and only
  `.chief/state/snapshots/<name>.json` can answer it on a resume (`prd_state_source` in `driver.sh`).
  **Operator-authored state may not live in the tasklist JSON at all**, in either form: uncommitted, the
  reconcile step's `git checkout -- "$TASKS_REL/$name.json"` (the ISOLATION GUARD, which exists to undo an
  agent that reached out of its worktree) silently discards it before any arm reads it; committed on the
  base, it collides at rebase with the branch's own edit to that same file — the pass-flags — and ends the
  tasklist in REBASE-CONFLICT. Gitignored state under `$STATE_ROOT` is invisible to both (`engine/decision.sh`).
  Relatedly, a
  new `agent.sh` exit code needs its `run_worker` arm placed **above** the EMPTY-NO-WORK guard whenever
  that stop can legitimately leave zero commits (as 2, 3, 4, 5 and 6 all can). Exit codes are a
  **contended namespace** across parallel tasklists — grep `AGENT_RC_` in `driver.sh` *and* agent.sh's
  exit-code header before claiming one, and expect to renumber after a rebase.
- **A `docs/…​.md` path in a shell comment is a link the merge gate checks.**
  `scripts/check-doc-links.mjs` scans every *tracked* file (its `BARE_DOC` regex, not just `.md`) and
  `.chief/verify.sh` runs it as a ratchet, so pointing at a doc a later story will write is a new dead
  link that blocks the merge. Reference the module, not the doc that doesn't exist yet.
- **A new `test/*.sh` is a gate only when it is in THREE lists**: `.chief/verify.sh`'s
  `CHIEF_BYSTANDER_TESTS` (the merge gate), `test/all.sh`'s `BASH_SUITE`, and
  `.github/workflows/ci.yml`. Nothing derives one from another. (`test/python-suites.sh` is the
  exception: it gates Python and app changes, so `verify.sh` runs it from a block of its own.) **And adding it to the
  first list does not make it run in THAT BRANCH'S OWN gate**: `chief verify` resolves
  the hook at `$CHIEF_PROJECT` — the project checkout — not inside the worktree, so a
  worktree's edit to `.chief/verify.sh` only takes effect once it has merged. The
  branch that ADDS a test therefore gets a green verdict that never executed it
  (measured on `910`: the branch's list held 69 names, the hook that ran held 68, and
  the new name appears nowhere in the log). Run the new file directly — `bash
  test/<new>.sh` — and say so in the notes; a `chief verify` PASS is not evidence
  about it. Same root cause as the `git rev-parse HEAD` note above, one level up:
  the gate reads the project, not your working tree. Relatedly, a behavioural
  test must not assert on prompt text that a **doc quotes** — `templates/agent-context.md`
  quotes the engine's injected headings verbatim while explaining them, so grepping a
  prompt for one matches even when nothing was injected. Assert on a string only the
  engine emits, plus a marker your own fixture planted.
- **A WALL-CLOCK CEILING IS AN ASSERTION ABOUT THE HOST, and it must be measured
  rather than chosen.** One agent iteration is some hundreds of forks (jq, git, sed),
  and a fork is not free everywhere: ~80ms per `git` and ~28ms per `jq` on a macOS
  host puts a no-wait iteration at ~6s against the ~0.5s it costs in CI. So
  `test/provider-backoff.sh`'s `elapsed < 20` for a 4s wait was not a claim about the
  4s at all — it was the host's own cost plus the wait, and on a slow machine it
  failed while REPORTING that the provider's interval had been ignored, which sends
  the reader into the engine after a defect that is not there. The fix is a CONTROL
  measured in the same run on the same fixture (there, `PROVIDER_BACKOFF=0` — the
  loop with every wait removed), and ceilings expressed as `iterations × that cost +
  what this case may sleep + slack`. It stays discriminating: mutation-checked at
  43s against a 37s ceiling on the slow host, and 32s against 13s on a fast one.
  FLOORS need none of this — overhead only pushes a run further past them. The same
  trap bites an ABSOLUTE instant even harder, and there it is correctness, not slack:
  an `HTTP-date` stamped 5s ahead is already in the PAST by the time an agent startup
  has been paid, so the engine reads it as ABSENT and the case silently tests the
  fallback instead. Lead such a stamp by the measured cost, and clamp what it can
  cost you with the cap.

- **A SIGNAL DISPOSITION IS A HOST INPUT, AND SIGINT IS THE ONE THE MERGE GATE
  TAKES AWAY.** A background command started by a non-interactive shell has SIGINT
  set to `SIG_IGN`; the disposition survives fork AND exec, and bash can neither
  trap nor reset a signal ignored on entry (`engine/driver.sh`'s `STOP_SIGNALS`
  block says so — it is why chief's own teardown is stopped with TERM). The suite's
  most common caller is several frames below a `run_worker … &` subshell, so **every
  test in the behavioural block runs with SIGINT ignored while the same file from a
  terminal runs with it deliverable.** Measured 2026-09-19: `test/signal-cleanup.sh`
  PART A passed standalone and failed inside `chief verify` with `shape 1 signalled
  with SIGINT exited 0, not 130` — the victim never received the signal, slept out
  its nap and exited 0, and the red named the three trap lines in `test/lib.sh` that
  were behaving perfectly. That is the 2026-09-18 false-accusation shape one register
  down. Only a process that resets the disposition ITSELF can undo it, so the repair
  is a re-exec through `perl` (`chief_test_restore_int` in `test/lib.sh`, called by
  `test/signal-cleanup.sh` and `test/teardown.sh` — ONE spelling, because a second
  signal rule does not degrade, it disagrees). It is **opt-in, never applied to all
  tests at source time**: `exec` replaces the process and the reap fixtures assert on
  argv and process identity. And a fixture that stages a signal must carry its own
  DELIVERABILITY probe (`bash -c 'trap "exit 7" INT; kill -INT $$; …'`, run in the
  victim), or "the process exited 0" is indistinguishable from "the trap did not
  fire". `set -m` is **not** a substitute: it covers bash's own async-command rule
  and does nothing about an ignore inherited from above.

- **A LONG-LIVED FIXTURE'S OWN `sleep N` IS A WALL-CLOCK CEILING TOO — on the whole
  block, hidden inside the fixture.** `test/bystander.sh` stands a decoy run up and
  asserts after EVERY test in the behavioural block that it is still breathing. Both
  decoys were a `sleep 3600`, so that assertion silently also said "this block finishes
  within an hour" — and when it does not, the decoy simply EXITS, which `alive` cannot
  tell apart from the kill the whole file exists to catch. Measured 2026-09-18: the
  78-test block on a host at load 27 / 14 cores reached test 34 six hours in, and the
  run failed `test/suspectlimit.sh KILLED the bystander driver` — naming a file that
  had just printed SUSPECTLIMIT PASS and whose fixtures are scoped nowhere near the
  decoy. A false accusation is worse than no test: it blocks a merge and sends the
  reader into an engine that is behaving correctly. A fixture that must outlive an
  UNBOUNDED block is therefore bounded by the PROCESS that started it, never by a
  clock — `while kill -0 "$parent"; do sleep 2; done`, `monitor.sh watch`'s own rule
  one register down — which also cuts the leak a SIGKILLed suite can strand from an
  hour to two seconds. `exec -a` keeps the marker on argv whatever the process goes
  on to run, so process discovery is unaffected by what it waits with.

- **A RED verdict is CACHED, so a flaky gate poisons the merge until it is re-earned.**
  The same block that makes a green verdict free makes a red one STICK: the merge
  phase reuses `<tree>.<base>.<hook>.<subs>` for any status, so one load-induced
  failure leaves `exit 1 RECORDED for tree <sha>` and the merge is refused from the
  record without the gate running again. Re-running **`chief verify`** is the repair —
  it never reads the cache and its fresh verdict REPLACES the record — but only on an
  UNCHANGED tree: commit first, or the verdict is earned for a sha that no longer
  exists. Measured 2026-09-18 on `127`: the 76-test block went red on
  `test/verify-stream.sh` PART E, whose row read `↳ agent-turn for 40m · iter 1 ·
  0s ago` — the clobber that file's own comments name (`backdate_settled` confirms the
  backdate survived, but nothing stops a tick landing between it and the render), seen
  only under the block's parallelism and with two sibling repos' runs on the host. The
  same file standalone was `VERIFY-STREAM OK`, PART E included, at load 14.5/14 cores.
  Before believing such a failure, check whether the branch touches the module at all
  — this one changed neither `agent.sh` nor `live.sh` — and re-run the file ALONE;
  a bystander-block red that names a file your diff never touched is the 2026-09-18
  false-accusation shape one register down.

- **"The gate ran N times" is a RACY assertion, and the verify CACHE is why.**
  `verify_cache_try` (`engine/lib.sh`) serves a merge-phase verify from the verdict the
  AGENT boundary already recorded whenever tree + base + hook are unchanged — which for
  the first branch to reach the merge lock is the normal case, since its rebase is a
  no-op ("strictly ahead of main"). So a parallel test counting gate invocations gets a
  different number depending on who won the lock. The gate was still PAID; it ran in the
  WORKTREE (`_agent_verify_final` → `run_verify "$CHIEF_PROJECT"`) rather than at the
  repo root, so a fixture hook keyed off `$PWD` files it somewhere the assertion never
  reads, and "did not run" is indistinguishable from "ran out of view". Pin the count to
  the reading the branch's own log reports (`verify SKIPPED …` vs a fresh hook run) —
  never widen it to a range, which also passes when the floor was never reached at all
  (`test/merge-batch.sh` PART C; PART A is the same trap, caught earlier).
- **The verdict cache key names every input the GATE READS — four of them.**
  `verify_cache_try`/`verify_cache_record` (`engine/lib.sh`) key on
  `tree.base.hook.subs`, and a record is reused for **any** status: identical tree,
  base, hook and submodule checkout is the same computation, so a RED verdict is
  short-circuited exactly as a green one is (with the gate's own output replayed from
  `<key>.out`). The fourth component exists because chief itself moves it — a project
  worktree never initializes its submodules, so the AGENT BOUNDARY runs the hook with
  a submodule directory that is EMPTY while the MERGE PHASE runs `submodules_sync`
  first and runs the same hook over the same tree against a synced one. Same tree sha,
  different filesystem, different answer (`test/submodule-gitlink.sh`). Generally:
  **anything chief mutates between a record and its reuse belongs in the key**, and
  the tree sha is not a proxy for the filesystem the hook actually tests. The reuse
  rests on the hook being a DETERMINISTIC function of those four inputs, which chief
  cannot check from the outside — both runs are just a status — so
  **`CHIEF_VERIFY_CACHE=0`** is the operator's word for "this gate is flaky": every
  lookup declines, the gate runs, and its fresh verdict REPLACES the record
  (`docs/reference/verify-hook.md`). `chief verify` never reads the cache at all, so
  it remains the way to re-earn ONE verdict without changing a whole run.
- **The driver RE-SEEDS `.chief/state/progress.txt` at run start** — fresh header, plus a
  `⚠️ PRIOR VERIFICATION FAILED` block when the last merge attempt came back red. That
  block is the one thing an all-pass resume may not skip: every story can read
  `passes:true` and the branch still be one the merge gate refused.
  **Both it and `.chief/state/prd.json` are UNTRACKED**, and have been since `629aa0f`
  (2026-09-11) resolved the contradiction of tracking files this repo's own
  `.gitignore:3` (`.chief/state/`) excludes. So the restore this note used to prescribe
  no longer has anything to restore — `git show HEAD:.chief/state/progress.txt` exits
  128, `exists on disk, but not in 'HEAD'` — and appending to the log produces **no
  commit at all**. An iteration whose only output is a progress note is therefore
  commit-free, which is exactly what the EMPTY-NO-WORK guard rejects: a resume that
  only re-earns a verdict has to carry a real change, or it has nothing to report
  COMPLETE with.
- **A backtick in an unquoted heredoc RUNS.** Every usage/help block in the engine is a
  `cat <<EOF` (it interpolates `$VERSION`, `${CHIEF_REAP_GRACE:-5}`, `$CHIEF_WT_ROOT_ALL`), and
  chief's prose is full of `` `chief monitor` ``-style backticks. Unescaped, that is command
  substitution: writing `` `chief monitor` `` into `chief_reap_usage` made `chief reap --help`
  start a watcher and hang forever. `bash -n` is clean on it, no test renders `--help`, and the
  hang looks like a slow scan — escape them `\`` (as `bin/chief`'s own usage already does), and
  check with `awk '/^name\(\)/,/^EOF$/' file | grep -n '[^\\]`'`.
- **`IFS=$'\t' read` COLLAPSES a run of tabs.** Tab is IFS *whitespace*, so consecutive tabs are
  one delimiter and leading ones are stripped — any **empty middle field** (a tasklist with no
  category, one with no dependencies) silently shifts every field after it left. The engine's TSV
  accumulators get away with tabs only because none of their fields is ever empty; a reader whose
  fields can be empty uses **US (`printf '\037'`)**, which is not whitespace, and `read` keeps the
  empties (`engine/status.sh`'s `read_records`). Relatedly, `read -r -d '' V <<EOF` strips leading
  whitespace and *keeps* the final newline: `IFS= read -r -d ''` plus `V="${V%$'\n'}"` before
  comparing against a `$( )` capture.
- **The quality RATCHET is a merge gate, and it reads the WORKING TREE.**
  `bash engine/quality.sh ratchet` answers in seconds what the full `.chief/verify.sh`
  takes ~10 minutes to tell you, and it needs no commit — run it the moment a change
  grows a function or adds a helper. `function_length_max` counts **raw line span**,
  comments and blanks included, so in a codebase commented like this one a well-argued
  addition to a long function is what trips it; the fix is to move the block somewhere
  it belongs (`unmeasured_stop` lives in `engine/measure.sh`, not in the driver arm that
  calls it), never to strip the comments. `single_use_functions` counts helpers with
  exactly one call site, so extracting *and* deduplicating in one pass is the move that
  satisfies both metrics at once.
- **`live_set` DROPS keys it does not know, silently** (`engine/live.sh`, `# ignore
  unknown keys`). Adding a field to the liveliness record is **three** edits, not one:
  `LIVE_FIELDS`, `LIVE_NUMERIC` if it is a number, and the hand-written `local _lv_*`
  list inside `live_set` (explicit so per-field scratch vars stay out of the caller's
  globals — driver.sh and agent.sh both source the file). Miss one and the write looks
  perfectly healthy and lands nothing. Relatedly, `stories()` and `live_prog` in
  `engine/monitor.sh` render the SAME progress number from two different sources; a
  change to one is a change to both, or which reader a caller happens to reach decides
  what the operator sees. And `live_get` is the matching LINE-WISE sed reader
  (`^  "key": value`, one key per line), so a record must only ever be written by
  `live_set`: re-dumping one with a compact JSON writer (`json.dump`, `jq -c`) leaves a
  file that is valid JSON, passes `jq -e .`, and reads back EMPTY for every field — the
  row then renders its no-record fallback and a fixture built that way "proves" a
  defect that is already fixed. Age a staged record with a line-wise `sed` on
  `phase_since`/`heartbeat` (`test/unavailnote.sh`'s `age_rec`).
- **A failed `git checkout <base>` is a merge that SUCCEEDS.** The merge phase ends
  `work_checkout <base>` then `git merge --no-ff <branch>`. If the checkout fails, HEAD
  is still on the BRANCH, and merging a branch into itself prints `Already up to date.`
  and exits **zero** — so an unguarded call site records `MERGED @<branch tip>` and
  `finalize_merged` writes the completed record and the retire commit onto the FEATURE
  BRANCH, while the base never moves and `completed/` stays empty. The branch checkout
  was guarded from the start and the base one was not; that asymmetry is the bug, and
  `work_checkout_or_stop` (driver.sh) is now both. The cause of the failure is the
  SHARED project index: sibling workers mutate it from the reconcile step's isolation
  guard and from `finalize_merged` (both take `idx_lock`), and a checkout that loses
  that race dies `Unable to create '.git/index.lock'` and rc 128 — transiently, which
  is why `work_checkout` now retries (`CHIEF_CHECKOUT_RETRIES`, default 3). An
  `idx_lock` around it would not be enough on its own: git processes chief does not own
  contend for the same file, and holding chief's lock across a rebase and a ten-minute
  verify is not an option. Generally: **any git command whose no-op case exits 0 needs
  its precondition checked, not its own exit status** (`test/merge-checkout.sh`).
- **A backtick cannot START a YAML plain scalar, and `.github/workflows/ci.yml` is
  full of prose.** `` ` `` is a RESERVED indicator in YAML, so `- name: ` followed by
  `` `chief status` agrees with the scheduler `` makes the whole workflow unparseable
  — and GitHub does not report that as a failing job. It reports a run of THE FILE
  (name `.github/workflows/ci.yml` rather than the workflow `ci`) with **zero jobs**,
  which reads exactly like an ordinary red CI. It stood that way from 2026-08-25 to
  2026-09-03 (run `33047688561`, `jobs = []`). Quote any step name that begins with a
  backtick, and check the file after ANY edit with
  `python3 -c "import yaml; yaml.safe_load(open('.github/workflows/ci.yml'))"` —
  ci.yml is the third of the three gate lists and is the only one that **nothing
  local checks**. `bash -n` sees nothing here, exactly as it sees nothing in the
  heredoc case below.
- **`jq -r … | @tsv` ESCAPES BACKSLASHES; `join("\t")` does not.** `@tsv` escapes `\t`,
  `\n`, `\r` and `\\`, so a value round-tripped through a JSON record and back out as TSV
  comes back a DIFFERENT string: an operator's `surface:lib/*.sh:^[a-z_]+\(\)` zone was
  rendered `…^[a-z_]+\\(\\)` — a regex matching a literal backslash — in the run summary
  and `chief approve --list`, the two of a hold's four report sites that read the request
  file back, while the worker log (raw TSV) showed the real one. Copying the zone out of
  `--list` into `zones.conf` therefore produced a rule that cannot fire. Use
  `join("\t")` where the fields carry no tabs by construction, as `zones_request_tsv`
  does. It stayed invisible for as long as it did because no `path:` glob contains a
  backslash — generally, **giving a backslash-free value its first backslash exposes
  every escaping layer it passes through at once**, which is the same bug as the
  `awk -v` trap one layer out.
- **`${VAR:-default}` ENDS ITS DEFAULT AT THE FIRST `}`, so a regex INTERVAL cannot
  live in one.** Every tunable in `engine/agent.sh` is `X="${X:-…}"`, and that held
  for years because no pattern in the file contained `{n,m}`. The first one that did
  (`[^.]{0,24}` in `SUSPECT_LIMIT_PATTERN`) came out as `…[^.]{0,24` with a stray `}`
  pasted onto the END of the whole pattern — bash closed the expansion on the
  interval's own brace. `bash -n` is clean, the assignment reads perfectly, and every
  `grep -E` against it dies `invalid repetition count(s)` on stderr, which a
  `VAR="$( … )" || VAR=""` caller discards: the feature simply never fires and nothing
  says why. Assign in TWO steps instead — `X="${X:-}"` then
  `[ -n "$X" ] || X='<literal>'` — which keeps the env override and performs no
  parameter expansion on the pattern at all. Same family as the `awk -v` and
  backtick-in-a-heredoc traps above: **giving a value its first metacharacter exposes
  every layer it passes through at once.**
- **A jq comment is `#`, never `//`.** `//` is jq's ALTERNATIVE operator, so a line of prose
  after one inside a `jq -n '…'` program parses as an expression and silently replaces the
  field it follows — valid jq, wrong document, and `bash -n` sees nothing. The JSONC in
  `docs/` uses `//` because it is documentation; the programs in `engine/` may not.
- **`LC_ALL=C` any `awk`/`grep` that parses agent-authored prose.** BSD `awk` (macOS) aborts with
  "illegal byte sequence" as soon as `tolower()`/`substr()` meets a multi-byte character in a UTF-8
  locale — and everything the agent writes here is full of em-dashes. Byte semantics cost nothing when
  the tokens being matched are ASCII.
- **Verify is the quality bar** (`docs/reference/verify-hook.md`): exit 0 allows the merge, non-zero blocks it,
  cwd is the repo root with the finished branch checked out, and the hook **must stay executable**.
  `NO_VERIFY=1` skips it (don't); `STRICT_VERIFY=1` blocks on pre-existing issues too.
- **Self-run:** after `chief init`, drive chief on chief from the repo root — `bin/chief run -n` prints
  the schedule (dry run), `bin/chief run` executes sequentially, `-p N` runs N tasklists in parallel
  (worktree-isolated), `--no-merge` completes without merging. `chief ps` / `chief monitor` watch live
  runs across every repo on the host.
