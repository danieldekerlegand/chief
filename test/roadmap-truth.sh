#!/usr/bin/env bash
# test/roadmap-truth.sh — the roadmap-truth guard's own firing modes.
#
# The successor to test/roadmap.sh, which drove scripts/check-roadmap-coverage.sh.
# That guard had two legs (COVERAGE, PARK); this one has three, and the third is why
# it replaced it: on 2026-09-11 a census found 117 rows across 17 repos marked ⬜/🚧
# for work whose completed/ record already carried a mergedToMain. Coverage cannot
# see that — the stem IS named, in a row that lies about it.
#
# Every case below is hermetic and offline: it builds a throwaway tree (a ROADMAP.md,
# a tasks/chief/, optionally a ledger and an allowlist) under $WORK and points the
# guard at it with CHIEF_ROADMAP_FILE / CHIEF_TASKS_DIR / CHIEF_ROADMAP_LEDGER /
# ROADMAP_TRUTH_ALLOW. Nothing here reads or writes this repo's own roadmap.
#
# A guard nobody has watched fail is indistinguishable from one that always passes.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "ROADMAP-TRUTH FAIL: $*" >&2; exit 1; }

GUARD="$ROOT/scripts/check-roadmap-truth.sh"
[ -f "$GUARD" ] || fail "missing scripts/check-roadmap-truth.sh — the roadmap-truth guard"

LOG="$WORK/guard.log"
# $1 = fixture name. Runs the guard against $WORK/$1 and captures everything.
# A fixture's ledger and allowlist are used only when it created them.
runguard() {
  local d="$WORK/$1"
  CHIEF_ROADMAP_FILE="$d/ROADMAP.md" \
  CHIEF_TASKS_DIR="$d/tasks/chief" \
  CHIEF_ROADMAP_LEDGER="$d/ledger.md" \
  ROADMAP_TRUTH_ALLOW="$d/allow.txt" \
    bash "$GUARD" >"$LOG" 2>&1
}
saw()    { grep -qF -- "$1" "$LOG" || { cat "$LOG"; fail "$2"; } }
notsaw() { grep -qF -- "$1" "$LOG" && { cat "$LOG"; fail "$2"; } ; return 0; }

# A fixture: $1 = name, then the completed stems, then `--open` and the open ones.
fixture() {
  local name="$1"; shift
  local dir="$WORK/$name" open=0
  rm -rf "$dir"; mkdir -p "$dir/tasks/chief/completed"
  : > "$dir/ROADMAP.md"
  for stem in "$@"; do
    if [ "$stem" = "--open" ]; then open=1; continue; fi
    if [ "$open" = 1 ]; then echo '{"project":"t","userStories":[]}' > "$dir/tasks/chief/$stem.json"
    else echo '{"project":"t","mergedToMain":"deadbee"}' > "$dir/tasks/chief/completed/$stem.json"
    fi
  done
}
# A DONE row. Carries ✅, so it can never itself read as open.
row()     { printf '| ✅ | a milestone | `chief/%s` @ `deadbee` |\n' "$1" >> "$WORK/$2/ROADMAP.md"; }
# An OPEN row. Deliberately carries no word from the done-marker set.
openrow() { printf '| ⬜ | a milestone | `chief/%s` |\n' "$1" >> "$WORK/$2/ROADMAP.md"; }

# ── (a) Full coverage → pass, and the count is reported rather than assumed ──
fixture covered 10-daemon-core-scaffold 80-daemon-health-and-metrics-routes 144-forge-phase-contract
row 10-daemon-core-scaffold covered
row 80-daemon-health-and-metrics-routes covered
row 144-forge-phase-contract covered
runguard covered || { cat "$LOG"; fail "the guard failed a roadmap that names all 3 completed tasklists"; }
saw 'coverage OK' "the guard did not report the coverage leg as OK"
saw 'all 3 completed tasklists' "the guard did not report the measured count"
saw 'stale SKIPPED' "a roadmap with no open markers did not report the stale leg as skipped"

# ── (b) A completed stem with no row → FAIL, naming it and counting. ─────────
fixture uncovered 10-daemon-core-scaffold 80-daemon-health-and-metrics-routes 144-forge-phase-contract
row 10-daemon-core-scaffold uncovered
row 144-forge-phase-contract uncovered
if runguard uncovered; then cat "$LOG"; fail "the guard passed a roadmap missing a completed tasklist"; fi
saw '80-daemon-health-and-metrics-routes' "the coverage failure does not name the missing stem"
saw 'does not name 1 of the 3' "the coverage failure does not report how many of how many are missing"
saw 'full stem' "the coverage failure does not say what counts as a citation"
grep -qx '  10-daemon-core-scaffold' "$LOG" \
  && { cat "$LOG"; fail "the coverage failure listed a stem the roadmap DOES name"; }

# ── (c) …and it scales: several missing stems are all named, not just the first.
fixture bare 10-daemon-core-scaffold 80-daemon-health-and-metrics-routes 144-forge-phase-contract
if runguard bare; then cat "$LOG"; fail "the guard passed an EMPTY roadmap against 3 completed tasklists"; fi
saw 'does not name 3 of the 3' "the coverage failure does not count every missing stem"
saw '10-daemon-core-scaffold' "the coverage failure omits a missing stem"
saw '144-forge-phase-contract' "the coverage failure omits a missing stem"

# ── (d) STALE: an OPEN row naming a MERGED stem → FAIL. The 2026-09-11 census
# condition, reproduced small: the row names the work and lies about its state.
fixture stale 10-daemon-core-scaffold
openrow 10-daemon-core-scaffold stale
if runguard stale; then cat "$LOG"; fail "the guard passed an OPEN row naming a MERGED tasklist"; fi
saw 'still shows work as OPEN' "the stale failure does not say what is wrong"
saw '10-daemon-core-scaffold' "the stale failure does not name the merged stem"
saw 'coverage OK' "the stale leg ran without the coverage leg having reported first"

# ── (e) …the same row marked done → pass. ────────────────────────────────────
fixture notstale 10-daemon-core-scaffold
row 10-daemon-core-scaffold notstale
openrow 80-nothing-merged-here notstale
runguard notstale || { cat "$LOG"; fail "the guard failed a roadmap whose merged stem is marked done"; }
saw 'stale OK' "the guard did not report the stale leg as OK"

# ── (f) A row may legitimately outlive its tasklist — that is the allowlist, and
# it must be honoured and COUNTED, so an exemption is visible rather than silent.
fixture allowed 10-daemon-core-scaffold
openrow 10-daemon-core-scaffold allowed
printf '# the row tracks a measurement the code cannot close\n10-daemon-core-scaffold\n' \
  > "$WORK/allowed/allow.txt"
runguard allowed || { cat "$LOG"; fail "the guard ignored the allowlist and failed an exempted row"; }
saw 'stale OK' "an allowlisted stem did not leave the stale leg OK"
saw '1 allowlisted' "the guard did not report that an exemption was applied"

# ── (g) A row's status is its FIRST cell. A ✅ row whose LATER cells discuss what
# is still planned is a row being precise, not a row that is stale.
fixture firstcell 10-daemon-core-scaffold
printf '| ✅ | a milestone | `chief/10-daemon-core-scaffold` — the follow-on is ⬜ planned |\n' \
  >> "$WORK/firstcell/ROADMAP.md"
runguard firstcell || { cat "$LOG"; fail "the guard judged a ✅ row by a later cell's ⬜"; }
saw 'stale OK' "a done row mentioning planned follow-on work was treated as stale"

# ── (h) The five record shapes. Only merged work can be stale; work that was
# retired or handed upstream is not stale under an open row, it is accurately open.
fixture shapes 10-merged-by-sha
printf '{"project":"t","mergedToMain":true}\n' \
  > "$WORK/shapes/tasks/chief/completed/20-merged-in-tree.json"
printf '{"project":"t","supersededBy":"90-something-else"}\n' \
  > "$WORK/shapes/tasks/chief/completed/30-retired.json"
printf '{"project":"t","deliveredUpstream":true}\n' \
  > "$WORK/shapes/tasks/chief/completed/40-upstream.json"
printf '{"project":"t","mergedToMain":"superseded@deadbee"}\n' \
  > "$WORK/shapes/tasks/chief/completed/50-superseded-at.json"
for s in 10-merged-by-sha 20-merged-in-tree 30-retired 40-upstream 50-superseded-at; do
  openrow "$s" shapes
done
if runguard shapes; then cat "$LOG"; fail "an OPEN row over a mergedToMain:true record did not fail"; fi
saw '20-merged-in-tree' "mergedToMain:true was not treated as MERGED — it is, and its work is in the tree"
saw '10-merged-by-sha'  "a sha-merged stem under an open row was not reported stale"
notsaw '30-retired'        "a RETIRED tasklist was reported stale — an open row over it is accurate"
notsaw '40-upstream'       "a tasklist DELIVERED UPSTREAM was reported stale"
notsaw '50-superseded-at'  "a superseded@ record was treated as merged"
notsaw 'NOTE —'            "a known record shape was reported as unreadable"

# ── (i) The LEDGER satisfies coverage. The roadmap is the plan; the generated
# ledger is the record, and bookkeeping does not belong in the plan.
fixture ledgered 10-daemon-core-scaffold 80-daemon-health-and-metrics-routes
row 10-daemon-core-scaffold ledgered
printf '| `80-daemon-health-and-metrics-routes` | `deadbee` | merged |\n' > "$WORK/ledgered/ledger.md"
runguard ledgered || { cat "$LOG"; fail "a stem named in the ledger did not satisfy coverage"; }
saw 'coverage OK' "the ledger did not satisfy the coverage leg"
saw 'ledger.md' "the guard did not say it had read the ledger"

# ── (j) …but the ledger is never read for STATUS. It is a generated record and
# has no opinion about what is open; only the roadmap can be stale.
fixture ledgerstatus 10-daemon-core-scaffold
row 10-daemon-core-scaffold ledgerstatus
# An open row over work that has NOT merged, so the stale leg genuinely runs here
# rather than skipping for want of any open marker — otherwise this case would pass
# by never exercising the thing it is about.
openrow 80-nothing-has-merged-under-this ledgerstatus
printf '| ⬜ | `10-daemon-core-scaffold` | a generated line that happens to carry a marker |\n' \
  > "$WORK/ledgerstatus/ledger.md"
runguard ledgerstatus || { cat "$LOG"; fail "a marker inside the generated ledger was read as roadmap status"; }
saw 'stale OK' "the ledger was judged for staleness"
notsaw 'still shows work as OPEN' "a ⬜ inside the generated ledger was reported as roadmap drift"

# ── (k) The PARK leg: a parked tasklist rendered as plain ⬜ backlog → FAIL. ──
fixture parked 10-daemon-core-scaffold --open 110-gated-remote-conflict-resolution
row 10-daemon-core-scaffold parked
cat > "$WORK/parked/tasks/chief/110-gated-remote-conflict-resolution.json" <<'JSON'
{ "project": "t", "parked": true,
  "parkedReason": "unparking it would ship a remote code-execution surface on a phone",
  "userStories": [] }
JSON
printf '| ⬜ | a gated remote conflict-resolution surface | `chief/110-gated-remote-conflict-resolution` |\n' \
  >> "$WORK/parked/ROADMAP.md"
if runguard parked; then cat "$LOG"; fail "the guard passed a PARKED tasklist rendered as plain backlog"; fi
saw '110-gated-remote-conflict-resolution' "the park failure does not name the tasklist"
saw 'PARKED' "the park failure does not say what the row should read"

# ── (l) …the same row, marked → pass. The guard wants the word, not a rewrite. ─
sed -i.bak 's/| ⬜ | a gated/| ⛔ PARKED — SECURITY BOUNDARY | a gated/' "$WORK/parked/ROADMAP.md"
runguard parked || { cat "$LOG"; fail "the guard failed a parked tasklist whose row DOES say PARKED"; }
saw 'park OK' "the guard did not report the park leg as OK"
saw '1 parked tasklist' "the guard did not report how many parked tasklists it checked"

# ── (m) A parked tasklist the roadmap never names at all → FAIL. ─────────────
fixture silent 10-daemon-core-scaffold --open 110-gated-remote-conflict-resolution
row 10-daemon-core-scaffold silent
cat > "$WORK/silent/tasks/chief/110-gated-remote-conflict-resolution.json" <<'JSON'
{ "project": "t", "parked": true, "parkedReason": "a security boundary", "userStories": [] }
JSON
if runguard silent; then cat "$LOG"; fail "the guard passed a parked tasklist the roadmap never names"; fi
saw 'never names it' "the failure does not say the roadmap is silent about the park"
saw 'a security boundary' "the failure does not quote the recorded parkedReason"

# ── (n) EVERY leg reports in one run. A repo with three kinds of drift must not
# discover them one merge at a time.
fixture allthree 10-daemon-core-scaffold 80-daemon-health-and-metrics-routes --open 110-parked-thing
openrow 10-daemon-core-scaffold allthree
cat > "$WORK/allthree/tasks/chief/110-parked-thing.json" <<'JSON'
{ "project": "t", "parked": true, "parkedReason": "a decision, not backlog", "userStories": [] }
JSON
if runguard allthree; then cat "$LOG"; fail "a tree failing all three legs passed"; fi
saw '80-daemon-health-and-metrics-routes' "the coverage leg did not report"
saw 'still shows work as OPEN'            "the stale leg did not report"
saw 'never names it'                      "the park leg did not report"

# ── (o) An unparked open tasklist needs no row. Coverage is about COMPLETED work;
# requiring a row for every in-flight tasklist fires on the branch that adds one.
fixture inflight 10-daemon-core-scaffold --open 150-the-roadmap-has-no-next-step
row 10-daemon-core-scaffold inflight
runguard inflight || { cat "$LOG"; fail "the guard demanded a roadmap row for an OPEN, unparked tasklist"; }
saw 'no tasklist' "the guard did not report that nothing declares itself parked"

# ── (p) No completed/ directory → SKIP: exit 0, loudly, and NEVER as a pass. ──
rm -rf "$WORK/skipme"; mkdir -p "$WORK/skipme"; : > "$WORK/skipme/ROADMAP.md"
runguard skipme || { cat "$LOG"; fail "a tree with no tasks/chief/completed/ made the guard FAIL — it must skip, not break"; }
saw 'ROADMAP TRUTH CHECK SKIPPED' "a missing tasks/chief/completed/ skipped silently"
saw 'NOT a pass' "the skip notice reads like a pass"
notsaw 'coverage OK' "the guard claimed coverage was OK on a run that never measured it"
CHIEF_ROADMAP_FILE="$WORK/skipme/ROADMAP.md" CHIEF_TASKS_DIR="$WORK/skipme/tasks/chief" \
  GITHUB_ACTIONS=true bash "$GUARD" 2>&1 \
  | grep -qF '::warning title=roadmap truth check skipped' \
  || fail "a skipped run raises no CI warning — in CI a skip must be a warning surface, not silence"

# ── (q) No ROADMAP.md at all → the same loud SKIP. ───────────────────────────
rm -rf "$WORK/noroadmap"; mkdir -p "$WORK/noroadmap/tasks/chief/completed"
echo '{"project":"t"}' > "$WORK/noroadmap/tasks/chief/completed/10-daemon-core-scaffold.json"
runguard noroadmap || { cat "$LOG"; fail "a tree with no ROADMAP.md made the guard FAIL — it must skip, not break"; }
saw 'ROADMAP TRUTH CHECK SKIPPED' "a missing ROADMAP.md skipped silently"
saw 'no roadmap at' "the skip does not name what it could not find"

# ── (r) An empty completed/ is a SKIP too, not a vacuous pass over zero stems. ─
fixture nothing
runguard nothing || { cat "$LOG"; fail "an empty completed/ made the guard FAIL"; }
saw 'ROADMAP TRUTH CHECK SKIPPED' "an empty completed/ read as a pass over zero tasklists"

# ── (s) The guard reads and never rewrites. Adding the missing row, and deciding
# whether a row is stale or merely broader, are judgements about what shipped.
BEFORE="$(cat "$WORK/uncovered/ROADMAP.md")"
runguard uncovered
[ "$BEFORE" = "$(cat "$WORK/uncovered/ROADMAP.md")" ] \
  || fail "the guard rewrote the roadmap it was checking — it must only read"

echo 'roadmap-truth guard tests: ok'
