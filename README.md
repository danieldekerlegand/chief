# chief

**chief** is a local observatory for AI-assisted development across projects. It discovers work
owned by Claude Code, Codex, file-based gauntlet trackers, Git worktrees, and legacy Chief runs;
then presents loops, lanes, stages, critic rounds, decisions, evidence, history, and roadmap context
without taking control of those native harnesses.

<!-- roadmap:start -->
<!-- Rendered from .github/roadmap/roadmap.json by scripts/roadmap-tracker.mjs; do not edit by hand. -->
## chief — roadmap and loop tracker

chief started as a Ralph-loop tasklist runner and is now an observer-first observatory: contracts, collectors, chiefd and a portfolio app. The direction from here: make chief the easy way to follow many long-running gauntlet loops across repos, machines, harnesses (Claude Code, Codex, Antigravity, Devin, OpenCode) and companies — by owning the README tracker this page is drawn with, reading each harness's own state read-only, and using Git and GitHub as the transport and the second display.

**64 of 80 items done** — 2 todo · 2 in-progress · 1 decision owed · 8 blocked · 3 parked · 64 done. *Updated 2026-12-28 06:23.*

<img src=".github/roadmap/overall.svg" width="640" alt="64 of 80 items done">

*One segment per item: green done · striped blue in progress · purple in review · amber decision owed · red blocked · light grey parked · grey not started.*

### Where things stand

| Loop lane | Status | Working on | Round | Harness · machine | Updated | Latest |
|---|---|---|---|---|---|---|
| Backlog and observatory UI | ⏸ paused | `chief-cloud-fold-in` · accepted | 2 | claude-code · claude.ai cloud session | 2026-12-28 06:23 | Chief Cloud's features and open work are in Chief, accepted by the operator. The pull request is open. |

**Waiting on the operator:** `decide-relay` Reaching chief-view from outside: a self-hosted encrypted relay, or the tailnet only

**Recently done:** `chief-cloud-fold-in` (2026-12-28) · `provider-refusal-reason` (2026-12-28) · `view-reads-tracker-v1` (2026-12-28) · `forge-bash5-crash` (2026-12-28) · `account-picking` (2026-12-28)

| Wave | Theme | Focus | Progress |
|---|---|---|---|
| 0 | Shipped | Observer-first: contracts, collectors, chiefd, portfolio | <img src=".github/roadmap/wave-0.svg" width="220" alt="6 of 6"> 6 / 6 |
| 1 | Decisions owed | The rosetta survey's questions and the adapter source policy | <img src=".github/roadmap/wave-1.svg" width="220" alt="6 of 6"> 6 / 6 |
| 2 | Truth and green | Red CI, the Python suites outside the gate, stale records | <img src=".github/roadmap/wave-2.svg" width="220" alt="9 of 12"> 9 / 12 |
| 3 | README trackers as a chief capability | The renderer, contract and portfolio board behind every repo's tracker | <img src=".github/roadmap/wave-3.svg" width="220" alt="7 of 7"> 7 / 7 |
| 4 | Harness adapters | Each harness's own state, read-only, into chief.* records | <img src=".github/roadmap/wave-4.svg" width="220" alt="7 of 10"> 7 / 10 |
| 5 | Loop kit | What a /loop or workflow needs to report itself | <img src=".github/roadmap/wave-5.svg" width="220" alt="4 of 4"> 4 / 4 |
| 6 | GitHub as the second display | Checks, PR comments, issues and Projects | <img src=".github/roadmap/wave-6.svg" width="220" alt="3 of 3"> 3 / 3 |
| 7 | UI gauntlet | The observatory and desktop app, until the judge is wowed | <img src=".github/roadmap/wave-7.svg" width="220" alt="10 of 10"> 10 / 10 |
| 8 | Later | Imports, extraction and upkeep | <img src=".github/roadmap/wave-8.svg" width="220" alt="8 of 12"> 8 / 12 |
| 9 | From Chief Cloud | chief-view, forge and the work still open there | <img src=".github/roadmap/wave-9.svg" width="220" alt="4 of 10"> 4 / 10 |

### Before / after

**`observatory-first-run`** — The first start: a condition to work out, and the next step to run

| Before | After |
|---|---|
| <img src=".github/roadmap/shots/observatory-first-run/20261224T170224-before.jpg" width="400" alt="before"> | <img src=".github/roadmap/shots/observatory-first-run/20261224T170224-after.jpg" width="400" alt="after"> |

**`observatory-ui-wow`** — The first screen, on the same invented workspace

| Before | After |
|---|---|
| <img src=".github/roadmap/shots/observatory-ui-wow/20261224T151521-before.jpg" width="400" alt="before"> | <img src=".github/roadmap/shots/observatory-ui-wow/20261224T151521-after.jpg" width="400" alt="after"> |

<details><summary><b>Every item, by wave</b></summary>

| Wave | Item | What | Status | Category | Comes from |
|---|---|---|---|---|---|
| 0 | `observer-first` | Observer-first ADR: chief observes native harnesses; the runner becomes compatibility | done | unblock | docs/decisions/native-harness-observer-first.md |
| 0 | `contracts-v1` | Ten chief.* contracts (loop-run, lane, stage, round, finding, evidence…) and a validator | done | feature | packages/contracts |
| 0 | `observers` | Observers for Claude agents, Codex index, chief runs, Git and trackers | done | feature | collectors/observers |
| 0 | `portfolio-chiefd` | Portfolio collector, chiefd (SSE, SQLite history) and the observatory app | done | feature | collectors/portfolio, services/chiefd |
| 0 | `portable-observation-doc` | Provider-neutral observation design | done | feature | PR #1 |
| 0 | `readme-tracker-v0` | README tracker v0: roadmap.json → SVG bars and a README section, in ten repos<br>*This page. Seeds wave 3.* | done | feature | scripts/roadmap-tracker.mjs |
| 1 | `decide-option0` | Approve Option 0: per-run chief.loop-run/v1 sidecars, Git as transport, opt-in read-only collection<br>*Operator, 2026-12-25: yes. A loop that opts in writes one chief.loop-run/v1 file per run in its own repository, Git carries it, and chief only reads it, where that is switched on.* | done | unblock | rosetta tracking-source-survey Q1 |
| 1 | `decide-chief-cloud-future` | chief-cloud: a read-only multi-machine sync and hosted view, or archive<br>*Operator, 2026-12-25: keep it, as a read-only view across the operator's machines. Operator, 2026-12-26: its import into this repository is dropped. Operator, 2026-12-28: move its features and open work here after all, and archive it (wave 9).* | done | unblock | rosetta tracking-source-survey Q2 |
| 1 | `decide-option-ab-separate` | Keep Option A/B (moving tracker data or loop management) a separate quiet-time decision<br>*Operator, 2026-12-25: trackers stay where they are and chief reads them. Moving them stays a separate decision.* | done | unblock | rosetta tracking-source-survey Q3 |
| 1 | `decide-active-seconds` | Unmeasured runtime.activeSeconds: change the contract or keep a generic observation<br>*Operator, 2026-12-25: make it optional. A loop that cannot measure its active time writes null, and it is shown as unknown. The contract changes together with the writer (loop-sidecar-kit).* | done | unblock | portable-gauntlet-observation Q2 |
| 1 | `decide-adapter-sources` | Adapter source policy: documented sources only, or best-effort reads of SQLite/undocumented files<br>*Operator, 2026-12-24: adapters may read tools' undocumented local files, SQLite included, strictly read-only.* | done | unblock | native-harness-observer-first ADR |
| 1 | `decide-tracker-contract` | Adopt chief.readme-tracker as a contract (the roadmap.json this page renders)<br>*The operator's launch prompt for this lane asks for the contract by name.* | done | unblock | backlog scan 2026-12-23 |
| 2 | `ci-green-timing-tests` | Fix red CI: activity-line (ubuntu) and verify-stream (macOS) timing tests<br>*CI run 51571319935 is green on Ubuntu and macOS. Each red test was fixed at its cause, with a control showing it still fails when it should.* · rounds 8 → 9 → 9 → 9 | done | fix | CI run 40150582644 |
| 2 | `gate-python-packages` | Run the portfolio/observers/chiefd/gauntlet Python suites in verify.sh and CI<br>*Accepted by the operator on 2026-12-24 after five rounds (8, 7, 8, 9, 8). The last gap, a template the gate did not watch, is fixed.* · rounds 8 → 7 → 8 → 9 → 8 | done | fix | .chief/verify.sh vs CLAUDE.md gate table |
| 2 | `roadmap-truth-refresh` | ROADMAP header, tasklist counts (55 merged, 129 live), the 'CLI-only' thread<br>*Done when: header, counts and the desktop thread match the tree, shipped rows sit under a shipped heading, and doc-sync fails when the merged count drifts.* · rounds 7 → 8 → 9 → 9 | done | fix | ROADMAP.md |
| 2 | `claude-md-refresh` | CLAUDE.md: observer-first framing, co-author line, apps/collectors/services layout<br>*Done when: CLAUDE.md opens with the observer-first boundary, names no pinned model in the commit trailer, and its layout covers apps, collectors, services and packages.* · rounds 7 → 8 → 9 → 9 | done | fix | CLAUDE.md |
| 2 | `update-installed-runner` | Installed runner ~/.chief/src is 0.9.22; the repo is 0.9.42<br>*Only the operator can do this: run chief update on the machine that has the runner.* | blocked | fix | ~/.chief/src/VERSION |
| 2 | `observatory-followups` | loopRuns globs; surface invalid manifests; nav.json href; ADR banners; multi-lens rounds<br>*Done when: each of the five defects ROADMAP.md lists has a fix and a test that fails without it (the ADR banners: a match with the standard's fields).* · rounds 7 → 9 → 9 | done | fix | ROADMAP observatory follow-ups |
| 2 | `prune-stale-branches` | Delete merged wip/phase1-observation-design, docs/console-runs, chief/89<br>*The operator approved it on 2026-12-27, and both were compared with main and hold nothing it lacks. GitHub refused the deletion from the loop's session (403), so the operator deletes them. chief/89 is already gone.* | blocked | fix | git branch -a |
| 2 | `competitor-retriage` | Read sentinel, chipping-orchestrator, zerofactory, Spec Kit, Gastown, and those on Chief Cloud's list<br>*The register is private to rosetta, whose own board already carries this work. Not something to write from here or into a public repository.* | blocked | fix | rosetta COMPETITORS |
| 2 | `reap-proc-noise` | Linux: reap prints '/proc/N/environ: No such process' for every process that exits mid-scan or is a kernel thread<br>*Fixed in 0.9.43; waiting for the critic. Done when: no reap run prints the shell's own redirect error.* · rounds 8 → 9 → 9 | done | fix | found by chief-main; engine/reap.sh chief_pids_env_marked |
| 2 | `zombie-holds-driver-lock` | In a container whose PID 1 reaps late, a killed driver's zombie still answers kill -0, so driver.lock refuses the next run<br>*Fixed in 0.9.43 with a staged zombie in test/container.sh. Done when: a lock held by an unreaped driver is cleared.* · rounds 4 → 9 → 9 | done | fix | found by chief-main; test/dirty-checkout.sh part C, engine/driver.sh driver.lock |
| 2 | `status-json-e2big` | Linux: chief status --json printed nothing once a list passed 128 KiB<br>*Fixed in 0.9.43. Done when: test/status-perf.sh passes on Linux.* · rounds 8 → 9 → 9 | done | fix | found by chief-main |
| 2 | `teardown-local-sampler` | test/teardown.sh PART 1 fails in the Claude cloud container, passes in CI<br>*Done when: the test passes here and in CI with every assertion intact. Its wedged agent now ignores INT itself instead of relying on what it inherited.* · rounds 9 → 9 | done | fix | found by chief-main |
| 3 | `tracker-contract` | packages/contracts/readme-tracker.schema.json, validated like the others<br>*Schema, fixture and validator landed. Done when: this repo's state validates and a malformed one is refused with its path.* · rounds 8 → 9 → 9 | done | feature | decide-tracker-contract |
| 3 | `tracker-renderer-home` | chief owns the renderer; repos vendor it under a byte-identical drift gate<br>*Done when: one original, vendored copies compared byte for byte, drift fails --check.* · rounds 7 → 8 → 8 → 9 → 9 | done | feature | scripts/roadmap-tracker.mjs |
| 3 | `chief-track-cli` | chief track set\|round\|loop\|shot: one CLI for every repo's tracker<br>*Accepted by the operator (5, 8, 7, 8, 9). Every subcommand works from any repo and a refused one changes nothing.* · rounds 5 → 8 → 7 → 8 → 9 | done | feature | backlog scan 2026-12-23 |
| 3 | `tracker-collector` | The portfolio collector reads every repo's .github/roadmap/roadmap.json<br>*Accepted by the operator (9, 8, 8, 9, 8, 9). The snapshot carries every scanned repo's tracker, unreadable ones named, drift reported.* · rounds 9 → 8 → 8 → 9 → 8 → 9 | done | feature | collectors/portfolio/collect.py |
| 3 | `portfolio-board` | A generated cross-repo board (a README like vibe-trackers') with every repo's bars and live loops<br>*Accepted by the operator on 2026-12-25 after seven rounds: 7, 7, 7, 7, 7, 6, 6. The last round's two majors were fixed afterwards and not judged again. Left, documented: two clones count twice, and trackers written as prose are not read.* · rounds 7 → 7 → 7 → 7 → 7 → 6 → 6 | done | feature | ~/vibe-trackers README |
| 3 | `vibe-trackers-adapter` | Project vibe-trackers and cuneiform-loops state into the same board, read-only<br>*Read against the real sites, tested on invented ones. Done when: every open row is on the board once, with its own status, and nothing unknown reads as zero or done.* · rounds 8 → 6 → 9 → 9 | done | feature | rosetta tracking-source-survey |
| 3 | `shots-pipeline` | Before/after screenshots: resize, commit, caption, show on the board<br>*Accepted by the operator (6, 7, 9, 7, 7, 8). One command resizes, stores and captions a before/after pair and shows it on the board. Not checked: sips on a real Mac.* · rounds 6 → 7 → 9 → 7 → 7 → 8 | done | feature | argos .github/ux-progress |
| 4 | `claude-hooks-sidecar` | Claude Code hooks (Stop, SubagentStop) write loop-run sidecars and tracker rows<br>*Accepted by the operator after six rounds: 5, 6, 7, 7, 6, 7. chief track hooks makes Claude Code pause a loop whose session failed, ended or stopped with nothing scheduled. Tested with simulated events only; the live trial is an item of its own.* · rounds 5 → 6 → 7 → 7 → 6 → 7 | done | feature | gap: attribution 'hook' exists, nothing uses it |
| 4 | `claude-transcript-adapter` | Read ~/.claude/projects JSONL and sessions read-only<br>*Accepted by the operator (7, 7, 7, 7, 7, 8). Every recent session is listed with its state, branch and last activity, and no conversation text is copied. Left, documented: once Claude starts again, a session killed mid-turn reads as active for up to 15 minutes. Not checked on macOS.* · rounds 7 → 7 → 7 → 7 → 7 → 8 | done | feature | gap analysis |
| 4 | `claude-loop-schedule` | Observe /loop iterations, wakeups, scheduled tasks and cloud sessions<br>*Accepted by the operator on 2026-12-25 after seven rounds: 7, 6, 6, 5, 6, 6, 6. The last round's two majors were fixed afterwards and not judged again. Left: a branch made inside a fork, and one hour a year when the clocks go back.* · rounds 7 → 6 → 6 → 5 → 6 → 6 → 6 | done | feature | gap analysis |
| 4 | `codex-rollout-adapter` | Codex: read session rollouts and goals for status, turns and liveness<br>*Accepted by the operator (7, 9, 7, 8, 9). Checked against files Codex 0.180 wrote: each thread shows its branch, goal and how its last turn went, and a killed one never reads as running.* · rounds 7 → 9 → 7 → 8 → 9 | done | feature | native-observation-adapters.md |
| 4 | `opencode-adapter` | OpenCode native-session adapter (already in the contract enum)<br>*Built, checked against files OpenCode 1.19 wrote. Done when: each session shows its state from its last message, read without writing to its database.* · rounds 8 → 9 → 9 | done | feature | portable-gauntlet-observation.md |
| 4 | `devin-adapter` | Devin native-session adapter (already in the contract enum)<br>*Devin keeps its sessions in its cloud, so this needs an API key from the operator and a real account to check against.* | blocked | feature | portable-gauntlet-observation.md |
| 4 | `antigravity-adapter` | Add antigravity to the provider enum and read ~/.gemini/antigravity<br>*Needs sample files: Antigravity is a desktop app that cannot run in the loop's container. A look at ~/.gemini/antigravity on the operator's machine would unblock it.* | blocked | feature | gap analysis |
| 4 | `session-correlation` | Correlate native sessions to loop lanes by cwd, worktree, branch and sidecar links<br>*Accepted by the operator on 2026-12-25 after seven rounds: 6, 8, 7, 8, 7, 7, 8, the last without a blocker or a major.* · rounds 6 → 8 → 7 → 8 → 7 → 7 → 8 | done | feature | ADR stable observation model |
| 4 | `gauntlet-scores` | Record critic scores (the 1–10 rubric) as chief.round measurements<br>*Done when: score, target, blockers and majors have fixed names in chief.round/v1, a tracker's critic rounds appear in the snapshot in that shape, and a missing number stays unknown.* · rounds 9 → 9 | done | feature | owner's gauntlet practice |
| 4 | `hooks-live-trial` | Try the Claude Code hooks on a real loop, on the operator's Mac<br>*Needs a live session on the operator's machine: chief track hooks in one repository, commit, let a loop reach the end of a turn, and look at its tracker row.* | blocked | unblock | found by chief-main |
| 5 | `loop-sidecar-kit` | A reusable writer (script + skill) so /loop and workflow scripts emit loop-run/v1<br>*Accepted by the operator after five rounds: 6, 7, 8, 7, 8. A loop writes one status file per run with chief track run, and chief track skill teaches Claude Code to. Known gap: two repositories with the same folder name and the same lane name count as one loop on the board. Not tried on macOS or in a live Claude Code session.* · rounds 6 → 7 → 8 → 7 → 8 | done | feature | portable-gauntlet-observation Phase 2 |
| 5 | `loop-init` | chief loop init: drop LOOP.md, roadmap.json and the renderer into a repo<br>*Accepted by the operator (8, 8, 9, 7, 9). Built as chief track init: one command gives a repo a valid state, the loop brief and the renderer, and a second run replaces nothing.* · rounds 8 → 8 → 9 → 7 → 9 | done | feature | backlog scan 2026-12-23 |
| 5 | `rubric-library` | A rubric library: UI 'wowed' rubric, code-quality rubric, research rubric<br>*Built as .github/roadmap/rubrics, which chief track init copies. Done when: a fresh critic can score a code, UI or research item from one file, with severity defined, and the loop brief hands it out.* · rounds 8 → 8 → 9 → 9 | done | feature | cuneiform-loops RUBRIC.md |
| 5 | `gauntlet-runner-129` | Agent SDK gauntlet runner apps/console-run (US-1…7)<br>*Accepted by the operator (4, 5, 6, 6, 8). Not checked: a paid run, the real CLI's permission matching, the macOS Keychain.* · rounds 4 → 5 → 6 → 6 → 8 | done | feature | tasks/chief/completed/129-chief-console.json |
| 6 | `github-checks` | Publish loop status as GitHub check runs / commit statuses<br>*Accepted by the operator (6, 7, 7, 8, 8). Check runs are live on GitHub. Not checked: a real commit status, a GitHub Enterprise server.* · rounds 6 → 7 → 7 → 8 → 8 | done | feature | gap analysis |
| 6 | `github-pr-comment` | A sticky PR comment with the item's rounds, scores and shots<br>*Accepted by the operator (6, 7, 8, 8, 9). No comment was written on real GitHub yet: this branch has no pull request.* · rounds 6 → 7 → 8 → 8 → 9 | done | feature | gap analysis |
| 6 | `github-issues-projects` | Map tracker items to issues and a Projects board, both ways<br>*Accepted by the operator (4, 6, 7, 8, 8). The first run on real issues or a real board is the operator's: --dry-run first.* · rounds 4 → 6 → 7 → 8 → 8 | done | feature | gap analysis |
| 7 | `observatory-ui-wow` | Observatory redesign: bars, loop drill-down, timelines, shots, until the judge is wowed<br>*Accepted by the operator (6, 6, 7, 6, 6, the lower of two blind judges each time; the old page scored 3). Both majors of the last round are fixed since and not judged again. Left, minor: seven days of rounds crowd, proposed loops and decision options give nothing to copy, Activity has no filter.* · rounds 6 → 6 → 7 → 6 → 6 (target 9) | done | feature | owner request 2026-12-23 |
| 7 | `desktop-native-shell` | Desktop app: a native tray summary, deep links, per-loop notifications instead of an iframe<br>*Accepted by the operator (5, 7, 6, 6, 7, never a blocker). Every major found is fixed. Not checked: anything on a real Mac beyond the build, an installed package opening chief:// links, a real desktop's tray and notifications.* · rounds 5 → 7 → 6 → 6 → 7 (target 9) | done | feature | apps/desktop |
| 7 | `impact-links` | Snapshot: a finding can carry a verdict and link to the project, plan or roadmap item it affects<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 7, 8, 8, 9, 8, never two nines running. The two gaps the last one found are mended and not judged again. Nothing known is open.* · rounds 7 → 8 → 8 → 9 → 8 | done | unblock | owner request 2026-12-24 |
| 7 | `market-overview` | Market overview: every project with its status and what changed around it<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 5, 6, 5, 6, 6. Clearly preferred to the old screen each time, never a 9. The last two big complaints are reworked and not judged again. Still open: search does not put rivals first, and nothing on screen mentions the j and k keys.* · rounds 5 → 6 → 5 → 6 → 6 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `market-project-page` | Project page: competitors with verdicts, claims at risk, implied work, a link to progress<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 7, 6, 7, 6, 6. Clearly preferred to the old page each time, never a 9. The last two complaints are reworked and not judged again. Still open: some rival notes read like working notes.* · rounds 7 → 6 → 7 → 6 → 6 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `market-feed` | Market feed: changes in open-source projects and private companies, filtered by project and verdict<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 6, 6, 7, 6, 6. Clearly preferred to the old list each time, never a 9. The last two complaints are mended and not judged again. Still open: the title does not follow the filters, and the summary pushes the first finding down.* · rounds 6 → 6 → 7 → 6 → 6 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `impact-view` | Impact view: from one finding to the plans and roadmap items it affects, and back<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 7, 8, 7, 8, 7. Clearly preferred to the old page each time, never a 9. The last two complaints are reworked and not judged again. Still open: the text that says a roadmap row came from a finding does not name it until the row is chosen.* · rounds 7 → 8 → 7 → 8 → 7 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `market-desktop` | Desktop: notify on a new threat, open straight to the finding<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 6, 8, 8, 8.5, 8. The last fault is mended and seen working, and not judged again. Still open: a try on a real Mac, where clicking a notification, the menu bar and links are not proven.* · rounds 6 → 8 → 8 → 8.5 → 8 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `market-states-a11y-copy` | Market views: responsive, keyboard, contrast, stale-data states and copy<br>*Accepted by the operator on 2026-12-26, below the target of 9. Five rounds: 5, 4, 7, 8, 7. Clearly preferred to the old version each time, never a 9. The last two gaps are mended and not judged again. Still open: small link areas on a phone, and wide screens stay half empty.* · rounds 5 → 4 → 7 → 8 → 7 (target 9) | done | feature | owner request 2026-12-24 |
| 7 | `observatory-first-run` | A first start says what to do, not that nine sources failed<br>*Accepted by the operator (6, 7, 7, 8, 8, no major left). Left: offer the repositories found in other folders, say what each source would add, and a plainer example.* · rounds 6 → 7 → 7 → 8 → 8 | done | feature | found by chief-main |
| 8 | `rosetta-watch-extract` | Extract rosetta's competitor watch into chief; keep strategy private<br>*Operator, 2026-12-27: rosetta stays private, so none of its code is published here. Chief reads a market record from a private workspace instead.* | parked | replace | ROADMAP monorepo row |
| 8 | `evidence-manifests` | First-class evidence: screenshots, video, logs, hashes, object storage<br>*Accepted by the operator on 2026-12-27, below the target of 9 twice running. Five rounds: 5, 8, 8, 9, 8, with nothing major since the first. The four small gaps the last one found are mended and not judged again. Nothing known is open.* · rounds 5 → 8 → 8 → 9 → 8 | done | feature | ROADMAP monorepo row |
| 8 | `otel-signals` | Run signals for OpenTelemetry and Prometheus<br>*Accepted by the operator on 2026-12-27 after five rounds, the last an 8 with no serious fault. chief usage --prometheus and --otlp print what the runs came to; chief events --otlp prints one run as a trace. Not in the figures, and said on the page: a turn stopped midway, and some turns of a provider that prints no usage.* · rounds 7 → 7 → 7 → 9 → 8 → 6 → 7 → 8 → 8 → 8 | done | feature | ROADMAP monorepo row |
| 8 | `provider-breadth` | Keep the provider roster and model lists current | in-progress | feature | ROADMAP |
| 8 | `bash32-upkeep` | Hold the bash-3.2 and shellcheck bar | in-progress | fix | ROADMAP |
| 8 | `conflict-predictor` | Conflict-predictor binding behind touches | parked | feature | ROADMAP open threads |
| 8 | `gen-dependency-check` | chief gen -n accepts circular and unknown dependencies and exits 0<br>*Accepted by the operator (8, 8, 8, 8, 9; nothing major in any). Left: a circle through a tasklist staged in --out is not seen. Not checked: bash 3.2 by hand.* · rounds 8 → 8 → 8 → 8 → 9 | done | fix | found by chief-main |
| 8 | `cigate-run-window` | chief cigate looks at the last 100 runs of every workflow, so a busy one can hide the gate's own run<br>*Done: 6, 8, 8, 9, 9. However busy a repository is, each workflow is reported by its own run, and no answer reads as unknown. Left, documented: after a workflow's file is renamed, the old file's runs answer for it until its first run.* · rounds 6 → 8 → 8 → 9 → 9 | done | fix | found by chief-main |
| 8 | `tracker-merge-conflicts` | Two branches that both report to the tracker always conflict: on its updated line, the README section and the bars<br>*Done when: after a merge, rebase or cherry-pick that conflicts in the tracker, one command (chief track merge, or the vendored renderer's merge) settles it: what each side added or changed is kept, item by item, a loop's newest report wins, rounds and shots of both stay, the README section and the bars are drawn anew, and the settled files are staged. Where both sides say something different of the same thing nothing is written and each such place is named, and --take decides them. Conflicts elsewhere, in the README too, are left to the person. The other commands name it when they meet a conflict. Tested, documented, and in the loop brief. Accepted by the operator on 2026-12-25 after five rounds: 6, 7, 7, 7, 8, the last without a blocker or a major. Its minors were fixed afterwards and not judged again. Left: where both sides put items in a new order, that of ours counts, and two shots of one item in the same second share a file name.* · rounds 6 → 7 → 7 → 7 → 8 | done | fix | found by chief-main |
| 8 | `chiefd-host-check` | The local service answers only to its own address<br>*Done when: chiefd refuses a request whose Host header is not an address it was started on, so a web page elsewhere cannot read the workspace by pointing its own name at this machine; reaching it through a container or a tunnel still works, with one documented setting.* · rounds 8 → 9 → 9 | done | fix | found by chief-main |
| 8 | `worktree-failed-event` | A tasklist whose worktree cannot be made says so in the event stream<br>*Done when: each place where the driver writes WORKTREE-FAILED also emits a tasklist event with state failed, documented in the catalogue and tested; until then such a tasklist looks unfinished to anyone who follows the stream.* · rounds 8 → 9 → 9 | done | fix | found by chief-main |
| 8 | `account-picking` | Pick the account for a run by itself, from the accounts listed on this machine<br>*Accepted by the operator on 2026-12-28 after six rounds, the last an 8 with no serious fault. With ~/.chief/accounts.list, chief run starts on the first account of its provider that is not at its limit; without the list nothing changes.* · rounds 7 → 7 → 8 → 8 → 7 → 8 | done | feature | operator, 2026-12-27 |
| 9 | `chief-cloud-fold-in` | Move chief-view and forge into Chief, with their tests and documents<br>*Accepted by the operator on 2026-12-28.* · rounds 6 | done | feature | operator, 2026-12-28 |
| 9 | `provider-refusal-reason` | chief-view says why a provider refused a run: nothing left to spend, or a bad key<br>*Accepted by the operator on 2026-12-28.* | done | feature | Chief Cloud |
| 9 | `view-reads-tracker-v1` | chief-view reads the tracker format Chief writes now<br>*Accepted by the operator on 2026-12-28.* | done | fix | found while moving |
| 9 | `forge-bash5-crash` | forge stops in phase 1 on current Bash, and finds no tests in a Rust project<br>*Accepted by the operator on 2026-12-28.* | done | fix | Chief Cloud |
| 9 | `view-page-polish` | chief-view: small wording and density points the judges left | todo | fix | Chief Cloud |
| 9 | `view-live-trial` | Try chief-view on a real tailnet, a Mac and a small ARM machine<br>*Needs the operator's machines: docs/guides/chief-view.md says how.* | blocked | feature | Chief Cloud |
| 9 | `decide-relay` | Reaching chief-view from outside: a self-hosted encrypted relay, or the tailnet only | decision | feature | Chief Cloud |
| 9 | `forge-experiment` | Measure whether forge pays off: the four steps E1 to E4<br>*Makes paid calls to many models, so it needs the operator's go-ahead. The steps are in docs/explanation/forge.md.* | parked | feature | Chief Cloud |
| 9 | `archive-chief-cloud` | Archive the Chief Cloud repository<br>*Waits for this move to be on main. Then the operator archives it in the repository's settings on GitHub.* | blocked | unblock | operator, 2026-12-28 |
| 9 | `refused-400-credit` | A refusal that says the credit balance is too low, sent as a plain 400, counts as nothing left to spend | todo | fix | found while moving |

</details>

*Loops: update `.github/roadmap/roadmap.json` with `node scripts/roadmap-tracker.mjs set|round|loop …`, re-render, and commit the state, the SVGs and this README together. `--check` fails when this section is stale.*
<!-- roadmap:end -->


Chief also retains its autonomous **tasklist runner** for compatible workflows. Existing users can
still ask Chief to drive a provider through implement → verify → commit → merge. That runner is a
supported execution path rather than the default architecture for native gauntlet loops.

Independent tasklists run **concurrently, each in an isolated git worktree**, gated
by a dependency + conflict-domain scheduler, with a **serialized rebase → verify →
merge floor** so parallel agents can never silently corrupt the base branch. A
host-wide **monitor** (`chief ps` / `chief monitor`) shows every active run across
all your repos — which repo, which tasklists, and how far along each one is.

Runs on stock **bash 3.2+ · git · jq** (`node` optional). No build step, no daemon,
no root. State lives on the filesystem, so an interrupted run just resumes.

The Bash runner remains dependency-free. The observatory applications, contracts, collectors, and
local service are optional packages around it.

### Observatory quickstart

`apps/portfolio` provides a read-only view across many repositories: roadmap completion, current
iteration signals, competitor findings, research ideas, agent programmes, and multimedia evidence.
It collects repository-owned truth and configurable private sources instead of becoming a second
project manager.

```sh
cp collectors/portfolio/portfolio.example.json collectors/portfolio/portfolio.json
npm run portfolio:test
npm run portfolio:collect
npm run chiefd
```

The example indexes `~/Development`, existing private Rosetta records, and `~/vibe-trackers`.
Local configuration and generated snapshots are ignored by Git.

Native source discovery is read-only:

```sh
npm run observe -- --claude --codex-home ~/.codex --chief-runs ~/.chief/runs \
  --tracker-root ~/insimul-loops/trackers --git-root ~/Development --pretty
```

`apps/desktop` packages the same dashboard as a Tauri 2 macOS/Linux menu-bar application. It starts
the bundled `chiefd` sidecar, can launch at login, reports status in its tray menu, and emits local
notifications for notable transitions. `apps/view` is a read-only web page of the loops on all your machines
([set it up](docs/guides/chief-view.md)), and `apps/forge` runs each phase of a change on its own model
([how](docs/explanation/forge.md)). See [`services/chiefd/README.md`](services/chiefd/README.md)
and [`packages/contracts/README.md`](packages/contracts/README.md).

> Named for Chief Wiggum — Ralph's dad. It's a parallel, self-installing evolution
> of the original [Ralph](https://github.com/snarktank/ralph) loop.

---

## Contents

- [Install & update](#install--update)
- [Quickstart](#quickstart)
- [Monitoring runs](#monitoring-runs)
- [Concepts](#concepts)
- [How it fits together](#how-it-fits-together)
- [Concurrency & the safety floor](#concurrency--the-safety-floor)
- [Resuming interrupted runs](#resuming-interrupted-runs)
- [Working in the repo while a run is in flight](#working-in-the-repo-while-a-run-is-in-flight)
- [Command reference](#command-reference)
- [Docs](#docs)
- [Development](#development)
- [Status](#status)

---

## Install & update

```sh
curl -fsSL https://raw.githubusercontent.com/danieldekerlegand/chief/main/install.sh | sh
# clones the engine to ~/.chief/src and links `chief` into ~/.local/bin
export PATH="$HOME/.local/bin:$PATH"   # if it isn't already on PATH
```

The installer is idempotent — re-run it any time to update. Or from an installed
copy:

```sh
chief update                       # fast-forwards the installed checkout in place
CHIEF_VERSION=v0.4.1 chief update  # pin a specific tag/branch
```

Installer environment overrides: `CHIEF_REPO`, `CHIEF_VERSION` (branch/tag),
`CHIEF_PREFIX` (default `~/.chief`), `CHIEF_BINDIR` (default `~/.local/bin`).

**Dependencies:** `git` and `jq` are required; `node` is used opportunistically
(there's a `jq` fallback for everything). `claude` (Claude Code), `devin`,
`opencode`, `amp`, or `codex` provides the actual agent.

## Quickstart

This quickstart covers the legacy tasklist runner.

```sh
cd your-repo
chief init                     # scaffolds .chief/ + tasks/chief/ (+ gitignores runtime state)
# 1. edit .chief/config           — tool, base branch, path overrides
# 2. edit .chief/verify.sh        — your build/test/lint; exit 0 = allow the merge
# 3. edit .chief/agent-context.md — your project's quality checks + conventions
# 4. write tasklists in tasks/chief/*.json   (see docs/reference/tasklist-schema.md)

chief list                     # live tasklists + how many stories pass (use --all for completed)
chief run -n -p 3              # DRY RUN — print the schedule waves, spawn nothing
chief run                      # sequential (one tasklist at a time, still worktree-isolated)
chief run -p 3                 # up to 3 tasklists at once
chief run --devin --model opus  # use Devin with a model override
chief run --provider opencode --model opencode/glm-4.7-free
```

Claude Code remains the default provider. Use `--provider claude|devin|opencode|amp|codex`
(or the `--claude`, `--devin`, `--opencode`, `--amp`, and `--codex` shortcuts) and optionally
`--model MODEL`; the same settings can be persisted as `CHIEF_PROVIDER` and
`CHIEF_MODEL` in `.chief/config`. Amp has no model selector — it picks its own
model — so `--model` is refused for it rather than silently ignored
([`docs/guides/providers.md`](docs/guides/providers.md#model-overrides)). The older `CHIEF_TOOL`/`--tool` setting remains
accepted for compatibility with existing projects.

`chief init` is safe to re-run: it keeps any `.chief/` files you've already edited.

## Monitoring runs

Every real run registers in a host-wide registry (`~/.chief/runs/`), so you can
watch progress across **all** your repos from any terminal:

```sh
chief ps                 # one-shot table of active runs
chief ps --all           # active runs plus every non-done tasklist here
chief monitor            # the same view, refreshing in place (Ctrl-C to exit)
chief monitor --all      # refreshing view with every non-done tasklist here
chief monitor 5          # refresh every 5s (default 2s)
```

```text
CHIEF · 2 active run(s) · 2026-07-15 14:03:11

my-api  (pid 12345 · -p3 · claude · 12m · →main)
  /Users/me/dev/my-api
   ● auth                   running   2/4     chief/auth
       ↳ US-2 done: added refresh-token rotation
   ✓ billing                done      5/5     chief/billing
   ○ web                    pending   0/3     chief/web

web  (pid 12346 · -p2 · claude · 3m · →main)
  /Users/me/dev/web
   ● nav-redesign           running   1/3     chief/nav-redesign
```

Each tasklist shows its **state** (running / done / failed / blocked / pending),
**stories passing/total**, and **branch**; running ones also show the latest note
the agent logged. Run files are cleaned up when a driver exits and pruned on sight
if its process died. See [`docs/guides/monitoring.md`](docs/guides/monitoring.md).

**The runner remains CLI-only.** `chief ps` /
`chief monitor` / `chief logs` are the monitoring surface, and the registry they
read is plain files anything else may read too. A desktop **GUI** (and any
cross-host, multi-machine view) belongs to the monorepo's application layer,
which builds over that data — the runner itself stays daemon-free and
GUI-free by design. The reasoning is written down in
[`docs/decisions/desktop-gui-decision.md`](docs/decisions/desktop-gui-decision.md).

## Concepts

- **Tasklist** — one JSON file in `tasks/chief/<name>.json`: an ordered list of
  `userStories`, each with `acceptanceCriteria` (the contract for "done"), plus
  optional scheduler fields. `<name>` is its id, used for the branch and deps. It's
  a coherent unit of work carried to completion by a chain of fresh agent turns.
- **Story loop** — for each story the agent does exactly one thing: implement it,
  verify it, commit it, flip `passes: true`. A fresh agent instance runs the next
  story, so each turn is self-contained and cheap to retry.
- **Worktree isolation** — every tasklist (even at `-p 1`) runs in its own git
  worktree with its own HEAD/index and its own gitignored `.chief/state/`. Agent
  loops never share a working tree, so they can't corrupt each other.
- **The merge floor** — a finished branch is rebased onto the latest base and
  re-verified before a **serialized**, one-at-a-time merge. Only clean, green
  branches land on the base branch.
- **verify.sh** — your project's quality gate. `chief` calls it to decide whether a
  rebased branch may merge (exit 0 = allow). This is where your real build/test/lint
  lives — see [`docs/reference/verify-hook.md`](docs/reference/verify-hook.md).

## How it fits together

- **Engine** (`~/.chief/src/engine/`, project-agnostic) — the driver/scheduler, the
  per-tasklist agent loop, worktree isolation, the safe merge floor, and the
  monitor. You don't edit this; `chief update` upgrades it.
- **Project config** (`<repo>/.chief/`) — the only project-specific pieces:
  - `config` — tool, base branch, path overrides (sourced as bash).
  - `verify.sh` — the hook the engine calls to verify a branch before merge.
  - `agent-context.md` — your project's checks + conventions, appended to the
    agent's generic loop instructions each turn.
- **Tasklists** (`tasks/chief/*.json`) — `userStories` + `acceptanceCriteria`, plus
  scheduler fields (`dependsOn`, `touches`, `warmup`, `parked`). Completed tasklists
  are recorded in `tasks/chief/completed/<name>.json` (all `passes:true` +
  `mergedToMain: <sha>`) and the source file is retired, so a re-run skips them.
- **Runtime state** (`<repo>/.chief/state/`, gitignored) — worktrees, per-tasklist
  status/logs, and snapshots. Safe to delete between runs.

## Concurrency & the safety floor

`-p N` sets max tasklists running at once within this run. A pending tasklist launches only when
**all three** hold: fewer than `N` are running, every `dependsOn` entry is already
merged, and none of its `touches` conflict-domains overlaps a currently-running
tasklist. It is additionally clamped by the host-wide machine budget, which defaults
to the detected physical core count and is shared by all registered runs. A run says
`machine budget hold` while waiting for a turn from another repo. Set
`CHIEF_MACHINE_BUDGET=0` to opt out; that choice is recorded in the run registry and
`machine-budget.log`.

- **dependsOn** = *ordering* — B needs A merged first.
- **touches** = *conflict domains* — A and B edit the same area, so don't co-run
  them (an optimization to avoid wasted rebase churn).

The real correctness guarantee isn't the tags — it's the **merge floor**. Before
merging, each branch is rebased onto the latest base and re-verified:

- file overlap two "disjoint" tasklists actually had → surfaces as a **rebase
  conflict** (caught; the branch is left for a human), and
- semantic staleness (B built on a base A later changed) → surfaces as a **verify
  failure** (caught).

Interference degrades to a caught failure and a wasted rebase — **never a silent
bad merge**. There's no AI auto-conflict-resolution: conflicts stop that tasklist.
Over-tagging `touches` only costs parallelism; under-tagging only costs a rebase.
Use `chief run -n` to preview the schedule waves before a real run. Full detail in
[`docs/explanation/drivers-and-safety.md`](docs/explanation/drivers-and-safety.md).

## Resuming interrupted runs

A run stopped partway — Ctrl-C, token/quota exhaustion, lost connectivity, a crash
— is safe to just re-run. On the next `chief run`:

- an existing `chief/<name>` branch is **reused**, not force-deleted: if every
  story already passes it goes straight to verify+merge; if partial, only the
  **remaining** stories run (state seeded from the branch, so finished work is
  never redone).
- the single-driver lock **auto-clears** when its owner pid is dead, and orphaned
  agent loops from the dead run are reaped.
- mid-run token/usage limits are handled inside the agent loop
  (`RATE_LIMIT_RETRY`, default on): it sleeps until the limit resets and resumes
  the same story rather than failing the tasklist.
- `RESET=1 chief run` forces a fresh branch from the base, discarding partial
  progress.

## Working in the repo while a run is in flight

**Editing the repo during a run is safe for the merge.** The merge phase rebases,
re-verifies and merges in your own checkout, so before it enters that critical
section it **parks** your uncommitted tracked changes in git's own stash and gives
them back on the way out — including after a crash or a `kill -9`, which the next
`chief run` picks up and restores. `verify.sh` therefore measures the branch and
nothing else, and a replay that can't apply cleanly **drops nothing**: the stash
entry stays and the run output names the `git stash apply <sha>` that recovers it.

**Submodules are handled, not ignored.** Git leaves a submodule's working tree where
it was when a ref moves, so a branch that bumps a **gitlink** makes the checkout read
as modified — which used to refuse the merge of the very branch whose job was the
bump. Chief now syncs the stale submodules (`git submodule update`) after each
checkout in the merge path, and at startup. Uncommitted work *inside* a submodule is
untouched and still blocks, since only you can commit or stash it.

What `chief run` still checks at **startup** — a clean tree, on the base branch — is
about the *agent*, not the merge: every worktree forks from the base branch's tip, so
work you haven't committed is invisible to every tasklist in the run, and the agent
will build against a base you've already moved past. `FORCE=1 chief run` skips that
check, which is the right call when the uncommitted work is somewhere no tasklist in
the run will look.

## Command reference

| Command | Purpose |
| --- | --- |
| `chief init` | Scaffold `.chief/` + `tasks/chief/` in the current repo. |
| `chief usage [--days N] [--repo PATH|--scope PATH] [--json\|--prometheus\|--otlp]` | Project usage and rate-limit history from existing event logs: per-run and total turns, available token/cost measurements, limit incidents, wait time, and reset ETA; `--prometheus` and `--otlp` print them as figures for a dashboard. All are documented in [docs/reference/usage.md](docs/reference/usage.md). |
| `chief gen <roadmap.json>` | Generate one schema-valid `tasks/chief/NN-slug.json` per roadmap item — the programmatic way to author tasklists (`-n` emits NDJSON and writes nothing; input contract: [`docs/reference/roadmap-input.md`](docs/reference/roadmap-input.md)). |
| `chief run [-p N] [names…]` | Run pending tasklists. `-p N` = within-run concurrency (default 1), additionally clamped by the host-wide machine budget (`CHIEF_MACHINE_BUDGET`, default physical-core count). |
| `chief run --provider P --model M` | Select Claude (default), Devin, OpenCode, Amp, or Codex (shortcuts: `--claude`, `--devin`, `--opencode`, `--amp`, `--codex`) and optionally override its model. Amp has no model selector, so `--model` is refused for it. |
| `chief run --local` | Cost-avoidance preset: every agent turn on a LOCAL/self-hosted endpoint via OpenCode — zero API cost, materially lower coding quality, and an error rather than a paid fallback when unconfigured ([`docs/guides/local-inference-preset.md`](docs/guides/local-inference-preset.md)). |
| `chief run -n` | Dry run: print the schedule waves and exit (no git, no agents). |
| `chief run --no-merge` | Complete branches but don't merge into the base. |
| `chief run --parked [names…]` | Run a **parked** tasklist you named. Without it, naming one prints the reason it carries (`"parkedReason"` — an opaque string chief reports and never ranks) and schedules nothing, and a bare run in an all-parked repo names the parks instead of reporting that everything is complete. Both exit 0 (`no-work` under `--headless`). Also `CHIEF_RUN_PARKED=1`. |
| `chief run --merge-batch[=N]` | **Opt-in merge queue, off by default.** Batch up to N merge-ready branches (bare flag = 4), stack them on the base and verify the batch TIP **once** instead of paying the verify gate once per branch. Merges stay `--no-ff`, one commit per tasklist, serialized against the base — only the verification is amortized. Without the flag the merge phase is the unchanged serialized floor. Also `CHIEF_MERGE_BATCH` in `.chief/config` ([`docs/explanation/drivers-and-safety.md`](docs/explanation/drivers-and-safety.md)). |
| `chief run --headless` | Non-interactive embedding mode: no colour, a `chief: run-id=…` line, a JSON outcome summary and a documented exit-code table ([`docs/guides/headless-invocation.md`](docs/guides/headless-invocation.md)). |
| `chief run --account-env FILE` | Run this run's AGENT TURNS under a designated provider account: a `KEY=VALUE` credential env file applied at the provider boundary only (`--account-label NAME` names it in `ps`/`monitor`/events; also `CHIEF_ACCOUNT_ENV_FILE`). Values never reach logs, the registry or `argv`. Without it, a run starts on the first account in `~/.chief/accounts.list` (`$CHIEF_PREFIX/accounts.list`) that is not at its usage limit, if there is such a list ([`docs/reference/account-credentials.md`](docs/reference/account-credentials.md)). |
| `chief list [-a|--all]` | List live tasklists with pass status; `--all` includes completed records and flags any marker whose declared `downstreamCounterpart` has already merged. |
| `chief status [--blocked] [--all] [--json] [--enforce-order]` | What is **left** and what can **start now**: remaining tasklists (live/parked split), how many are RUNNABLE versus BLOCKED on an unmerged dependency, completed records counted separately as history, and a `problems` section for input that cannot be resolved. The runnable verdict is the **scheduler's own** (`engine/deps.sh`, the module `chief run` launches on), so the report cannot drift from the run. `--blocked` names the edge holding each one, calls out a dependency on a retired record that never carried `mergedToMain` as a **permanent** stall, and aggregates the other way round — for each unmerged edge, how many tasklists it `holds`, how many it `releases` the moment it lands, and how many with the `cascade` — so "82 blocked" becomes a ranked list of merges to make. `--json` emits the whole report as **one JSON document on stdout** with every note on stderr, so it pipes to `jq` cleanly; the scan behind both reads one `jq` per *directory* rather than one per record (1,040 records: 2,576 forks and 23s before, 32 and 2s after). Run **inside** a repo it reports that repo; run **above** several (`~/Development`) it walks the tree and prints a per-repo table plus portfolio totals; `--all` reports every repo in the known-repos registry regardless of cwd — and the header always states which scope produced the numbers. Repos it deliberately skipped (worktrees, ignore-listed subtrees, stale registry entries) are reported rather than dropped. Excluding a subtree: `$CHIEF_PREFIX/ignore` (`CHIEF_IGNORE`). Totals are also broken down by each tasklist's `category`, live and parked separately — an **opaque string** chief reports and never ranks: any set of values renders, an absent one reads as `(uncategorized)`, and no chief source file names a vocabulary. A project declares its own ordering with `CHIEF_CATEGORIES` in `.chief/config`; the report then renders in it and states how much live work precedes the last category. The **parked** total is broken down the same way, by each park's `parkedReason` — additive and never mandatory (`"parked": true` alone still parks and reads as a park that does not say why), equally opaque, and equally declarable with `CHIEF_PARK_REASONS`. Always exits 0 — only the opt-in `--enforce-order`, for a CI job that wants the project's ordering enforced, can exit non-zero. See [docs/reference/status.md](docs/reference/status.md). |
| `chief lint [names…]` | Check tasklists before a run spends turns on them: valid JSON, `branchName` == `chief/<stem>`, no `mergedToMain` on unmerged work, and no acceptance criterion naming work in **another repo** — which the tasklist's worktree cannot reach. Declare real coordination with `"crossRepo":["<repo>"]`. Non-zero on any finding. |
| `chief ps [-a|--all]` | One-shot table of active runs across all repos; `--all` also shows every non-done tasklist in the current repo. |
| `chief monitor [-a|--all] [interval]` | Live-refreshing run view; `--all` adds every non-done tasklist in the current repo (default 2s; Ctrl-C to exit). |
| `chief logs [name] [-f]` | Tail a tasklist's per-iteration log from a live run (`-f` follows; `-n N` sets the tail size). |
| `chief events [id] [-f\|--otlp]` | Subscribe to a run's machine-readable NDJSON event stream — run/tasklist/story transitions as they happen, stdout is pure NDJSON (`-l` lists the logs on this host; `--otlp` prints a run as an OpenTelemetry trace). The contract chief-cloud and embedding hosts read ([`docs/reference/events.md`](docs/reference/events.md)). |
| `chief models [provider]` | List the models you can pass to `--model` (live from devin/opencode; stable aliases for claude; no listing for amp/codex). |
| `chief quality ratchet` | The merge gate's second, MEASURED axis: deterministic code-quality metrics (duplication, function length, nesting depth, single-use helpers, lint counts) compared branch-vs-base, exiting non-zero when one regressed past its tolerance — so `verify.sh` can BLOCK a merge that made the codebase worse with every test still green. No model judgment anywhere; `measure` emits the raw record, `--write-baseline` is the reviewable re-baseline hatch ([`docs/reference/verify-hook.md`](docs/reference/verify-hook.md)). |
| `chief verify [--no-record]` | **Run this repo's verify hook and RECORD the verdict** — the agent-invocable half of chief's verdict cache. Chief runs the same gate at the end of an agent turn and again in the merge phase, and skips those runs when a verdict for the identical `tree · base · hook · subs` is already on record (**four** key components, and a RED verdict short-circuits exactly as a green one does — [`docs/reference/verify-hook.md`](docs/reference/verify-hook.md) is the one place that table is maintained); only this command writes that record, so an agent that runs `.chief/verify.sh` directly buys nothing and the suite is paid twice for one merge (measured 2026-09-02: ~20 minutes, then ~21 more, over a tree neither run had moved). It **records only for HEAD's tree** — the key is the committed tree while the hook tests the working one, so a dirty tree, or a HEAD that moved while the gate ran, is checked and reported but never recorded. Commit first, then verify. Exits with the hook's own status; `--no-record` runs the gate and writes nothing ([`docs/reference/verify-hook.md`](docs/reference/verify-hook.md)). |
| `chief track [set\|round\|add\|loop\|shot\|run\|init\|vendor …] [--check]` | **The README tracker**: render `.github/roadmap/roadmap.json` into the README section and its bars, or change the state and render. `init` starts a tracker and its loop brief in a repo that has none; `vendor` copies the renderer into the repo so its CI needs no chief; `follow <folder>` has Chief Observatory read the repositories there; `run` writes one status file per run of a loop, tracker or not, and `skill` teaches Claude Code to, `hooks` has it say when a loop's session stops ([`docs/reference/loop-runs.md`](docs/reference/loop-runs.md)); `--check` fails when the README or that copy has drifted ([`docs/reference/readme-tracker.md`](docs/reference/readme-tracker.md)). |
| `chief cigate [-a] [-v] [--head] [--records] [paths…]` | **Did the declared CI gate actually run?** Per repo, the state of the most recent run of every `.github/workflows/*.yml` it declares: **RAN AND PASSED**, **RAN AND FAILED**, or **DID NOT RUN** — no run ever recorded, a run that completed without executing a single step (the shape a billing block produces), or a green run that never covered the commit asked about (`--head` / `--sha`). When a commit is asked about, its own run answers, however many newer ones there are; where the last 100 runs of the repository do not show it, GitHub is asked about that workflow alone, and no answer is `UNKNOWN`. `--sha` takes whatever names a commit of the checkout, seven characters included. A workflow is known by its name, so after its file is renamed the old file's runs still answer for it; `--head` tells them apart. A repo with no workflows at all declares no gate and is **not** flagged; those are different situations. Measured 2026-08-25, every *private* repo in this portfolio had dead CI for an unknown period and nothing said so — Actions minutes are free for public repositories and billed for private ones, so one account-level block killed them all while the public ones kept working and kept looking normal. It also detects the **trigger mismatch** — a workflow waiting for an event chief never produces (`on: pull_request` only, a manual dispatch, a branch or tag it does not push). That is measured from the file, textually and offline, because `gh` cannot answer it: "no runs" is what a dead gate and a brand-new one both look like, and only the trigger says which. `vita`'s CI had never run once in the repository's history and a tasklist merged as `auto-verified` on the premise that it had. **Offline-safe and never on the merge path**: an absent `gh`, no remote or no network is `UNKNOWN`, stated as unknown and never rounded up to a pass. `--records` asks the question BACKWARDS and entirely offline — for every tasklist already in `completed/`, which gates actually executed for *that* merge. A record carrying `mergedToMain` is evidence of a merge, not of a check: `finalize_merged` now stamps a `gates` object (the local verify hook, and the offline trigger verdict for each declared workflow), and a record written before that field existed is **reconstructed** from the workflow files as they stood at the merge commit. That names vita's `72` — merged as `auto-verified` against a workflow nothing chief does could start — off the file instead of by hand. `-a` scans every repo in the known-repos registry, `-v` also shows the healthy ones. Always exits 0 — this reports, it never blocks. |
| `chief reap [-n] [--grace N] [--scope P]` | Stop orphaned chief processes of **both kinds**, reported separately: agent trees with no live, registered run behind them, and abandoned `chief monitor` views that outlived their terminal (`-n` reports only). **Host-wide**: every repo on the box, not just the current one; `--scope <repo>-<cksum>-` narrows it to one repo's runs — a view belongs to no run, so it is never narrowed. A watcher whose terminal is still open is never touched. |
| `chief offer [--parked] <tasklist> […]` | **Widen a LIVE run's work set.** A run's set was frozen at launch, so work authored while it ran could only be added by **killing the run** — discarding an in-flight agent turn — because `driver.lock` refuses a second driver. This offers the named tasklists to the run scheduling this repo; each joins at the run's next **wave boundary** and is then indistinguishable from one named at launch (same dependency, conflict-domain, `-p N` and machine-budget rules, no wave jumped). A name may join only if it would have been legal at launch — the file exists, not parked (`--parked` waives it), not already in the run, not already merged, passes `chief lint`, and its dependencies can be satisfied by something merged or something in the widened run — and every refusal names its reason. The check runs twice, at the keyboard **and** again at admission, because the tasklist can be parked, edited or merged in between. Not a second driver, not a filesystem watcher, and not a raised ceiling. Refusing when no run is scheduling is free: nothing is written ([`docs/reference/mid-run-admission.md`](docs/reference/mid-run-admission.md)). |
| `chief approve [names…]` | Release a branch **held at an overlap zone** — a domain this repo declared in `.chief/zones.conf` as one where a green gate is not sufficient authority to merge. The branch is already rebased and verified GREEN; the approval is durable, bound by checksum to the change it approved, and never re-asked after a restart (no name = report what is waiting) ([`docs/reference/overlap-zones.md`](docs/reference/overlap-zones.md)). |
| `chief retire --negative NAME [-n]` | Retire a tasklist whose delivered stories **passed** and whose remaining story **terminated false** — declared `"terminalFalse"` and carrying the measurement behind the answer. The `completed/` record keeps the negative as `false` with its finding *and* lifts it into a `retiredOnNegative` block a successor tasklist can cite, and the tasklist stops being scheduled. It **refuses** a tasklist whose stories are merely unfinished, one whose declaration recorded no measurement, and — when the work never reached the base branch — one that live tasklists still depend on (a record with no `mergedToMain` satisfies no dependency edge). `-n` reports the verdict and writes nothing ([docs/reference/tasklist-schema.md](docs/reference/tasklist-schema.md)). |
| `chief decide NAME VERDICT` | Record a human verdict for a `DECISION` tasklist, with a prose `--note`, then either retire it with `--retire ID` or release it with `--unpark`. The agent can prepare the brief but cannot approve its own choice ([`docs/reference/decision-tasklists.md`](docs/reference/decision-tasklists.md)). |
| `chief pause [--all]` | Withhold agent turns — drain, never kill: in-flight iterations finish, the rest park as paused. |
| `chief resume [--all]` | Lift the pause and re-arm parked tasklists as pending for the next `chief run`. |
| `chief update` | Self-update the installed engine (`CHIEF_VERSION` pins a tag). |
| `chief version` · `chief help` | Version / usage. |

## Docs

- [`ROADMAP.md`](ROADMAP.md) — the roadmap: shipped capabilities vs. planned work.
- [`docs/reference/tasklist-schema.md`](docs/reference/tasklist-schema.md) — the tasklist JSON format.
- [`docs/reference/concurrency.md`](docs/reference/concurrency.md) — the host-wide agent-turn budget and hold behavior.
- [`docs/reference/roadmap-input.md`](docs/reference/roadmap-input.md) — the roadmap-document contract
  `chief gen` consumes: `phases[] → items[]`, the field mapping and defaults, and a
  worked example. The programmatic way for an embedding host to author tasklists.
- [`docs/explanation/drivers-and-safety.md`](docs/explanation/drivers-and-safety.md) — sequential vs
  parallel, `dependsOn`/`touches`/`warmup`, and the safety model.
- [`docs/reference/cross-repo-dependencies.md`](docs/reference/cross-repo-dependencies.md) — waiting on
  a tasklist in another repo with `"<repo>:<tasklist>"`.
- [`docs/reference/verify-hook.md`](docs/reference/verify-hook.md) — writing `verify.sh`.
- [`docs/reference/overlap-zones.md`](docs/reference/overlap-zones.md) — the per-repo
  registry of domains where a green gate is not sufficient authority to merge: a branch
  that changed one is held for a human AFTER it rebases and verifies (`chief approve`).
  The policy layer above the merge floor, for the one risk no automated gate sees —
  parallel branches whose code does not collide and whose designs disagree.
- [`docs/guides/providers.md`](docs/guides/providers.md) — the provider seam: the onboarding
  checklist for adding an agent CLI (one `_run_provider` case + one conformance
  fixture), the invariants a provider must satisfy, and how usage-limit detection
  depends on its output.
- [`docs/guides/monitoring.md`](docs/guides/monitoring.md) — `chief ps` / `chief monitor` and the
  run registry.
- [`docs/guides/headless-invocation.md`](docs/guides/headless-invocation.md) — embedding chief in
  a host app: `chief run --headless`, the run-id line, the exit-code table and the
  machine-readable summary.
- [`docs/guides/containers.md`](docs/guides/containers.md) — running chief inside a container or a
  Riju workspace: the env an embedding host sets (state prefix, worktree root, git
  `safe.directory`, committer identity), the guarantees, and what degrades.
- [`docs/reference/events.md`](docs/reference/events.md) — the machine-readable event stream: the NDJSON
  path, the versioned line schema, the event catalogue and `chief events`. The
  contract embedding hosts subscribe to.
- [`docs/reference/account-credentials.md`](docs/reference/account-credentials.md) — running under a
  DESIGNATED provider account: `chief run --account-env <file>`, the file format, the
  provider-boundary-only application, the loud-failure rule and the non-leakage
  guarantee. And the list of accounts from which chief picks one that is open.
- [`docs/guides/local-inference-preset.md`](docs/guides/local-inference-preset.md) — the
  cost-avoidance mode: `chief run --local` routes every agent turn through a
  LOCAL/self-hosted endpoint at zero API cost, and what you give up for it.
- [`docs/decisions/desktop-gui-decision.md`](docs/decisions/desktop-gui-decision.md) — why the runner's
  monitoring is CLI-only and the desktop app is a separate application over its data.
- [`examples/minimal/`](examples/minimal/) — a 3-tasklist demo you can `chief run -n`.

## Development

Offline, deterministic tests drive the real runtime with a scripted fake agent
(no network, no real AI). CI (`.github/workflows/ci.yml`) runs shellcheck +
`bash -n` + the suite on **Ubuntu and macOS** — macOS's default bash 3.2 is the
compatibility floor. The core tests:

- `test/smoke.sh` — install → init → agent loop → verify → merge → retire.
- `test/ratelimit.sh` — token/usage-limit pause+resume survives the parallel driver.
- `test/monitor.sh` — the run registry + `chief ps` reflect a live run, then clean up.
- `test/noworkguard.sh` — a false-complete (COMPLETE + zero commits) is caught as
  `EMPTY-NO-WORK`, never merged or retired.
- `test/evidence-gate.sh` — a story chief force-passes with an empty `notes` is
  caught as `UNVERIFIED`; honest and self-reported work still merges.
- `test/criteria-scope.sh` — a criterion naming another repo is caught as
  `UNSATISFIABLE` before any agent turn; declared (`crossRepo`) and local work merges.

Beyond the core set, `test/` holds focused tests for pause/resume, liveliness,
reaping, providers, submodule handling, retry-on-failure, and more.

```sh
bash test/smoke.sh      # installs the COMMITTED state — commit engine changes first
bash test/monitor.sh
bash test/all.sh        # everything, one command: the whole bash suite
```

`test/all.sh` is the un-scoped counterpart to CI and `.chief/verify.sh` (both of
which run path-scoped subsets): a single command that proves both halves of the
tree at once.

## Status

**v0.9.149** (current version: [`VERSION`](VERSION)) — extracted from a production setup where it drives real multi-tasklist
programs, then generalized: self-installing/updating, a cross-repo run monitor,
hardened merge safety (no-work guard, verify-failure re-engagement, mid-merge
crash recovery), and offline end-to-end tests. Known limit: parallel drivers rely on the
merge floor rather than perfect conflict tags (by design — see above). The run monitor
is per host/user; runs on other machines don't appear — cross-host aggregation and a
desktop GUI and portfolio console are application packages in this monorepo, not runner dependencies
([`docs/decisions/desktop-gui-decision.md`](docs/decisions/desktop-gui-decision.md)).

## License

Apache-2.0 — see [`LICENSE`](LICENSE).
