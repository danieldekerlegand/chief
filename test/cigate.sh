#!/usr/bin/env bash
# test/cigate.sh — a DECLARED gate that never ran must be reported, and a gate that
# could not be MEASURED must never read as a pass.
#
# The failure this pins (measured 2026-08-25): every private repository in this
# portfolio had dead CI for an unknown period. All three failures were byte-identical
# and none was a code problem — "The job was not started because recent account
# payments have failed or your spending limit needs to be increased." GitHub Actions
# is free for public repos and billed for private ones, so one account-level block
# killed the gate on every private repo while the public ones kept working and kept
# looking normal. Nothing anywhere said so.
#
# Five fixtures, one per case the report has to tell apart:
#   cg-nocI        no .github/workflows at all      -> NO GATE, and NOT flagged
#   cg-green       a workflow with a passing run    -> RAN AND PASSED, and NOT flagged
#   cg-dead        runs that completed with zero    -> DID NOT RUN  (the billing shape:
#                  steps on every job                  cuneiform run 32944778403)
#   cg-norun       a workflow with no runs ever     -> DID NOT RUN
#   cg-noremote    workflows, no GitHub remote      -> UNKNOWN, never a pass
# plus: `gh` absent entirely -> UNKNOWN; an API that refuses -> UNKNOWN; and a green
# run on a DIFFERENT commit than the one asked about -> DID NOT RUN for that commit.
#
# THE TRIGGER MISMATCH is the second, independent version of the same fault, and the
# one nothing on the network can answer: `vita`'s workflow triggers only on
# `pull_request` and `workflow_dispatch`, chief merges locally and pushes the base
# branch, so no event chief generates could ever start it. Its CI had never run once
# in the repository's history, and tasklist 72 was unparked and merged as
# `auto-verified` on the premise that it had. `gh` cannot tell that apart from a
# brand-new workflow: "no runs" is what both look like, and only the trigger says
# which.
#
# So that half is driven by THE FILE, verbatim — test/fixtures/vita-ci-2026-08-25.yml
# is vita/.github/workflows/ci.yml as it stood on 2026-08-25, copied byte for byte
# (sha256 317fb0bbdcdd2d4289c76e899c98e5573510563df34ea98d26f980e4ac00c498). Around it,
# one fixture per YAML form the `on:` mapping is written in, because the parser is
# textual by design and the forms are where a textual parser goes wrong.
#
# Hermetic: temp git repos, a scripted fake `gh` on PATH serving fixture JSON, its own
# CHIEF_PREFIX. No network, no agent, no ~/.chief access.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/chief-cigate.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
export CHIEF_PREFIX="$WORK/prefix" CHIEF_RUNS="$WORK/runs" CHIEF_REPOS="$WORK/repos/list"
export GIT_AUTHOR_NAME=cg GIT_AUTHOR_EMAIL=cg@test GIT_COMMITTER_NAME=cg GIT_COMMITTER_EMAIL=cg@test

fails=0
fail() { echo "CIGATE FAIL: $*" >&2; fails=$((fails + 1)); }
command -v jq >/dev/null || { echo "CIGATE FAIL: jq required" >&2; exit 1; }

# ── the fake `gh`: fixture JSON keyed by --repo slug, and a refusal when absent ──
# `gh run list` (also for one --workflow, and one --commit) and `gh run view --json jobs`
# are the only calls the module makes. Each list call is noted in calls.
# A slug with no fixture exits 1, which is exactly what an offline/unauthenticated
# gh does — the arm that must produce UNKNOWN rather than a pass.
FIX="$WORK/gh"; mkdir -p "$FIX" "$WORK/bin"
cat > "$WORK/bin/gh" <<'FAKE'
#!/usr/bin/env bash
set -u
slug=""; mode=""; id=""; one=""; sha=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) slug="$2"; shift ;;
    list)   mode=list ;;
    --workflow) one=".$2"; shift ;;
    --commit)   sha="$2"; shift ;;
    view)   mode=view; id="$2"; shift ;;
  esac
  shift
done
case "$mode" in
  list) f="$GH_FIX/$slug.runs$one.json"; echo "$slug$one $sha" >> "$GH_FIX/calls"
        [ ! -f "$f.gone" ] || { echo "HTTP 404: workflow ${one#.} not found on the default branch" >&2; exit 1; }
        [ ! -f "$f.old" ] || [ -z "$sha" ] || { echo "unknown flag: --commit" >&2; exit 1; }
        [ ! -f "$f.gone2" ] || { echo "could not find any workflows named ${one#.}" >&2; exit 1; }
        [ -z "$sha" ] || [ ! -f "$f" ] || { jq --arg s "$sha" 'map(select(.headSha == $s))' "$f"; exit; } ;;
  view) f="$GH_FIX/$slug.jobs.$id.json" ;;
  *)    exit 1 ;;
esac
[ -f "$f" ] || exit 1
cat "$f"
FAKE
chmod +x "$WORK/bin/gh"
export GH_FIX="$FIX"
PATH="$WORK/bin:$PATH"; export PATH

# ── fixture repos ────────────────────────────────────────────────────────────
mkrepo() {  # $1 = name, $2 = remote? (yes/no)
  local d="$WORK/$1"
  mkdir -p "$d"; git -C "$d" init -q
  echo x > "$d/f"; git -C "$d" add -A; git -C "$d" commit -qm init
  [ "$2" = yes ] && git -C "$d" remote add origin "https://github.com/acme/$1.git"
  printf '%s\n' "$d"
}
mkwf() {   # $1 = repo dir, $2 = workflow name
  mkdir -p "$1/.github/workflows"
  printf 'name: %s\non: push\njobs:\n  build:\n    runs-on: ubuntu-latest\n' "$2" > "$1/.github/workflows/ci.yml"
}
run_json() {  # $1 = slug, $2 = conclusion, $3 = headSha, $4 = id
  jq -n --arg c "$2" --arg s "$3" --argjson i "$4" \
    '[{workflowName:"CI",databaseId:$i,status:"completed",conclusion:$c,headSha:$s,createdAt:"2026-08-25T04:00:00Z"}]' \
    > "$FIX/acme/$1.runs.json"
}
mkdir -p "$FIX/acme"

R_NOCI="$(mkrepo cg-noci yes)"
R_GREEN="$(mkrepo cg-green yes)";      mkwf "$R_GREEN" CI
R_DEAD="$(mkrepo cg-dead yes)";        mkwf "$R_DEAD" CI
R_NORUN="$(mkrepo cg-norun yes)";      mkwf "$R_NORUN" CI
R_NOREMOTE="$(mkrepo cg-noremote no)"; mkwf "$R_NOREMOTE" CI

GREEN_SHA="$(git -C "$R_GREEN" rev-parse HEAD)"
run_json cg-green   success  "$GREEN_SHA" 11
run_json cg-dead    failure  deadbeefdeadbeefdeadbeefdeadbeefdeadbeef 22
printf '[]\n' > "$FIX/acme/cg-norun.runs.json"; printf '[]\n' > "$FIX/acme/cg-norun.runs.ci.yml.json"
# The billing shape, verbatim: jobs present, conclusion failure, `steps: []` on
# every one of them. Nothing executed; GitHub still calls the run "completed".
jq -n '{jobs:[{name:"build",status:"completed",conclusion:"failure",steps:[]},
              {name:"test",status:"completed",conclusion:"skipped",steps:[]}]}' > "$FIX/acme/cg-dead.jobs.22.json"

# ── the scan ─────────────────────────────────────────────────────────────────
# shellcheck source=../engine/cigate.sh
. "$ROOT/engine/cigate.sh"

tokof() { printf '%s\n' "$1" | head -1 | cut -f1; }
detof() { printf '%s\n' "$1" | head -1 | cut -f4; }

expect() {  # $1 = label, $2 = expected token, $3 = repo, $4 = sha (may be empty)
  local rows tok
  rows="$(cigate_scan "$3" "${4:-}")"
  tok="$(tokof "$rows")"
  [ "$tok" = "$2" ] || fail "$1: expected '$2', got '$tok' — $(detof "$rows")"
  printf '%s\n' "$rows"
}

# The workflow that shows loops on GitHub is no gate, so having only that one is having none.
mkdir -p "$R_NOCI/.github/workflows"; sed "s/\$/$(printf '\r')/" "$ROOT/.github/workflows/loops.yml" > "$R_NOCI/.github/workflows/loops.yml"
for more in '      - run: npm test' '      - uses: acme/test@v1'; do
  sed '$!s/tracker.mjs comment$/& \&\& npm test/' "$ROOT/.github/workflows/loops.yml" | cigate_only_reports && fail "a loops.yml that also runs the tests was not taken for a gate"
  { cat "$ROOT/.github/workflows/loops.yml"; echo "$more"; } | cigate_only_reports && fail "a loops.yml with '$more' in it was not taken for a gate"
done
rows_noci="$(expect  'no workflows at all'          "$CIGATE_NONE"    "$R_NOCI")"
rows_green="$(expect 'a recent green run'           "$CIGATE_PASSED"  "$R_GREEN")"
rows_dead="$(expect  'runs that never started'      "$CIGATE_DEAD"    "$R_DEAD")"
rows_norun="$(expect 'a workflow with no runs ever' "$CIGATE_DEAD"    "$R_NORUN")"
rows_nore="$(expect  'no GitHub remote'             "$CIGATE_UNKNOWN" "$R_NOREMOTE")"

case "$(detof "$rows_dead")" in
  *"never started"*) ;;
  *) fail "the never-started run is not described as never having started: $(detof "$rows_dead")" ;;
esac
case "$(detof "$rows_norun")" in
  *"no run recorded"*) ;;
  *) fail "a workflow with no runs is not described as having none: $(detof "$rows_norun")" ;;
esac

# ── the two states that are NOT findings must stay out of the findings render ──
[ -z "$(cigate_render "$rows_noci")" ]  || fail "a repo with no CI at all was flagged — that is not a finding"
[ -z "$(cigate_render "$rows_green")" ] || fail "a repo whose gate ran and passed was flagged"
case "$(cigate_render "$rows_dead")" in *"DID NOT RUN"*) ;; *) fail "the dead gate is missing from the findings render" ;; esac
case "$(cigate_render "$rows_nore")" in *"UNKNOWN"*) ;; *) fail "an unmeasurable gate is missing from the findings render" ;; esac

# ── the loud-SKIP discipline: could-not-measure is never a pass ──────────────
# Three independent ways to be unable to measure. Every one must land on UNKNOWN.
# A PATH with every tool the scan needs and NO gh — narrowing to /usr/bin would
# also drop tools the check legitimately depends on, and then this would pass for
# the wrong reason.
mkdir -p "$WORK/nogh"
for t in basename git sed head awk jq cut; do
  p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$WORK/nogh/$t"
done
nogh_rows="$(PATH="$WORK/nogh" cigate_scan "$R_GREEN")"
[ "$(tokof "$nogh_rows")" = "$CIGATE_UNKNOWN" ] \
  || fail "with gh absent the verdict was '$(tokof "$nogh_rows")', not UNKNOWN"
case "$(detof "$nogh_rows")" in *"NOT a pass"*) ;; *) fail "the gh-absent verdict does not say it is not a pass" ;; esac

rm -f "$FIX/acme/cg-green.runs.json"
refuse_rows="$(cigate_scan "$R_GREEN")"
[ "$(tokof "$refuse_rows")" = "$CIGATE_UNKNOWN" ] \
  || fail "an API that refused produced '$(tokof "$refuse_rows")', not UNKNOWN"
run_json cg-green success "$GREEN_SHA" 11

# ── currency: a green run on ANOTHER commit does not cover this one ──────────
stale_rows="$(cigate_scan "$R_GREEN" 0123456789abcdef0123456789abcdef01234567)"
[ "$(tokof "$stale_rows")" = "$CIGATE_DEAD" ] \
  || fail "a green run on a different commit read as '$(tokof "$stale_rows")' for a commit it never tested"
case "$(detof "$stale_rows")" in *"0123456"*) ;; *) fail "the currency finding never names the commit that has no run" ;; esac
[ "$(tokof "$(cigate_scan "$R_GREEN" "$GREEN_SHA")")" = "$CIGATE_PASSED" ] \
  || fail "a green run ON the commit asked about did not read as RAN AND PASSED"

# ── a busy repository: the last runs are not all of this workflow's ──────────
# Three runs are looked at here, all three of them another workflow's.
R_BUSY="$(mkrepo cg-busy yes)"; mkwf "$R_BUSY" CI; BUSY="$(git -C "$R_BUSY" rev-parse HEAD)"; OTHER=1111111111111111111111111111111111111111
runs() { jq -n '[$ARGS.positional[] | split(" ") | {workflowName: .[0], databaseId: (.[3] | tonumber), status: "completed", conclusion: .[1], headSha: .[2], createdAt: "2026-08-25T04:00:00Z"}]' --args -- "$@"; }
busy() {  # $1 = label, $2 = expected token, $3 = sha, $4 = words in the detail, $5 = how often GitHub is asked
  local rows; : > "$FIX/calls"
  rows="$(CIGATE_RUN_LIMIT=3 cigate_scan "$R_BUSY" "$3")"
  [ "$(tokof "$rows")" = "$2" ] || fail "$1: expected '$2', got: $rows"
  case "$(detof "$rows")" in *"$4"*) ;; *) fail "$1: '$4' is not said: $rows" ;; esac
  [ "$(grep -c . "$FIX/calls")" = "$5" ] || fail "$1: GitHub was asked $(grep -c . "$FIX/calls") times, not $5"
}
runs "Nightly success $OTHER 1" "Nightly success $OTHER 2" "Nightly success $OTHER 3" > "$FIX/acme/cg-busy.runs.json"
runs "CI success $OTHER 9" "CI success $BUSY 8" > "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "crowded out, no commit asked about" "$CIGATE_PASSED" "" "passed on 1111111" 2
busy "crowded out, this commit's own run" "$CIGATE_PASSED" "$BUSY" "passed on ${BUSY:0:7}" 2
runs "CI success $OTHER 9" > "$FIX/acme/cg-busy.runs.ci.yml.json"
mv "$FIX/acme/cg-busy.runs.ci.yml.json" "$WORK/away"
busy "no commit asked about, and it is not" "$CIGATE_UNKNOWN" "" "GitHub did not answer" 3; mv "$WORK/away" "$FIX/acme/cg-busy.runs.ci.yml.json"
: > "$FIX/acme/cg-busy.runs.ci.yml.json.old"
busy "a gh too old to ask for one commit" "$CIGATE_UNKNOWN" "$BUSY" "too old" 3; rm "$FIX/acme/cg-busy.runs.ci.yml.json.old"
busy "crowded out, and this commit has none" "$CIGATE_DEAD" "$BUSY" "has no run of its own" 3
printf '[]\n' > "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "crowded out by others, and never ran" "$CIGATE_DEAD" "$BUSY" "no run recorded" 3
rm "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "a second question that is not answered" "$CIGATE_UNKNOWN" "$BUSY" "GitHub did not answer" 3
: > "$FIX/acme/cg-busy.runs.ci.yml.json.gone"
busy "a workflow GitHub does not know" "$CIGATE_DEAD" "" "no run recorded" 3; mv "$FIX/acme/cg-busy.runs.ci.yml.json.gone" "$FIX/acme/cg-busy.runs.ci.yml.json.gone2"
busy "the same, in gh's other words" "$CIGATE_DEAD" "" "no run recorded" 3; rm "$FIX/acme/cg-busy.runs.ci.yml.json.gone2"
# A newer run of another branch does not hide this commit's own, and where the list holds the answer nothing more is asked.
runs "CI failure $OTHER 3" "CI success $BUSY 2" "Nightly success $OTHER 1" > "$FIX/acme/cg-busy.runs.json"
busy "a newer run on another commit" "$CIGATE_PASSED" "$BUSY" "passed on ${BUSY:0:7}" 1
runs "CI success $OTHER 3" "Nightly success $OTHER 2" > "$FIX/acme/cg-busy.runs.json"
busy "a list that is not full holds every run" "$CIGATE_DEAD" "$BUSY" "has no run of its own" 1
runs "Nightly success $OTHER 2" > "$FIX/acme/cg-busy.runs.json"
printf '[]\n' > "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "and one without the workflow has GitHub say that it never ran" "$CIGATE_DEAD" "$BUSY" "no run recorded" 3
runs "CI success $BUSY 2" | jq '.[0].workflowName = "Old name"' > "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "a workflow GitHub still knows by an older name" "$CIGATE_PASSED" "$BUSY" "the run of this commit passed" 2; rm "$FIX/acme/cg-busy.runs.ci.yml.json"
# Of two runs the newer one counts, on this commit and without one.
runs "CI success $OTHER 5" "CI success $BUSY 4" "CI cancelled $BUSY 3" > "$FIX/acme/cg-busy.runs.json"; busy "run again on this commit" "$CIGATE_PASSED" "$BUSY" "the run of this commit passed" 1
runs "CI success $OTHER 5" "CI cancelled $BUSY 4" > "$FIX/acme/cg-busy.runs.json"; busy "the newest of all" "$CIGATE_PASSED" "" "passed on 1111111" 1

# The busy workflow may be this one: its run of an older commit lies behind its own newer ones.
runs "CI success $OTHER 7" "CI cancelled $OTHER 6" "CI success $OTHER 5" > "$FIX/acme/cg-busy.runs.json"; runs "CI failure $OTHER 7" "CI success $BUSY 2" > "$FIX/acme/cg-busy.runs.ci.yml.json"
busy "an older commit, behind a full list of the same workflow" "$CIGATE_PASSED" "$BUSY" "the run of this commit passed" 2; rm "$FIX/acme/cg-busy.runs.ci.yml.json"
runs "CI cancelled $OTHER 5" > "$FIX/acme/cg-busy.runs.json"; busy "another commit's cancelled run" "$CIGATE_DEAD" "$BUSY" "(${BUSY:0:7}) has no run of its own" 1
for n in abc 0 1.5 99999999999999999999 ""; do [ "$(CIGATE_RUN_LIMIT="$n" bash -c '. "$1"; echo "$CIGATE_RUN_LIMIT"' _ "$ROOT/engine/cigate.sh")" = 100 ] || fail "CIGATE_RUN_LIMIT='$n' was taken"; done
busy "a commit that is not here" "$CIGATE_UNKNOWN" abcdef1 "no commit of this checkout" 0
runs "CI failure $OTHER 3" "CI success $BUSY 2" > "$FIX/acme/cg-busy.runs.json"
busy "seven characters, behind a newer run" "$CIGATE_PASSED" "${BUSY:0:7}" "the run of this commit passed on ${BUSY:0:7}" 1
busy "HEAD" "$CIGATE_PASSED" HEAD "the run of this commit passed" 1
runs ".github/workflows/ci.yml success $BUSY 2" > "$FIX/acme/cg-busy.runs.json"
busy "a run that is reported under its file" "$CIGATE_PASSED" "$BUSY" "passed on" 1
while IFS='|' read -r written name; do
  printf 'name: %s\non: push\n' "$written" > "$WORK/named.yml"; [ "$(cigate_workflow_name "$WORK/named.yml")" = "$name" ] || fail "name: $written was read as $(cigate_workflow_name "$WORK/named.yml")"
done <<'N'
CI   # the main gate|CI
"CI" # the main gate|CI
'CI'|CI
C# build|C# build
'it''s # ok'|it's # ok
"say \"hi\""|say "hi"
N
# Another file of the same name: neither answers for the other.
cp "$R_BUSY/.github/workflows/ci.yml" "$R_BUSY/.github/workflows/docs.yml"; runs "CI success $BUSY 2" > "$FIX/acme/cg-busy.runs.json"
runs "CI success $BUSY 2" > "$FIX/acme/cg-busy.runs.ci.yml.json"; printf '[]\n' > "$FIX/acme/cg-busy.runs.docs.yml.json"
[ "$(cigate_scan "$R_BUSY" | cut -f1 | tr '\n' ' ')" = "$CIGATE_PASSED $CIGATE_DEAD " ] || fail "a gate that never ran passed on the run of its namesake: $(cigate_scan "$R_BUSY")"
rm "$R_BUSY/.github/workflows/docs.yml" "$FIX/acme/cg-busy.runs.docs.yml.json"
# An answer is an answer, however long the list and however busy the machine: no pipe is closed early.
jq -n --arg o "$OTHER" '[range(4000) | {workflowName: "Nightly", databaseId: ., status: "completed", conclusion: "success", headSha: $o, createdAt: "2026-08-25T04:00:00Z"}]' > "$FIX/acme/cg-busy.runs.json"
jq 'map(.workflowName = "CI")' "$FIX/acme/cg-busy.runs.json" > "$FIX/acme/cg-busy.runs.ci.yml.json"
[ "$(CIGATE_RUN_LIMIT=4000 cigate_scan "$R_BUSY" | cut -f1)" = "$CIGATE_PASSED" ] || fail "a long list read as no answer: $(CIGATE_RUN_LIMIT=4000 cigate_scan "$R_BUSY")"
rm "$FIX/acme/cg-busy.runs.ci.yml.json"; runs "CI success $OTHER 3" > "$FIX/acme/cg-busy.runs.json"
jq '.[0] |= (.workflowName = "CI" | .status = "in_progress" | .conclusion = "")' "$FIX/acme/cg-busy.runs.json" > "$WORK/j"; mv "$WORK/j" "$FIX/acme/cg-busy.runs.json"
busy "a run that has not finished" "$CIGATE_UNKNOWN" "" "(in_progress, 2026-08-25)" 1
busy "another commit's unfinished run" "$CIGATE_UNKNOWN" "$BUSY" "1111111, is still in flight (in_progress, 2026-08-25) — no verdict yet — the commit here (${BUSY:0:7}) has no run of its own" 1

# ── the CLI: reports, counts, and exits 0 on a finding ───────────────────────
out="$(bash "$ROOT/bin/chief" cigate "$R_DEAD" "$R_GREEN" "$R_NOCI" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || fail "chief cigate exited $rc on a finding — this reports, it never blocks"
case "$out" in *"DID NOT RUN"*) ;; *) fail "chief cigate never names the dead gate: $out" ;; esac
case "$out" in *"1 DID NOT RUN"*) ;; *) fail "chief cigate does not count the states: $out" ;; esac
case "$out" in *"1 RAN AND PASSED"*) ;; *) fail "chief cigate does not count the healthy gate: $out" ;; esac
case "$out" in *"billing"*) ;; *) fail "chief cigate never names the public/private billing asymmetry: $out" ;; esac
case "$out" in *"declare no CI"*) ;; *) fail "chief cigate does not account for the repo that declares no CI: $out" ;; esac
case "$out" in *"cg-noci"*) fail "the no-CI repo was flagged as a finding: $out" ;; esac

# ── the TRIGGER MISMATCH ─────────────────────────────────────────────────────
# Offline and textual: no fake gh is on PATH for any of this, and none is needed.
FX="$ROOT/test/fixtures/vita-ci-2026-08-25.yml"
[ -f "$FX" ] || fail "the vita fixture is missing — the counterfactual cannot run"

# The counterfactual, against the real file. It must report the mismatch, and it
# must report it in the OPERATOR's terms: which trigger the workflow waits for,
# and what chief actually does instead.
vita_detail="$(cigate_trigger_check "$FX" main)"; vita_rc=$?
[ "$vita_rc" -eq 1 ] || fail "vita's workflow as it stood on 2026-08-25 returned rc=$vita_rc, not a mismatch"
case "$vita_detail" in
  *"pull request"*) ;; *) fail "the mismatch never names what the workflow waits for: $vita_detail" ;;
esac
case "$vita_detail" in
  *"pushes main"*) ;; *) fail "the mismatch never names what chief actually does: $vita_detail" ;;
esac
case "$vita_detail" in
  *"on: pull_request, workflow_dispatch"*) ;;
  *) fail "the mismatch never names the triggers it read: $vita_detail" ;;
esac

# Every YAML form of `on:`, and the two ways a `push:` can still be unreachable.
# Expected: fires | mismatch | unreadable.
# The verdict goes in $TRIG_OUT rather than on stdout: a test that PRINTS its
# fixtures buries the one line that matters when it fails.
trig() {  # $1 = label, $2 = expected, $3 = base branch, stdin = the workflow
  local f rc got
  f="$WORK/wf-$1.yml"; cat > "$f"
  TRIG_OUT="$(cigate_trigger_check "$f" "$3")"; rc=$?
  case "$rc" in 0) got=fires ;; 1) got=mismatch ;; *) got=unreadable ;; esac
  [ "$got" = "$2" ] || fail "$1: expected $2, got $got — $TRIG_OUT"
}
TRIG_OUT=""
trig scalar   fires      main <<'Y'
on: push
Y
trig flowseq  fires      main <<'Y'
on: [push, pull_request]
Y
trig blockmap fires      main <<'Y'
name: ci
on:
  push:
    branches: [main]
  pull_request:
Y
trig quoted   mismatch   main <<'Y'
"on":
  - pull_request
Y
trig otherbr  mismatch   main <<'Y'
on:
  push:
    branches:
      - develop
      - 'release/**'
Y
trig ignored  mismatch   main <<'Y'
on:
  push:
    branches-ignore: [main]
Y
trig tagonly  mismatch   main <<'Y'
on:
  push:
    tags: ['v*']
Y
case "$TRIG_OUT" in *"never creates a tag"*) ;; *) fail "a tags-only push is not explained as one: $TRIG_OUT" ;; esac
trig comment  fires      main <<'Y'
# on: pull_request   <- a comment, not a trigger
on:
  push:
Y
trig noon     unreadable main <<'Y'
jobs:
  build:
    runs-on: ubuntu-latest
Y

# The declared base branch is the one chief pushes, so it is the one that decides.
# Same file, two projects: `develop` is dead under a repo based on main and live
# under one that declares develop.
trig ondevelop mismatch main <<'Y'
on:
  push:
    branches: [develop]
Y
trig ondevelop2 fires develop <<'Y'
on:
  push:
    branches: [develop]
Y
mkdir -p "$R_GREEN/.chief"
printf 'CHIEF_BASE_BRANCH="develop"   # not main\n' > "$R_GREEN/.chief/config"
[ "$(cigate_base_branch "$R_GREEN")" = develop ] \
  || fail "a declared CHIEF_BASE_BRANCH is not the branch the trigger check measures against"
rm -rf "$R_GREEN/.chief"
[ "$(cigate_base_branch "$R_GREEN")" = main ] || fail "the base branch does not default to main"

# ── the mismatch through the whole surface: scan, render, CLI ───────────────
# A repo whose ONLY workflow is vita's. gh has no fixture for it, so every network
# answer here is a refusal — which is the point: the finding is measured from the
# file, and a repo where nothing else could be measured is where it matters most.
R_VITA="$(mkrepo cg-vita yes)"
mkdir -p "$R_VITA/.github/workflows"; cp "$FX" "$R_VITA/.github/workflows/ci.yml"
vita_rows="$(cigate_scan "$R_VITA")"
[ "$(tokof "$vita_rows")" = "$CIGATE_DEAD" ] \
  || fail "a workflow chief can never start reads as '$(tokof "$vita_rows")', not DID NOT RUN"
case "$(detof "$vita_rows")" in
  "trigger mismatch: "*) ;;
  *) fail "the mismatch is not tagged so the report can find it again: $(detof "$vita_rows")" ;;
esac
case "$(detof "$vita_rows")" in
  *"not measured"*) ;;
  *) fail "the mismatch row swallowed the unmeasured run verdict instead of keeping it: $(detof "$vita_rows")" ;;
esac
case "$(cigate_render "$vita_rows")" in *"DID NOT RUN"*) ;; *) fail "the mismatch is missing from the findings render" ;; esac

# A green run does NOT clear a mismatch. Someone opening a pull request by hand is
# exactly the reassuring surface this whole tasklist exists to stop trusting.
cp "$FX" "$R_GREEN/.github/workflows/ci.yml"
green_wf_rows="$(cigate_scan "$R_GREEN")"
[ "$(tokof "$green_wf_rows")" = "$CIGATE_DEAD" ] \
  || fail "a passing run on a workflow chief cannot start still read as '$(tokof "$green_wf_rows")'"
case "$(detof "$green_wf_rows")" in
  *"passed on"*) ;; *) fail "the mismatch row threw away the passing run instead of reporting it alongside" ;;
esac
mkwf "$R_GREEN" CI    # back to the reachable workflow for anything after this

out="$(bash "$ROOT/bin/chief" cigate "$R_VITA" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || fail "chief cigate exited $rc on a trigger mismatch — this reports, it never blocks"
case "$out" in *"TRIGGER MISMATCH"*) ;; *) fail "chief cigate does not separate the mismatch from the billing story: $out" ;; esac
case "$out" in *"not in billing"*) ;; *) fail "chief cigate does not say the mismatch has a different fix: $out" ;; esac

# ── THE MERGE RECORD: which gates actually executed ─────────────────────────
# A completed record carrying `mergedToMain` is evidence of a MERGE, not of a
# CHECK. Four tasklists in this portfolio merged against a gate that had never
# executed and all four were found by hand — `vita`'s 72 against a workflow no
# event chief produces could start, three in `amphora` against a verify hook that
# ran one unrelated check and then `exit 0`.
#
# Offline throughout: no fake `gh` is consulted by any of this, and the CI half of
# a record is the TRIGGER verdict only, because nothing on the merge path may make
# a network call.
R_REC="$(mkrepo cg-rec yes)"
mkdir -p "$R_REC/tasks/chief/completed"
cp "$FX" "$R_REC/.github/workflows/ci.yml" 2>/dev/null || {
  mkdir -p "$R_REC/.github/workflows"; cp "$FX" "$R_REC/.github/workflows/ci.yml"; }
git -C "$R_REC" add -A; git -C "$R_REC" commit -qm vita-shape
REC_DEAD_SHA="$(git -C "$R_REC" rev-parse --short HEAD)"
mkwf "$R_REC" CI                                   # a reachable `on: push` workflow
cp "$ROOT/.github/workflows/loops.yml" "$R_REC/.github/workflows/"
git -C "$R_REC" add -A; git -C "$R_REC" commit -qm reachable
REC_LIVE_SHA="$(git -C "$R_REC" rev-parse --short HEAD)"
rec() {  # $1 = stem, $2 = merge sha  -> an UNSTAMPED completed record
  jq -n --arg s "$2" '{project:"cg",branchName:"chief/\($s)",userStories:[],mergedToMain:$s}' \
    > "$R_REC/tasks/chief/completed/$1.json"
}
rec 72-windows-linux-bundles "$REC_DEAD_SHA"
rec 73-something-later       "$REC_LIVE_SHA"

# ── the local half is the `amphora` check ───────────────────────────────────
HOOK="$WORK/verify.sh"; printf 'exit 0\n' > "$HOOK"; chmod +x "$HOOK"
gates() { jq -r "$2" "$R_REC/tasks/chief/completed/$1.json"; }

cigate_stamp_merge_record "$R_REC/tasks/chief/completed/73-something-later.json" "$R_REC" "$REC_LIVE_SHA" "$HOOK" 0
[ "$(gates 73-something-later '.gates["local"].state')" = "$CIGATE_PASSED" ] \
  || fail "a merge gated by a real verify hook was not recorded as RAN AND PASSED"
[ "$(gates 73-something-later '.gates.ci[0].state')" = "$CIGATE_UNKNOWN" ] \
  || fail "whether CI RAN is not measurable on the merge path — it must be recorded UNKNOWN, not passed"
[ "$(gates 73-something-later '.gates.ci | length')" = 1 ] || fail "a merge record counts the workflow that only shows loops as a gate"
[ "$(gates 73-something-later '.userStories | length')" = 0 ] \
  || fail "stamping the gates rewrote the rest of the record"

cigate_stamp_merge_record "$R_REC/tasks/chief/completed/72-windows-linux-bundles.json" "$R_REC" "$REC_DEAD_SHA" "" 0
[ "$(gates 72-windows-linux-bundles '.gates["local"].state')" = "$CIGATE_DEAD" ] \
  || fail "a merge with NO verify hook at all was recorded as a pass — that is the amphora shape"
case "$(gates 72-windows-linux-bundles '.gates["local"].detail')" in
  *"NOTHING checked this merge"*) ;;
  *) fail "the no-gate merge does not say that nothing checked it" ;;
esac

# NO_VERIFY=1 is a merge that was not verified, and is recorded as one.
cp "$R_REC/tasks/chief/completed/73-something-later.json" "$WORK/nv.json"
cigate_stamp_merge_record "$WORK/nv.json" "$R_REC" "$REC_LIVE_SHA" "$HOOK" 1
[ "$(jq -r '.gates["local"].state' "$WORK/nv.json")" = "$CIGATE_DEAD" ] \
  || fail "a merge with NO_VERIFY=1 was recorded as a gate that ran"

# A per-tasklist "verify" array is a gate too, and is read off the record itself.
jq '. + {verify:["true"]}' "$R_REC/tasks/chief/completed/73-something-later.json" > "$WORK/pv.json"
cigate_stamp_merge_record "$WORK/pv.json" "$R_REC" "$REC_LIVE_SHA" "" 0
[ "$(jq -r '.gates["local"].state' "$WORK/pv.json")" = "$CIGATE_PASSED" ] \
  || fail "a tasklist's own verify commands were not counted as the local gate"

# A record that cannot be rewritten is left EXACTLY as it was — never truncated.
printf 'not json at all\n' > "$WORK/broken.json"
cigate_stamp_merge_record "$WORK/broken.json" "$R_REC" "$REC_LIVE_SHA" "$HOOK" 0
[ "$(cat "$WORK/broken.json")" = "not json at all" ] \
  || fail "stamping a record it could not parse damaged the file"

# ── reading it back, including the merges that predate the field ────────────
# 72's record is stamped; 74's is not, and must be RECONSTRUCTED from the workflow
# files as they stood at ITS merge commit. That is the half that answers for the
# four merges this whole module exists because of.
rec 74-predates-the-field "$REC_DEAD_SHA"
rec 75-no-ci-yet "$(git -C "$R_REC" rev-parse --short HEAD~2 2>/dev/null || git -C "$R_REC" rev-parse --short HEAD)"
jq -n '{project:"cg",branchName:"chief/76-x",userStories:[],mergedToMain:"0000000"}' \
  > "$R_REC/tasks/chief/completed/76-not-in-this-checkout.json"

recs="$(cigate_records_report "$R_REC" 1)"
case "$recs" in
  *"74-predates-the-field"*"DID NOT RUN"*"trigger mismatch"*) ;;
  *) fail "a merge that predates the gates field was not reconstructed from the workflow file: $recs" ;;
esac
case "$recs" in
  *"reconstructed from the file at $REC_DEAD_SHA"*) ;;
  *) fail "the reconstruction does not say it was reconstructed, or from where" ;;
esac
case "$recs" in
  *"76-not-in-this-checkout"*"UNKNOWN"*) ;;
  *) fail "a merge sha absent from the checkout was not UNKNOWN — it must never read as a pass" ;;
esac
case "$recs" in
  *"75-no-ci-yet"*"NO GATE DECLARED"*) ;;
  *) fail "a merge made before the repo declared any CI was not reported as declaring none: $recs" ;;
esac
case "$recs" in
  *"72-windows-linux-bundles"*"DID NOT RUN"*"NOTHING checked this merge"*) ;;
  *) fail "the stamped no-gate record does not read back as DID NOT RUN" ;;
esac
case "$recs" in *"merged tasklist(s) in cg-rec"*) ;; *) fail "the records report does not count what it read" ;; esac

# The vocabulary is ONE vocabulary: the record carries tokens, cigate_label names
# them, and a reader must never see a second set of words for the same state.
for st in "$CIGATE_PASSED" "$CIGATE_FAILED" "$CIGATE_DEAD"; do
  case "$(cigate_label "$st")" in "RAN AND PASSED"|"RAN AND FAILED"|"DID NOT RUN") ;;
    *) fail "cigate_label invented a state name for '$st'" ;;
  esac
done

# The CLI, and it still reports rather than blocks.
out="$(bash "$ROOT/bin/chief" cigate --records "$R_REC" 2>&1)"; rc=$?
[ "$rc" -eq 0 ] || fail "chief cigate --records exited $rc on a finding — this reports, it never blocks"
case "$out" in *"DID NOT RUN"*) ;; *) fail "chief cigate --records never names a gate that did not run: $out" ;; esac
case "$out" in *"UNKNOWN is not a pass"*) ;; *) fail "chief cigate --records lets an unmeasured merge read as clean: $out" ;; esac
# --records is OFFLINE, and the DEPENDENCY GATE applies to it too: the same PATH
# carrying only the tools this module is allowed to need, and no `gh` at all.
nogh_out="$(PATH="$WORK/nogh" cigate_records_report "$R_REC" 1 2>&1)"
case "$nogh_out" in *"DID NOT RUN"*) ;; *) fail "the records report needs the network or a tool it may not: $nogh_out" ;; esac
[ "$nogh_out" = "$recs" ] || fail "the records report answered differently with gh absent — it must be entirely offline"

[ "$fails" -eq 0 ] || exit 1
echo "CIGATE PASS — declared-but-dead gates reported (never-started · never-run · not-current); no-CI and green repos not flagged; gh absent, no remote and a refusing API all land on UNKNOWN and never on a pass; vita's 2026-08-25 workflow reports its trigger mismatch offline, in prose, and a passing run does not clear it; a merge record names which gates executed for it, and a merge that predates the field is reconstructed from the workflow files at its own merge commit"
