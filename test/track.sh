#!/usr/bin/env bash
# test/track.sh — `chief track`: one CLI for every repo's README tracker, and the drift
# gate that keeps each repo's vendored renderer byte-identical to chief's.
#
#   PART A  every subcommand, run from a SUBDIRECTORY of a repo that has never seen
#           `chief init`, lands in that repo's state, README and bars.
#   PART B  a refused command changes nothing. The state is written before the README, so
#           a check made only at render time would leave a file no later command can load.
#   PART C  drift: absent is reported and allowed, one changed byte fails, `vendor` repairs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "TRACK FAIL: $*" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "TRACK SKIP — node not installed"; exit 0; }

REPO="$WORK/repo"; STATE="$REPO/.github/roadmap/roadmap.json"; COPY="$REPO/scripts/roadmap-tracker.mjs"
mkdir -p "$REPO/.github/roadmap/shots" "$REPO/src/deep"
git -C "$REPO" init -q
printf '# fixture\n\nOne paragraph.\n\n## Usage\n' > "$REPO/README.md"
printf 'jpeg' > "$REPO/.github/roadmap/shots/a.jpg"
cat > "$STATE" <<'JSON'
{"schemaVersion": "chief.readme-tracker/v0", "project": "fixture",
 "waves": [{"id": 1, "theme": "First"}],
 "items": [{"id": "one", "wave": 1, "title": "Item one", "status": "todo"}], "loops": []}
JSON
track() { ( cd "$REPO/src/deep" && "$ROOT/bin/chief" track "$@" ); }
state() { jq -r "$1" "$STATE"; }

# ── PART A ───────────────────────────────────────────────────────────────────
track >/dev/null || fail "PART A · render"
grep -q '^\*\*0 of 1 items done\*\*' "$REPO/README.md" || fail "PART A · the README section was not rendered"
grep -q '^## Usage$' "$REPO/README.md" || fail "PART A · rendering lost the rest of the README"
[ -s "$REPO/.github/roadmap/wave-1.svg" ] || fail "PART A · no bar was drawn"
track add two --wave 1 --title 'Item two' --target 9 >/dev/null || fail "PART A · add"
track round two --score 7 --blockers 0 --majors 2 --note 'first' >/dev/null || fail "PART A · round"
track set one 'done' --note 'landed' >/dev/null || fail "PART A · set"
track loop lane --status active --item two --round 1 --summary 'working' >/dev/null || fail "PART A · loop"
track shot two --before .github/roadmap/shots/a.jpg --caption 'was' >/dev/null || fail "PART A · shot"
[ "$(state '[.schemaVersion, .items[0].status, .items[1].status, .items[1].rounds[0].score, .items[1].target, .loops[0].item, .items[1].shots[0].caption] | join(" ")')" \
  = 'chief.readme-tracker/v1 done in-progress 7 9 two was' ] || fail "PART A · the state does not hold what the commands said: $(cat "$STATE")"
track --check 2>/dev/null || fail "PART A · a freshly rendered tracker reads as stale"
sed -i.bak 's/Item two/Item 2/' "$REPO/README.md"
track --check 2>/dev/null && fail "PART A · a hand-edited section passed --check"
track >/dev/null
echo "  ok   PART A — every subcommand, from a subdirectory of a repo chief never initialised"

# ── PART B ───────────────────────────────────────────────────────────────────
before="$(cksum < "$STATE")"
refused() { track "$@" >/dev/null 2>&1 && fail "PART B · accepted: $*"; [ "$(cksum < "$STATE")" = "$before" ] || fail "PART B · refused but WRITTEN: $*"; }
refused set one finished
refused set nobody 'done'
refused round two --score 11
refused round two --score 8 --blocker 1
refused loop other --summary 'no status'
refused loop lane --item nobody
refused add one --wave 1 --title 'duplicate'
refused add three --wave 7 --title 'no such wave'
refused shot two --after missing.jpg
refused frobnicate
( cd "$WORK" && "$ROOT/bin/chief" track ) >/dev/null 2>&1 && fail "PART B · rendered outside a git repository"
echo "  ok   PART B — ten refusals, and the state never moved"

# ── PART C ───────────────────────────────────────────────────────────────────
track --check 2>&1 | grep -q 'no vendored renderer' || fail "PART C · an absent copy was not reported"
track vendor >/dev/null || fail "PART C · vendor"
cmp -s "$ROOT/scripts/roadmap-tracker.mjs" "$COPY" || fail "PART C · the vendored copy is not byte-identical"
node "$COPY" --check || fail "PART C · the vendored copy does not run on its own"
track --check || fail "PART C · an identical copy reads as drift"
printf ' ' >> "$COPY"
track --check >"$WORK/out" 2>&1 && fail "PART C · one changed byte passed the drift gate"
grep -q 'chief track vendor' "$WORK/out" || fail "PART C · the drift report does not name its fix"
track set two review 2>&1 | grep -q 'drifted' || fail "PART C · a write beside a drifted copy was silent"
track vendor >/dev/null; track --check || fail "PART C · vendor did not repair the drift"
# chief's own checkout holds the ORIGINAL: an older installed chief must neither call it
# drift nor replace it with its own copy.
mkdir -p "$REPO/engine"; : > "$REPO/engine/driver.sh"; printf ' ' >> "$COPY"
track --check || fail "PART C · chief's own checkout reads as drift"
track vendor >/dev/null 2>&1 && fail "PART C · vendor overwrote the original in chief's own checkout"
cmp -s "$ROOT/scripts/roadmap-tracker.mjs" "$COPY" && fail "PART C · the original was replaced"
echo "  ok   PART C — absent is reported, one byte is drift, vendor repairs it"

echo "TRACK PASS — one CLI drives any repo's tracker, refusals write nothing, and a drifted copy fails"
