# Gauntlet loop — chief

> **Status:** Current · **Updated:** 2026-12-24 · **Owner:** chief

How a long-running loop (Claude Code `/loop`, a workflow script, Codex, Antigravity, Devin, OpenCode — any
harness) works through this repo's roadmap. The roadmap is [`roadmap.json`](roadmap.json); the README's
tracker is rendered from it. This file is the loop's standing brief: a session pastes the short prompt from
the operator and then follows what is here.

## The loop

1. **Sync and orient.** `git pull --rebase`. Commit first what a hook left in the tracker when the last session ended. Where the tracker conflicts, `node scripts/roadmap-tracker.mjs merge` settles
   it; then `git rebase --continue`. Read `CLAUDE.md` or `AGENTS.md` (authoritative for gates and conventions),
   `ROADMAP.md` where the repository has them, and `.github/roadmap/roadmap.json`.
2. **Announce the lane.** `node scripts/roadmap-tracker.mjs loop <lane> --status active --title "<what this
   lane works on>" --harness <claude-code|codex|antigravity|devin|opencode> --machine "<where>"`.
3. **Pick the next item.** One loop works **two tracks**: the backlog (every wave except the UI wave) and the
   UI track (the UI wave, named under *This repo* below). Until the UI track opens, take backlog items only. Once it
   opens, **alternate**: one backlog item to a pass or the cap, then one UI item, and so on. If one track has
   nothing ready, keep working the other. Each item gets the critic for its kind: code items the code
   critic, written findings the research critic, UI items the blind design judge below. Running the UI track ahead of the rest of the backlog's
   `fix`/`unblock`/`replace` items is the operator's call, recorded under *This repo*. Each track picks
   its own items by the rule that follows. Take the lowest wave with a ready item, and within a wave
   `fix` → `unblock` → `replace` → `feature`. Skip items whose status is `decision`, `blocked` or `parked`.
   **Never answer an operator decision yourself**: if every ready item waits on one, put the question in the
   lane's summary, set the lane `blocked`, and stop.
4. **Write the done-when** into the item's note before building (`set <id> in-progress --note "Done when: …"`).
5. **Rounds.** Each round is: build → run the gate → a critic scores it. The critic is a fresh agent that
   sees the diff, the done-when and the gate output, and not the builder's reasoning. It returns a score
   from 1 to 10, the blocker and major counts, and the next fixes. Record every round:
   `node scripts/roadmap-tracker.mjs round <id> --score 7 --blockers 0 --majors 2 --note "<one line>"`.
6. **Pass, or cap.** An item passes at **score ≥ 9 with 0 blockers and 0 majors on two consecutive
   rounds** and a green gate: `set <id> done`. After five rounds without passing in one session, set it
   `review` with a note listing the remaining gaps and move on; the operator decides.
7. **Found work goes on the board**, not into the current diff: `add <id> --wave N --title "…" --category fix
   --source "found by <lane>"`, with `--target 9` when it is a UI item.
8. **Commit the tracker with the work.** After every round: re-render, commit `.github/roadmap/`, `README.md`
   and the work's own files path-scoped, `git pull --rebase`, push. If your environment works on a branch,
   the tracker change rides in that branch's PR.
9. **Stopping.** On a usage limit or the end of a session: `loop <lane> --status paused --summary "<where it
   stands, what is next>"`. When the lane's work is landed: `--status complete`.

## Grading (1–10)

| Score | Means |
|---|---|
| 1–4 | Broken, or a prototype: the done-when is not met |
| 5–6 | Works, but a reviewer would send it back |
| 7 | Solid and tested, with one real gap |
| 8 | Good: would ship, with minors worth fixing first |
| **9** | **Wowed**: ships as it is, with trivial minors at most; a reviewer would show it to someone |
| 10 | Best in class |

Code items are judged on correctness (the gate, the tests the done-when names), completeness against the
done-when, simplicity and fit with the repo's conventions, and truth (docs, ROADMAP and tracker match the
tree). A critic that cannot run the gate scores at most 6.

Hand the critic the rubric for its kind of item. Each says what to look at, what counts as a blocker, a major
or a minor, and what to report: [code](rubrics/code.md), [UI](rubrics/ui.md), [research](rubrics/research.md).

## UI items: until the judge is wowed

UI items (those with a target in the tracker) are judged by a **blind design judge** on screenshots, not on
the code: capture every affected screen at the sizes named under *This repo*, in light and dark, with realistic data (never an
empty state unless the empty state is the subject). Give the judge before and after shots in random order
without saying which is which. The judge scores each screen 1–10 against the benchmarks, then the item.

- **Benchmarks:** Linear, Vercel's deployments view, GitHub Actions' run graph, Grafana.
- **Axes and severity:** [rubrics/ui.md](rubrics/ui.md).
- **Pass:** every screen ≥ 9, 0 blockers, 0 majors, on two consecutive rounds — or two independent judges
  both ≥ 9. Polish notes below major never block a pass; log them as new items.
- **Evidence:** capture anywhere outside the repository and record the best before/after pair with `shot`. It
  copies them under `.github/roadmap/shots/<id>/`, shrinks them, and the README shows them.
- The judge may push past the done-when: if it would not be wowed, say what would wow it, and that becomes
  the next round's work.

## Updating the tracker

```sh
node scripts/roadmap-tracker.mjs set <id> <todo|in-progress|review|decision|blocked|parked|done> [--note "…"]
node scripts/roadmap-tracker.mjs round <id> --score N --blockers B --majors M --note "…"
node scripts/roadmap-tracker.mjs loop <lane> --status <queued|active|paused|blocked|complete> --item <id> --round N --summary "…"
node scripts/roadmap-tracker.mjs shot <id> --before /tmp/before.png --after /tmp/after.png --caption "…"   # copied in and shrunk
node scripts/roadmap-tracker.mjs add <id> --wave N --title "…" --category fix --source "found by <lane>"
node scripts/roadmap-tracker.mjs --check     # exit 1 when the README section is stale
```

Statuses use chief's vocabulary (`chief.lane/v1` for loops), so chief's collectors can read this file
directly. The renderer's original lives in `chief/scripts/roadmap-tracker.mjs`; change it there first.

## This repo

- **Lane:** `chief-main`: one loop covers both the backlog and the UI wave (wave 7). The UI track opens once `ci-green-timing-tests` and `gate-python-packages` are done, and then runs ahead of the rest of the backlog: the operator decided that.
- **Gate:** `.chief/verify.sh` (behavioural tests, doc-sync, tasklist checks). Until `gate-python-packages` lands, also run the Python suites under `collectors/` and `services/chiefd/` by hand.
- **UI:** `cp portfolio.example.json collectors/portfolio/portfolio.json && npm run portfolio:collect && npm run chiefd`, then http://127.0.0.1:4174. Desktop: `npm --prefix apps/desktop run dev`. Judge at 1440×900 and 1100×720, light and dark, with a populated snapshot (several repos, live loops), never an empty one.
- Observer-first: adapters read harness state and never write to it, never start, stop or steer a session, and never traverse .git, worktrees, lock dirs or env files.
- Every new adapter preserves unknowns instead of inventing fields (`chief.*` contracts, `validate_observation.py`).
- Never edit `~/.chief/src` (the installed runner) from a loop; work in a worktree of this repo.
- `scripts/roadmap-tracker.mjs` here is the original that other repos vendor: change it here first, then propagate.

