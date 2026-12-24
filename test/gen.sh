#!/usr/bin/env bash
# test/gen.sh — ROADMAP → TASKLISTS GENERATOR (tasklist 83, US-3).
#
# `chief gen` is the operation an EMBEDDING HOST calls to author tasklists
# programmatically (docs/reference/roadmap-input.md is the published input contract), so the
# things that must not drift are the CONVENTIONS of what it emits and the HONESTY of
# what it rejects. Both are pinned here against one fixture roadmap.
#
# The fixture repo already owns band 07 (pending) and band 41 (retired to
# completed/) — so a correct generator starts at 42, not at 08 and not at 01.
#
#   roadmap.json                                   emitted
#   ─────────────────────────────────────────────  ─────────────────────────────────
#   Foundations / "Widget store schema"            42-widget-store-schema.json
#     (title+description only)                       every optional field defaulted
#   Foundations / "Widget read API"                43-widget-read-api.json
#     deps: sibling slug + <repo>:<stem>             dependsOn 42-… + koine:12-…
#     touches/iters/scope given                      carried through
#   Polish / "Docs & polish!!"                     44-docs-polish.json
#     (punctuation-heavy title)                      slug is filename-safe
#
# Asserted: the band, the filenames, `branchName == chief/<stem>`, no mergedToMain,
# `passes:false`, jq round-trip, sibling-dep resolution, cross-repo dep passthrough,
# the defaults, --dry-run writing nothing, the no-clobber refusal + --force, and the
# rejections (missing title · branch-name dep · unknown field, with --allow-unknown
# downgrading that one to a warning).
#
# Installs the COMMITTED state of this checkout (install.sh git-clones) — commit
# engine changes before trusting a green run.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
export GIT_AUTHOR_NAME=gen GIT_AUTHOR_EMAIL=gen@test GIT_COMMITTER_NAME=gen GIT_COMMITTER_EMAIL=gen@test
export CHIEF_RUNS="$WORK/runs" CHIEF_REPOS="$WORK/repos"   # hermetic: never touch ~/.chief

fail() { echo "GEN FAIL: $*" >&2; exit 1; }
ok()   { echo "  ok — $*"; }

command -v jq  >/dev/null || fail "jq is required"
command -v git >/dev/null || fail "git is required"

# ── 1. Install chief from THIS checkout ───────────────────────────────────────
PREFIX="$WORK/ch"; BIN="$WORK/bin"
CHIEF_REPO="file://$ROOT" CHIEF_VERSION="$(git -C "$ROOT" rev-parse HEAD)" \
  CHIEF_PREFIX="$PREFIX" CHIEF_BINDIR="$BIN" sh "$ROOT/install.sh" >/dev/null || fail "install.sh failed"
CHIEF="$BIN/chief"
[ -x "$CHIEF" ] || fail "shim not installed at $CHIEF"

# ── 2. A project whose bands 07 (pending) and 41 (retired) are already taken ──
REPO="$WORK/repo"; mkdir -p "$REPO"; cd "$REPO" || fail "cannot cd $REPO"
git init -q -b main 2>/dev/null || { git init -q && git checkout -q -b main; }
git commit -q --allow-empty -m init
"$CHIEF" init >/dev/null || fail "chief init failed"
rm -f tasks/chief/example.json
cat > tasks/chief/07-early-work.json <<'JSON'
{ "project":"gen","branchName":"chief/07-early-work","description":"pending work",
  "userStories":[{"id":"US-1","title":"x","acceptanceCriteria":["x"],"passes":false,"notes":""}] }
JSON
cat > tasks/chief/completed/41-old-thing.json <<'JSON'
{ "project":"gen","branchName":"chief/41-old-thing","description":"retired work",
  "mergedToMain":"deadbeef",
  "userStories":[{"id":"US-1","title":"x","acceptanceCriteria":["x"],"passes":true,"notes":""}] }
JSON

# ── 3. The fixture roadmap (the contract shape, docs/reference/roadmap-input.md) ────────
cat > "$WORK/roadmap.json" <<'JSON'
{
  "phases": [
    { "name": "Foundations",
      "items": [
        { "title": "Widget store schema",
          "description": "Create the widgets table and the migration that lands it." },
        { "title": "Widget read API",
          "description": "Serve GET /widgets from the new store.",
          "scope": "Reads only.",
          "deps": ["widget-store-schema", "koine:12-widget-contract"],
          "touches": ["api", "db-schema"],
          "iters": 8 }
      ] },
    { "name": "Polish",
      "items": [
        { "title": "Docs & polish!!",
          "description": "Write the docs." }
      ] }
  ]
}
JSON

# ── 4. --dry-run: emits the plan, writes NOTHING ─────────────────────────────
before="$(ls tasks/chief | sort | tr '\n' ' ')"
dry="$("$CHIEF" gen "$WORK/roadmap.json" --dry-run)" || fail "--dry-run exited non-zero"
[ "$(printf '%s\n' "$dry" | wc -l | tr -d ' ')" = 3 ] || fail "--dry-run: expected 3 NDJSON lines, got: $dry"
printf '%s\n' "$dry" | while IFS= read -r line; do
  jq -e . >/dev/null 2>&1 <<<"$line" || exit 1
done || fail "--dry-run emitted a line that is not valid JSON"
[ "$(printf '%s\n' "$dry" | jq -r -s 'map(.name) | join(",")')" \
  = "42-widget-store-schema,43-widget-read-api,44-docs-polish" ] \
  || fail "--dry-run names wrong: $(printf '%s\n' "$dry" | jq -r -s 'map(.name)|join(",")')"
[ "$(ls tasks/chief | sort | tr '\n' ' ')" = "$before" ] || fail "--dry-run wrote files"
ok "--dry-run emits the plan as NDJSON and writes nothing"

# Stdin ("-") is the same document by another route — a host pipes the roadmap in.
"$CHIEF" gen - --dry-run < "$WORK/roadmap.json" >/dev/null 2>&1 || fail "reading the roadmap from stdin failed"
ok "the roadmap can be piped in on stdin"

# ── 5. Generate for real ─────────────────────────────────────────────────────
"$CHIEF" gen "$WORK/roadmap.json" >"$WORK/gen.log" 2>&1 || { cat "$WORK/gen.log"; fail "chief gen failed"; }
grep -q "band 42..44" "$WORK/gen.log" || { cat "$WORK/gen.log"; fail "the reported band is not 42..44"; }

A="tasks/chief/42-widget-store-schema.json"
B="tasks/chief/43-widget-read-api.json"
C="tasks/chief/44-docs-polish.json"
for f in "$A" "$B" "$C"; do [ -f "$f" ] || fail "not generated: $f"; done
# Non-colliding: nothing landed on 07, on 41, or below the existing max.
[ -f tasks/chief/07-early-work.json ] || fail "the existing 07 tasklist was clobbered"
[ "$(ls tasks/chief/*.json | wc -l | tr -d ' ')" = 4 ] || fail "unexpected tasklist count: $(ls tasks/chief)"
ok "one file per item, numbered 42..44 — above BOTH the pending 07 and the retired 41"

# The tasklist gate, applied to every generated file (CLAUDE.md / .chief/verify.sh).
for f in "$A" "$B" "$C"; do
  jq -e . "$f" >/dev/null 2>&1 || fail "not valid JSON: $f"
  n="$(basename "$f" .json)"
  [ "$(jq -r '.branchName' "$f")" = "chief/$n" ] || fail "$f: branchName != chief/$n"
  [ "$(jq -r 'has("mergedToMain")' "$f")" = false ] || fail "$f: carries mergedToMain"
  [ "$(jq -r '.userStories|length' "$f")" -ge 1 ] || fail "$f: no user stories"
  [ "$(jq -r '[.userStories[]|select(.passes==false)]|length' "$f")" \
    = "$(jq -r '.userStories|length' "$f")" ] || fail "$f: a story does not start passes:false"
  [ "$(jq -r '[.userStories[]|select((.acceptanceCriteria|length)==0)]|length' "$f")" = 0 ] \
    || fail "$f: a story has no acceptance criteria"
  # round-trip: the file IS jq output, so reserialising it must reproduce it exactly
  [ "$(jq . "$f")" = "$(cat "$f")" ] || fail "$f: does not round-trip through jq unchanged"
done
ok "every generated file is schema-valid, gate-clean, and round-trips through jq"

# ── 6. Conventions: deps, defaults, slug ─────────────────────────────────────
[ "$(jq -c '.dependsOn' "$B")" = '["42-widget-store-schema","koine:12-widget-contract"]' ] \
  || fail "B dependsOn wrong: $(jq -c '.dependsOn' "$B")  (sibling slug must resolve, <repo>:<stem> must pass through)"
[ "$(jq -c '.touches' "$B")" = '["api","db-schema"]' ] || fail "B touches wrong"
[ "$(jq -r '.iters' "$B")" = 8 ]                       || fail "B iters wrong"
jq -e '.description | test("Scope: Reads only\\.")' "$B" >/dev/null || fail "B scope not folded into the description"
ok "deps/touches/iters/scope carried through (sibling dep resolved to its generated stem)"

[ "$(jq -c '.dependsOn' "$A")" = '[]' ]  || fail "A dependsOn should default to []"
[ "$(jq -c '.touches' "$A")" = '[]' ]    || fail "A touches should default to []"
[ "$(jq -r '.iters' "$A")" = 5 ]         || fail "A iters should default to 5"
[ "$(jq -r '.parked' "$A")" = false ]    || fail "A parked should be false"
[ "$(jq -r '.userStories[0].title' "$A")" = "Widget store schema" ] || fail "A story title not seeded from the item title"
ok "omitted optional fields take their documented defaults"

# A punctuation-heavy title must still yield a filename/branch-safe slug.
[ "$(jq -r '.branchName' "$C")" = "chief/44-docs-polish" ] || fail "C slug not sanitised: $(jq -r '.branchName' "$C")"
ok "titles are slugified into filename-safe stems"

# ── 7. No clobber without --force (all-or-nothing) ───────────────────────────
# Numbering always comes from the PROJECT tasks dir, so two runs into the same
# staging dir produce the same filenames — the collision case, without disturbing
# the real band.
"$CHIEF" gen "$WORK/roadmap.json" --out "$WORK/stage" >/dev/null 2>&1 || fail "staged generation failed"
[ -f "$WORK/stage/45-widget-store-schema.json" ] \
  || fail "--out did not stage the batch (or the band moved): $(ls "$WORK/stage" 2>&1)"
[ "$(ls tasks/chief/*.json | wc -l | tr -d ' ')" = 4 ] || fail "--out wrote into the project tasks dir"
ok "--out stages elsewhere while the band still comes from the project tasks dir"

rm -f "$WORK/stage/46-widget-read-api.json"     # only ONE target exists now…
"$CHIEF" gen "$WORK/roadmap.json" --out "$WORK/stage" >"$WORK/clobber.log" 2>&1 \
  && fail "regenerating over an existing file should have failed"
grep -q "refusing to overwrite" "$WORK/clobber.log" || { cat "$WORK/clobber.log"; fail "no refusal message"; }
[ -f "$WORK/stage/46-widget-read-api.json" ] && fail "the refused batch still wrote a file (must be all-or-nothing)"
ok "one existing target refuses the WHOLE batch — a partial batch never lands"

"$CHIEF" gen "$WORK/roadmap.json" --out "$WORK/stage" --force >/dev/null 2>&1 \
  || fail "--force did not overwrite"
[ -f "$WORK/stage/46-widget-read-api.json" ] || fail "--force did not write the batch"
ok "--force overwrites"

# ── 8. Rejections — the contract is enforced, not assumed ────────────────────
reject() {  # $1 = label, $2 = roadmap JSON, $3 = expected substring
  printf '%s' "$2" > "$WORK/bad.json"
  out="$("$CHIEF" gen "$WORK/bad.json" --dry-run 2>&1)"; rc=$?
  [ "$rc" = 2 ] || fail "$1: expected exit 2, got $rc — $out"
  grep -q "$3" <<<"$out" || fail "$1: message did not mention '$3' — $out"
  ok "rejected: $1"
}
reject "an item with no title" \
  '{"phases":[{"name":"P","items":[{"description":"d"}]}]}' \
  '"title" is required'
reject "a dep given as a branch name" \
  '{"phases":[{"name":"P","items":[{"title":"T","description":"d","deps":["chief/41-old-thing"]}]}]}' \
  'never a branch name'
reject "a dep given as a filename" \
  '{"phases":[{"name":"P","items":[{"title":"T","description":"d","deps":["41-old-thing.json"]}]}]}' \
  'MINUS .json'
reject "an unknown item field" \
  '{"phases":[{"name":"P","items":[{"title":"T","description":"d","touched":["api"]}]}]}' \
  'unknown field "touched"'
reject "an unknown top-level field" \
  '{"version":1,"phases":[{"name":"P","items":[{"title":"T","description":"d"}]}]}' \
  'unknown field "version"'
reject "a document with no phases" \
  '{"items":[]}' \
  'phases'

# ── 9. Dependencies that can never be met ────────────────────────────────────
items() { jq -nc --args '{phases: [{name: "P", items: [$ARGS.positional[] | split("|") | {title: .[0], description: "d"} + (if .[1] then {deps: (.[1] | split(","))} else {} end)]}]}' -- "$@"; }
mkdir -p "$WORK/up/.chief" "$WORK/up/tasks/chief/completed"; : > "$WORK/up/.chief/config"
echo '{"mergedToMain":"abc"}' > "$WORK/up/tasks/chief/completed/10-there.json"; echo '{}' > "$WORK/up/tasks/chief/completed/11-gone.json"; echo '{}' > "$WORK/up/tasks/chief/12-soon.json"
echo '{"branchName":"chief/40-dropped"}' > tasks/chief/completed/40-dropped.json
reject "an item that waits for itself"  "$(items 'One|one')"                       'items\[0\].deps\[0\]: "one" — is this item itself'
reject "two items that wait for each other" "$(items 'One|two' 'Two|one' 'Three|one')" '45-one → 46-two → 45-one'
[ "$(grep -c 'phases\[0\]' <<<"$out")" = 2 ] || fail "only the two deps of the circle are to be named: $out"
reject "circles and names nobody has, all at once" "$(items 'One|41-old-thing,three' 'Two|one' 'Three|two' 'Four|five' 'Five|six,four' 'Six|nobody,Two')" '45-one → 47-three → 46-two → 45-one'
[ "$(grep -c 'phases\[0\]' <<<"$out")" = 7 ] && grep -q '"four" — waits' <<<"$out" && grep -q 'items\[5\].deps\[0\]: "nobody" — names no item' <<<"$out" && grep -q '"Two" — .*did you mean "two"' <<<"$out" \
  || fail "not every dep that can never be met was named once: $out"
reject "a tasklist that was retired unmerged"  "$(items 'One|40-dropped')"         'retired without being merged'
reject "a tasklist another repo does not have" "$(items "One|$WORK/up:13-typo")"   'has no tasklist "13-typo"'
reject "one that another repo retired"         "$(items "One|../up:11-gone")"      'retired without being merged'
items 'One|two' 'Two|one' > "$WORK/bad.json"; before="$(ls tasks/chief)"
"$CHIEF" gen "$WORK/bad.json" >/dev/null 2>&1; [ "$?" = 2 ] && [ "$(ls tasks/chief)" = "$before" ] || fail "a circle was written"

# What can be met passes: a chain, a diamond, an item that comes later, the full name, pending and merged work.
items 'One|three, 07-early-work' 'Two|one,41-old-thing' 'Three' 'Four|two,one,46-two' "Five|../up:10-there,../up:12-soon,nowhere:1-x" > "$WORK/good.json"
out="$("$CHIEF" gen "$WORK/good.json" --dry-run 2>"$WORK/warn.log")" || { cat "$WORK/warn.log"; fail "deps that can be met were refused"; }
[ "$(jq -sc 'map(.tasklist.dependsOn)' <<<"$out")" = '[["47-three","07-early-work"],["45-one","41-old-thing"],[],["46-two","45-one","46-two"],["../up:10-there","../up:12-soon","nowhere:1-x"]]' ] || fail "deps came out changed: $out"
[ "$(jq -sc 'map(keys) | unique' <<<"$out")" = '[["name","path","tasklist"]]' ] || fail "the dry run emits other keys: $out"
grep -A1 'not checked' "$WORK/warn.log" | grep -q 'nowhere:1-x' || { cat "$WORK/warn.log"; fail "an unchecked repo was not noted"; }
# This repository by its own name is this repository, and what the shell exports decides nothing.
echo "$REPO" > "$WORK/reg"; echo "$WORK/up" >> "$WORK/reg"; echo '{"branchName":' > tasks/chief/completed/39-torn.json
items 'One|repo:46-two' 'Two|repo:41-old-thing,up:10-there,41-old-thing' > "$WORK/good.json"
( export REPO=org/name TASKS_REL=x COMPLETED=/nowhere CHIEF_REPOS="$WORK/reg"; "$CHIEF" gen "$WORK/good.json" --dry-run ) >"$WORK/out" 2>"$WORK/warn.log" && [ ! -s "$WORK/warn.log" ] || { cat "$WORK/warn.log"; fail "this repository's own name, or an exported REPO"; }
[ "$(jq -sc 'map(.tasklist.dependsOn[0])' "$WORK/out")" = '["repo:46-two","repo:41-old-thing"]' ] || fail "a dep on this repository by name came out changed"
CHIEF_REPOS="$WORK/reg" reject "a circle through this repository's own name" "$(items 'One|repo:46-two,up:13-x,up:13-x' 'Two|one,39-torn')" '"repo:46-two" — waits for this item in turn: 45-one → 46-two → 45-one'
[ "$(grep -c 'phases\[0\]' <<<"$out")" = 5 ] && grep -q '39-torn" — its record cannot be read' <<<"$out" || fail "not each dep once: $out"
echo '{"branchName":"chief/08-waits","dependsOn":["46-two"]}' > tasks/chief/08-waits.json
reject "a circle through a pending tasklist" "$(items 'One' 'Two|08-waits')" '46-two → 08-waits → 46-two; leave out one'
echo '{"branchName":"chief/08-waits","dependsOn":["repo:46-two"]}' > tasks/chief/08-waits.json
CHIEF_REPOS="$WORK/reg" reject "the same, by this repository's own name" "$(items 'One' 'Two|08-waits')" '46-two → 08-waits → 46-two'; rm tasks/chief/08-waits.json
ring=(); for i in {2..20}; do ring+=("I$i|i$((i - 1))"); done
reject "a long circle, shown by its ends" "$(items 'I1|i20' "${ring[@]}")" '→ … 11 more … →'
mkdir -p "$WORK/sp ace/.chief" "$WORK/sp ace/tasks/chief"; : > "$WORK/sp ace/.chief/config"
(cd "$WORK/sp ace"; reject "this project's own name with a space" "$(items 'One|../sp ace:02-two' 'Two')" 'takes a space for the end of a dep') || exit 1
# Merged, with the pending file still there: whatever that file waits for holds nobody up.
echo '{"mergedToMain":"abc"}' > tasks/chief/completed/37-both.json; echo '{"dependsOn":["46-two"]}' > tasks/chief/37-both.json
items 'One' 'Two|37-both' > "$WORK/good.json"; "$CHIEF" gen "$WORK/good.json" --dry-run >/dev/null 2>&1 || fail "merged work was taken for a part of a circle"; rm tasks/chief/37-both.json
reject "a repo path with a space" "$(items 'One|../sp ace:10-a,one')" 'takes a space for the end of a dep'; grep -q 'is this item itself' <<<"$out" || fail "a space hid the rest: $out"
reject "a name like no other" "$(items 'One|nobody')" 'the slug of another item'; ! grep -q 'did you mean' <<<"$out" || fail "a wild guess: $out"
git worktree add -q "$WORK/tree" 2>/dev/null; mkdir -p "$WORK/tree/.chief" "$WORK/tree/tasks/chief" "$WORK/tree/sub/.chief"; : > "$WORK/tree/.chief/config"
echo '{"mergedToMain":"abc"}' > tasks/chief/completed/38-later.json; echo "$WORK/bare" >> "$WORK/reg"; mkdir -p "$WORK/bare/.chief" "$WORK/bare/tasks/chief"; : > "$WORK/bare/.chief/config"
items 'One|bare:02-two' 'Two' > "$WORK/good.json"; (cd "$WORK/bare"; CHIEF_REPOS="$WORK/reg" "$CHIEF" gen "$WORK/good.json" --dry-run >/dev/null) || fail "this project's own name without git"
GIT_DIR="$REPO/.git" CHIEF_REPOS="$WORK/reg" reject "another repo, with GIT_DIR exported" "$(items 'One|up:07-early-work')" 'has no tasklist "07-early-work"'
items 'One|repo:02-two' 'Two|repo:38-later' > "$WORK/good.json"; (cd "$WORK/tree"; CHIEF_REPOS="$WORK/reg" "$CHIEF" gen "$WORK/good.json" --dry-run >/dev/null) || fail "this repository's own name in a worktree"
(cd "$WORK/tree"; reject "merged work that a worktree does not have yet" "$(items 'One|38-later')" "is in .*/repo and not in this worktree yet") || exit 1
printf '%s' "$(items 'One|./sub:02-two' 'Two')" > "$WORK/bad.json"; (cd "$WORK/tree"; "$CHIEF" gen "$WORK/bad.json" --dry-run >/dev/null 2>&1) && fail "another project of the same repository passed for this one"
reject "a dep of two lines" '{"phases":[{"name":"P","items":[{"title":"T","description":"d","deps":["a\nb"]}]}]}' 'one name on one line'
items 'One|46-widget-read-api' > "$WORK/good.json"; "$CHIEF" gen "$WORK/good.json" --out "$WORK/stage" --dry-run >/dev/null 2>&1 || fail "a staged tasklist was refused"
ok "circles and names that nothing has are refused at once, and everything that can be met passes"

# --allow-unknown downgrades exactly that class to a warning and still generates.
printf '%s' '{"version":1,"phases":[{"name":"P","items":[{"title":"Extra field item","description":"d","touched":["api"]}]}]}' > "$WORK/unknown.json"
out="$("$CHIEF" gen "$WORK/unknown.json" --dry-run --allow-unknown 2>"$WORK/warn.log")" \
  || { cat "$WORK/warn.log"; fail "--allow-unknown should still generate"; }
grep -q "warning" "$WORK/warn.log" || { cat "$WORK/warn.log"; fail "--allow-unknown did not warn"; }
[ "$(jq -r '.name' <<<"$out")" = "45-extra-field-item" ] || fail "--allow-unknown emitted the wrong plan: $out"
ok "--allow-unknown warns instead of failing, and the unknown field is not smuggled in"

# A roadmap that is not JSON at all fails loudly rather than emitting a half-batch.
printf 'not json' > "$WORK/bad.json"
"$CHIEF" gen "$WORK/bad.json" --dry-run >/dev/null 2>&1 && fail "invalid JSON should not generate"
ok "a non-JSON roadmap is refused"

echo "GEN OK — the roadmap contract generates conventional, gate-clean tasklists"
