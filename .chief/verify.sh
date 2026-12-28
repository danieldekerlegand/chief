#!/usr/bin/env bash
# .chief/verify.sh — Chief pre-merge verify hook for the chief repo (self-hosting).
#
# Chief runs this in the MERGE phase, after a tasklist's stories are done and its
# branch has been rebased onto the base. cwd = repo root, the finished branch is
# checked out. Exit 0 ALLOWS the merge; any non-zero BLOCKS it (the branch is left
# for re-engagement, status VERIFY-FAILED, output saved to
# .chief/state/snapshots/<name>.verify-failed.log). See docs/reference/verify-hook.md.
#
# Contract facts this script depends on:
#   - Invoked with NO argv; the base branch is $CHIEF_BASE_BRANCH (default main),
#     the branch under test is the checked-out HEAD. Diff scope: "$BASE"...HEAD.
#   - This file MUST stay executable — a non-executable hook returns 1 and blocks
#     every merge (it does not skip).
#   - A tasklist that carries its own "verify":[...] array bypasses this hook.
#   - STRICT_VERIFY / NO_VERIFY are exported in; NO_VERIFY=1 skips verify upstream.
#
# Gates are scoped to what the branch actually changed, cheapest-first. Only
# engine-touching tasklists pay for the shell lint + behavioral tests. Set
# CHIEF_VERIFY_TESTS=0 to skip the (slower) behavioral test subset while iterating,
# and CHIEF_VERIFY_QUALITY=0 to skip the code-quality ratchet the same way.
set -uo pipefail

BASE="${CHIEF_BASE_BRANCH:-main}"

# --- roadmap truth guard ------------------------------------------------------
# UNCONDITIONAL, and deliberately ABOVE the empty-diff early return: ROADMAP.md vs
# tasks/chief/completed/ is a property of the TREE, not of the diff, so it rots on
# branches that touch neither file. Three legs — every completed tasklist named by
# its FULL stem, no OPEN row naming a MERGED tasklist, and a parked tasklist reading
# as PARKED wherever it is named. Vendored byte-identical from the control plane.
bash scripts/check-roadmap-truth.sh || { echo "verify: BLOCK — roadmap-truth guard (see above)"; exit 1; }

changed="$(git diff --name-only "$BASE"...HEAD 2>/dev/null)"
if [ -z "$changed" ]; then
  echo "verify: no diff vs $BASE — nothing to check (allowing merge)"
  exit 0
fi

# --- documentation link gate -------------------------------------------------
# Every local doc reference must resolve. RATCHET, not a wall: it compares this
# branch against the base and blocks only a REGRESSION, so pre-existing rot is
# retired deliberately instead of blocking every merge from day one. Local refs
# only — an external URL checker fails for network reasons, and a gate that fails
# for reasons unrelated to the change is a gate that gets switched off.
# Set CHIEF_VERIFY_DOCLINKS=0 to skip while iterating.
if [ "${CHIEF_VERIFY_DOCLINKS:-1}" = 1 ] \
   && echo "$changed" | grep -qE '\.md$|^docs/' \
   && [ -f scripts/check-doc-links.mjs ] && command -v node >/dev/null 2>&1; then
  node scripts/check-doc-links.mjs --ratchet --base "${CHIEF_BASE_BRANCH:-main}" \
    || { echo "verify: doc-link regression (see above)"; exit 1; }
fi


say()     { echo "verify: $*"; }
block()   { say "BLOCK — $*"; exit 1; }
touches() { grep -qE "$1" <<<"$changed"; }

# ── 1) Code quality — the RATCHET (cheapest gate, so it runs first) ────────
# Everything below this block is a pass/fail test oracle: it answers "did the gates
# exit 0", which is blind to the damage that shows up in weeks rather than seconds
# (duplication, ballooning functions, deep nesting, helpers nobody reuses). This is
# the second, MEASURED axis — deterministic metrics on the branch compared against
# the same files at $BASE, blocking when one regressed past its tolerance. Nothing
# in it consults a model. Tolerances + the tracked set: .chief/quality.conf.
#
# WHY NO COMMITTED .chief/quality-baseline.json HERE. The whole-tree axis stays
# inactive for chief deliberately. Writing one would freeze this repo's current
# duplicate_blocks (68) and single_use_functions (93) as a zero-tolerance floor,
# and the next tasklist that adds a test/*.sh — they all share a ~6-line hermetic
# preamble — would be unmergeable through no fault of its own. The changed-file
# DELTA axis is the honest gate for a repo this shape; the cost is that files a
# branch creates have no base version and so go unmeasured here (announced in the
# gate's own header). Commit a baseline when the tree has been cleaned, not before.
if touches '^(bin/chief|.+\.(sh|bash|py|js|jsx|ts|tsx|go|rs|c|h|cc|cpp|java|rb))$'; then
  say "quality — ratchet (engine/quality.sh, deltas vs $BASE)"
  bash engine/quality.sh ratchet --base "$BASE" || block "code-quality ratchet: a tracked metric regressed (see above)"
fi

# ── 2) Shell engine — syntax (always) · shellcheck (if present) · behavior ──
if touches '^(bin/chief|engine/.+\.sh|install\.sh|templates/.+\.sh|test/.+\.sh)$'; then
  say "shell — bash -n"
  for f in bin/chief engine/*.sh install.sh templates/*.sh test/*.sh; do
    [ -f "$f" ] || continue
    bash -n "$f" || block "bash -n failed: $f"
  done

  if command -v shellcheck >/dev/null 2>&1; then
    say "shell — shellcheck -S error"
    shellcheck -S error bin/chief engine/*.sh install.sh test/*.sh templates/verify.sh || block "shellcheck errors"
  else
    say "shellcheck not installed — skipping (CI enforces it)"
  fi

  # VERSION discipline: an engine/bin/install change must bump VERSION.
  if touches '^(bin/|engine/|install\.sh)'; then
    say "policy — VERSION bump (test/version-bump.sh)"
    bash test/version-bump.sh || block "VERSION not bumped for an engine change"
  fi

  # Behavioral core: the hermetic CI subset (fake claude, temp prefixes — no ~/.chief
  # pollution). monitor.sh is deliberately excluded here (timing-sensitive under the
  # parallel load verify runs beneath); CI still covers it and the full suite.
  #
  # The block runs THROUGH test/bystander.sh, which stands up a run belonging to
  # another install — its own driver argv, its own $CHIEF_RUNS, its own worktree root,
  # all outside every prefix these tests mint — runs the list below, and fails the
  # moment one of them signals it. On 2026-08-17 this block killed live runs in three
  # sibling repos, so the guard is not hypothetical. It runs the block itself: nothing
  # here is paid for twice, and a failing test is named and its output streamed.
  if [ "${CHIEF_VERIFY_TESTS:-1}" = "1" ]; then
    say "behavioral — the hermetic subset, under the bystander guard (test/bystander.sh)"
    CHIEF_BYSTANDER_TESTS="smoke provider-conformance ratelimit provider-unavailable provider-backoff provider-credit worktree-pending limitstate limitresume limitmonitor activity-line otlp usage-metrics account-picking turn-activity-row pause plan-review research liveliness teardown reapscope reapenv reap-escaped sweep noworkguard evidence-gate criteria-scope measured-bars terminal-false repeat-stop retire-negative unverified-resume boundary-demotion bookkeeping-progress five-cases stall-flag suspectlimit unavailnote headless events container account-env stale-resume conflict-forensics rebase-refusal dirty-checkout submodule-gitlink submodule-resume status-deps status-scope status-categories status-json park-reasons parked-decisions decision decision-agent decision-e2e touches-audit quality-ratchet overlap-zones zone-surface zone-friction resolution-deletions resolution-incident merge-batch merge-checkout verify-cache verify-stream stream-activity cigate track portfolio-board crossrepo doc-claims gen update-reroot concurrency machine-budget gate-budget host-isolation signal-cleanup load-admission concurrency-monitor mid-run-admission admission-refusals" \
      bash test/bystander.sh || block "behavioral tests failed (see above)"
  else
    say "behavioral tests skipped (CHIEF_VERIFY_TESTS=0)"
  fi
fi

# ── 3) Docs — README and ROADMAP must not lag the engine ──────────────────
# Cheap grep/sed/awk check, so it runs on any branch that could have caused the
# drift: a VERSION bump, a CLI surface change, or a README/ROADMAP edit itself.
# tasks/chief/completed/ is in the trigger because RETIRING a tasklist is the
# other way the roadmap goes stale — 86 gated the README and stopped there, and
# ROADMAP.md is the file that then rotted (v0.8.0 beside a VERSION of 0.8.94,
# 21 merged bands invisible). Retirement lands on the base branch rather than a
# tasklist branch, so CI is where that half usually bites; the trigger is here
# for the branch that does carry a completed/ record.
if touches '^(bin/|engine/|VERSION$|README\.md$|ROADMAP\.md$|tasks/chief/completed/)'; then
  say "docs — test/doc-sync.sh (README + ROADMAP vs VERSION, bin/chief dispatch, completed/)"
  bash test/doc-sync.sh || block "README or ROADMAP is out of sync with the engine"
fi
# The guard at the top runs on every merge; this proves that it can still fail.
if touches '^(scripts/(check-roadmap-truth|roadmap-ledger)|test/(roadmap-truth|lib))\.sh$'; then
  bash test/roadmap-truth.sh || block "the roadmap guard no longer catches what it is for"
fi

# ── 4) Tasklists — every changed tasks/chief/*.json must be valid JSON ──────
if touches '^tasks/chief/.+\.json$'; then
  say "tasklists — jq parse"
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    jq -e . "$f" >/dev/null 2>&1 || block "invalid JSON: $f"
  done < <(grep -E '^tasks/chief/.+\.json$' <<<"$changed")

  # CATEGORY COVERAGE, and only coverage. Chief itself holds no category
  # vocabulary (engine/status.sh: an opaque string it reports and never judges),
  # so the rule that every ACTIVE tasklist here declares one is this repo's, and
  # it needs this repo's guard to be a rule at all. The script existed and was
  # wired into nothing — a guard that guards nothing reads as coverage — which is
  # how 900's audit found it. The ordering half it also prints stays advisory: it
  # exits 0 over a gated feature backlog, exactly as `chief status` does.
  if [ -f scripts/check-tasklist-categories.mjs ] && command -v node >/dev/null 2>&1; then
    say "tasklists — category coverage (scripts/check-tasklist-categories.mjs)"
    node scripts/check-tasklist-categories.mjs || block "a tasklist carries no category, or one outside the vocabulary"
  fi
fi

# ── 5) Collectors, chiefd, contracts and the web apps ───────────────────────
# Everything above gates the shell engine; a branch that broke every adapter used to
# leave here with "OK". One script holds the whole list and DISCOVERS the suites, so
# this and CI cannot name different ones.
# The tracker's contract test reads this repo's own state and renderer, so both are triggers.
if touches '^(apps|collectors|services|packages|scripts|\.github/roadmap)/|^test/(python-suites|lib)\.sh$|\.py$'; then
  say "python — suites, app syntax, example collection (test/python-suites.sh)"
  bash test/python-suites.sh || block "a Python suite, an app script or the example collection is broken"
fi

# ── 6) The README tracker — the one renderer every repo copies, and chief's own page ──
if touches '^(scripts/(roadmap-tracker|portfolio-board)\.mjs|test/(track|track-sync|loop-run|loop-hooks|portfolio-board|lib)\.sh|templates/loop-(this-repo|status-skill)\.md|bin/chief|README\.md|(\.github/roadmap|collectors|packages/contracts)/.*)$' \
   && command -v node >/dev/null 2>&1; then
  say "tracker — chief track, the board, and this repo's own README"
  bash test/track.sh || block "chief track is broken"
  bash test/track-sync.sh || block "chief track link or sync is broken"
  bash test/loop-hooks.sh || block "the hooks that say when a loop's session stopped are broken"
  bash test/loop-run.sh || block "chief track run, or the skill, is broken"
  bash test/portfolio-board.sh || block "the portfolio board is broken"
  node scripts/roadmap-tracker.mjs --check || block "this repo's README tracker is stale"
fi

# ── 7) The gauntlet runner — an opt-in package, tested against a stub of its SDK ──
if touches '^(apps/console-run|templates/console|collectors)/|^(bin/chief|install\.sh|engine/gen\.sh)$|^test/(console-.*|lib)\.sh$' \
   && command -v python3 >/dev/null 2>&1; then
  say "gauntlet runner — the rehearsal, the credential, the observation"
  for t in console-dry-run console-credential console-observed; do bash "test/$t.sh" || block "$t is broken"; done
fi

# ── 8) chief-view and forge — separate programs that the runner does not need ──
if touches '^apps/(view|forge)/|^test/((view|forge|lib)\.sh|fixtures/forge-)|^docs/guides/chief-view\.md$|^(bin/chief|engine/gen\.sh)$'; then
  say "chief-view and forge — packaging, phases, lint"
  bash -n apps/forge/forge || block "bash -n failed: apps/forge/forge"
  if command -v shellcheck >/dev/null 2>&1; then
    shellcheck -S error apps/forge/forge apps/view/*.sh || block "shellcheck errors"
  fi
  for t in view forge; do bash "test/$t.sh" >/dev/null || block "test/$t.sh"; done
fi
if touches '^apps/view/|^docs/guides/chief-view\.md$'; then
  if command -v cargo >/dev/null 2>&1; then
    say "chief-view — cargo clippy + test"
    for m in apps/view/net/Cargo.toml apps/view/Cargo.toml; do
      cargo clippy --manifest-path "$m" --all-targets --quiet -- -D warnings && cargo test --manifest-path "$m" --quiet || block "chief-view: $m"
    done
  else
    say "cargo not installed — chief-view's Rust tests skipped (CI enforces them)"
  fi
fi

say "OK (allowing merge)"
exit 0
