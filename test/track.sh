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
# A PNG header is all the importer reads: 8 bytes of magic, the IHDR length and name, the width.
png() { printf '\211PNG\r\n\032\n\0\0\0\rIHDR\0\0%b\0\0\0\1\10\2\0\0\0IEND' "$1"; }
png '\003\040' > "$WORK/small.png"          # 800 px
png '\013\270' > "$WORK/wide.png"           # 3000 px
cat > "$STATE" <<'JSON'
{"schemaVersion": "chief.readme-tracker/v0", "project": "fixture",
 "waves": [{"id": 1, "theme": "First"}],
 "items": [{"id": "one", "wave": 1, "title": "Item one", "status": "todo"}], "loops": []}
JSON
# grep -q leaves at the first match, and what writes to it then fails; this one reads to the end.
has() { local all; all="$(cat)"; grep "$@" <<<"$all"; }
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
track shot two --before "$WORK/small.png" --caption 'was' >/dev/null || fail "PART A · shot"
[ "$(state '[.schemaVersion, .items[0].status, .items[1].status, .items[1].rounds[0].score, .items[1].target, .loops[0].item, .items[1].shots[0].caption] | join(" ")')" \
  = 'chief.readme-tracker/v1 done in-progress 7 9 two was' ] || fail "PART A · the state does not hold what the commands said: $(cat "$STATE")"
SHOT="$REPO/$(state '.items[1].shots[0].before')"
case "$SHOT" in "$REPO/.github/roadmap/shots/two/"*-before.png) cmp -s "$SHOT" "$WORK/small.png" ;; *) false ;; esac \
  || fail "PART A · the shot was not brought into the repository: $SHOT"
( cd "$REPO/src/deep" && cp "$WORK/small.png" here.png && "$ROOT/bin/chief" track shot two --after here.png >/dev/null ) || fail "PART A · a path relative to where the command was typed"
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
printf 'not an image' > "$WORK/text.png"; refused shot two --after "$WORK/text.png"
refused add 'a b' --wave 1 --title 'an id with a space'
refused add '' --wave 1 --title 'no id'
refused loop '' --status active
refused round two --note --majors 1
refused frobnicate
( cd "$WORK" && "$ROOT/bin/chief" track ) >/dev/null 2>&1 && fail "PART B · rendered outside a git repository"
echo "  ok   PART B — every refusal, and the state never moved"

# ── PART D ── what the README holds outside the section, and what a value may not do ──
cp "$REPO/README.md" "$WORK/readme"; before="$(cksum < "$STATE")"
printf '# x\n\n<!-- roadmap:start -->\n\nAn introduction.\n' > "$REPO/README.md"
refused set two review
grep -q '^An introduction\.$' "$REPO/README.md" || fail "PART D · an unclosed marker cost the README its text"
printf '# x\n\nIt writes between <!-- roadmap:start --> and <!-- roadmap:end -->.\n' > "$REPO/README.md"
track >/dev/null || fail "PART D · markers quoted in a sentence"
grep -qF 'It writes between <!-- roadmap:start --> and <!-- roadmap:end -->.' "$REPO/README.md" || fail "PART D · a sentence about the markers was overwritten"
cp "$WORK/readme" "$REPO/README.md"
track add trap --wave 1 --title 'Ends <!-- roadmap:end --> | </details>
twice' --category 'a|b' --status decision >/dev/null || fail "PART D · a hostile title"
track >/dev/null; track --check 2>/dev/null || fail "PART D · a title holding the end marker never settles"
grep -cx '<!-- roadmap:end -->' "$REPO/README.md" | has -qx 1 || fail "PART D · a value closed the section"
grep -F '| `trap` |' "$REPO/README.md" | sed 's/\\|//g' | tr -cd '|' | has -qx '|||||||' || fail "PART D · a value added a table column"
grep -c '</details>' "$REPO/README.md" | has -qx 1 || fail "PART D · a value closed the item list"
# A first render never lands inside a code block.
FENCED="$WORK/fenced"; mkdir -p "$FENCED"; git -C "$FENCED" init -q
for readme in '<h1>Tool</h1>\n\n```bash\n# Install it\nnpm i\n```\n' '# Tool\n```bash\nnpm i\n\nnpm start\n```\n'; do
  rm -rf "$FENCED/.github"; mkdir -p "$FENCED/.github/roadmap"; cp "$STATE" "$FENCED/.github/roadmap/"; printf "$readme" > "$FENCED/README.md"
  ( cd "$FENCED" && "$ROOT/bin/chief" track >/dev/null 2>&1 ) || fail "PART D · a first render"
  sed '/^<!-- roadmap:start/,/^<!-- roadmap:end/d' "$FENCED/README.md" | grep -A9 '^```bash$' | grep -v '^$' | tail -n +2 | has -q '```' || fail "PART D · no fence left"
  awk '/^```/ { f = !f } /^<!-- roadmap:start/ { exit f }' "$FENCED/README.md" || fail "PART D · the section landed inside a code block"
done
# Markers quoted in an example are not the section's own, before the first render or after it.
rm -rf "$FENCED/.github"; mkdir -p "$FENCED/.github/roadmap"; jq '.items[0].title = "Run `track set <id>` in <b>"' "$STATE" > "$FENCED/.github/roadmap/roadmap.json"
printf '# Tool\n\nIntro.\n\n```\n<!-- roadmap:start -->\nKEEP ME\n<!-- roadmap:end -->\n```\n' > "$FENCED/README.md"; : > "$FENCED/README.md.999003.part"
for _ in 1 2; do ( cd "$FENCED" && "$ROOT/bin/chief" track >/dev/null 2>&1 ) || fail "PART D · markers in an example"; done
grep -qx 'KEEP ME' "$FENCED/README.md" && [ "$(grep -cx '<!-- roadmap:start -->' "$FENCED/README.md")" = 2 ] || fail "PART D · an example was taken for the section"
grep -qF 'Run `track set <id>` in &lt;b>' "$FENCED/README.md" || fail "PART D · a code span is not shown as typed"
[ ! -e "$FENCED/README.md.999003.part" ] || fail "PART D · a killed writer's part file was left for good"
grep -qF 'Tick \`' "$FENCED/README.md" && fail "PART D · fixture"
jq '.items[0] += {title: "Tick ` here", note: "`<id>`"}' "$STATE" > "$FENCED/.github/roadmap/roadmap.json"; ( cd "$FENCED" && "$ROOT/bin/chief" track >/dev/null 2>&1 )
grep -qF 'Tick \` here<br>*`<id>`*' "$FENCED/README.md" || fail "PART D · a stray backtick paired with the note's"
printf '# M\374ller\n' > "$FENCED/README.md"; n="$(cksum < "$FENCED/README.md")"
( cd "$FENCED" && "$ROOT/bin/chief" track >/dev/null 2>&1 ) && fail "PART D · rendered into a README that is not UTF-8"
[ "$n" = "$(cksum < "$FENCED/README.md")" ] || fail "PART D · a README that is not UTF-8 was damaged"
# A bar that cannot be written leaves the state, the README and the directory as they were.
mv "$REPO/.github/roadmap/overall.svg" "$WORK/overall.svg"; mkdir "$REPO/.github/roadmap/overall.svg"; before="$(cksum < "$STATE")"
( refused set one todo ) || exit 1
[ -z "$(find "$REPO" -name '*.part')" ] || fail "PART D · a failed write left a part file"
rmdir "$REPO/.github/roadmap/overall.svg"; mv "$WORK/overall.svg" "$REPO/.github/roadmap/overall.svg"
echo "  ok   PART D — text outside the section survives, and values stay values"

# ── PART E ── several lanes, one file ────────────────────────────────────────
pids=""; for n in 1 2 3 4 5 6 7 8 9 10 11 12; do track add "lane-$n" --wave 1 --title "By lane $n" >/dev/null & pids="$pids $!"; done
for p in $pids; do wait "$p" || fail "PART E · a concurrent writer failed"; done
[ "$(state '[.items[] | select(.id | startswith("lane-"))] | length')" = 12 ] || fail "PART E · concurrent writers lost each other's items"
track --check 2>/dev/null || fail "PART E · the README is not the last writer's"
# A writer that died holding the lock, or while clearing one, stops nobody.
LOCK="$(git -C "$REPO" rev-parse --absolute-git-dir)/roadmap-tracker.lock"
printf 999003 > "$LOCK"; printf 999003 > "$LOCK.breaking"; touch -t 202001010000 "$LOCK.breaking"
pids=""; for n in 1 2 3 4 5 6; do TMPDIR="$WORK" track add "late-$n" --wave 1 --title "Late $n" >/dev/null & pids="$pids $!"; done
for p in $pids; do wait "$p" || fail "PART E · a dead writer's lock was not cleared"; done
[ "$(state '[.items[] | select(.id | startswith("late-"))] | length')" = 6 ] || fail "PART E · clearing a dead lock lost an item"
[ -z "$(ls "$LOCK"* 2>/dev/null)" ] || fail "PART E · a lock was left behind"
# The holder finishes and another writer takes the lock while a waiter is still looking at the first
# one: the waiter must not clear the new one. This `ps` makes the swap at exactly that moment,
# and once: a file that is written again is empty for an instant, and the check below may read it then.
sleep 120 & A=$!; sleep 120 & B=$!; mkdir -p "$WORK/swap"; printf '%s' "$A" > "$LOCK"
cat > "$WORK/swap/ps" <<SH
#!/usr/bin/env bash
echo x >> "$WORK/looks"
[ "\$(wc -l < "$WORK/looks")" -ne 2 ] || printf '%s' "$B" > "$LOCK"
for pid in "\$@"; do :; done
[ "\$pid" != "$A" ] || echo Z
SH
chmod +x "$WORK/swap/ps"
( PATH="$WORK/swap:$PATH"; track add swapped --wave 1 --title Swapped >/dev/null ) & waiter=$!
for _ in $(seq 600); do [ "$(cat "$WORK/looks" 2>/dev/null | wc -l)" -lt 3 ] || break; kill -0 "$waiter" 2>/dev/null || break; sleep 0.1; done
[ "$(cat "$WORK/looks" 2>/dev/null | wc -l)" -ge 3 ] || fail "PART E · the waiter stopped looking, or this machine stalled for a minute: lock $(cat "$LOCK" 2>/dev/null), first $A, second $B"
[ "$(cat "$LOCK" 2>/dev/null)" = "$B" ] || fail "PART E · a waiter cleared a lock somebody had just taken"
rm -f "$LOCK"; kill "$A" "$B"; wait "$waiter" || fail "PART E · the waiter never got its turn"
echo "  ok   PART E — twelve writers at once, twelve items"

# ── PART F ── a screenshot wider than a README shows is shrunk ───────────────
mkdir -p "$WORK/bin"
printf '#!/usr/bin/env bash\nfor to in "$@"; do :; done\ncp "%s/small.png" "$to"\n' "$WORK" > "$WORK/bin/sips"; chmod +x "$WORK/bin/sips"
( PATH="$WORK/bin:$PATH"; track shot two --after "$WORK/wide.png" >/dev/null ) || fail "PART F · a wide image"
case "$(state '.items[1].shots[-1].after')" in *-after.jpg) ;; *) fail "PART F · the wide image was stored as it came" ;; esac
printf '#!/bin/sh\nexit 1\n' > "$WORK/bin/sips"; before="$(cksum < "$STATE")"
( PATH="$WORK/bin:$PATH"; refused shot two --after "$WORK/wide.png" ) || exit 1
files() { find "$REPO/.github/roadmap/shots" -type f | wc -l | tr -d ' '; }
n="$(files)"; ( refused shot two --before "$WORK/small.png" --after missing.png ) || exit 1
[ "$(files)" = "$n" ] || fail "PART F · a refused shot left its first image behind"
for c in a b c; do png '\001\000' > "$WORK/$c.png"; printf %s "$c" >> "$WORK/$c.png"; track shot two --after "$WORK/$c.png" --caption "$c" >/dev/null || fail "PART F · shot $c"; done
[ "$(state '[.items[1].shots[-3:][].after] | unique | length')" = 3 ] || fail "PART F · shots taken in one second replaced each other"
cp "$REPO/README.md" "$WORK/readme"; sed '/^<!-- roadmap:end/d' "$WORK/readme" > "$REPO/README.md"; before="$(cksum < "$STATE")"; n="$(files)"
( refused shot two --after "$WORK/small.png" ) || exit 1
[ "$(files)" = "$n" ] || fail "PART F · a shot the README refused was copied in anyway"
cp "$WORK/readme" "$REPO/README.md"
# The next round's capture is saved over the last one, even inside the repo: the shot must not change.
mkdir -p "$REPO/.github/roadmap/shots/two"; IN="$REPO/.github/roadmap/shots/two/after.png"
for c in a b; do cp "$WORK/$c.png" "$IN"; track shot two --after "$IN" --caption "$c" >/dev/null || fail "PART F · a capture inside the repo"; done
for n in -2:a -1:b; do cmp -s "$REPO/$(state ".items[1].shots[${n%:*}].after")" "$WORK/${n#*:}.png" || fail "PART F · a later capture changed an earlier shot"; done
track add five --wave 1 --title Five >/dev/null; track add six --wave 1 --title Six >/dev/null; for i in five six; do track shot "$i" --after "$WORK/a.png" >/dev/null; done
jq '.items[0].shots = [{"at": "2099-01-01T00:00:00Z", "after": "newest.png", "caption": "the newest"}]' "$STATE" > "$WORK/s" && cp "$WORK/s" "$STATE"; track >/dev/null
grep -qF 'the newest' "$REPO/README.md" || fail "PART F · the README leaves out the newest shot because its item comes first"
# Cut off, ignored by Git, or into a folder that takes nothing: said in one line.
head -c 30 "$WORK/small.png" > "$WORK/cut.png"; before="$(cksum < "$STATE")"; ( refused shot two --after "$WORK/cut.png" ) || exit 1
echo '*.png' > "$REPO/.gitignore"; track shot two --after "$WORK/small.png" > "$WORK/out" 2>&1 || fail "PART F · an ignored shot"; rm "$REPO/.gitignore"
has -q 'git add -f' < "$WORK/out" || fail "PART F · nothing says that Git ignores the shot"
echo file > "$REPO/.github/roadmap/shots/three"; track add three --wave 1 --title Three >/dev/null; track shot three --after "$WORK/small.png" > "$WORK/out" 2>&1 && fail "PART F · a shot into a file"
[ "$(grep -c . "$WORK/out")" -le 2 ] && has -q '^roadmap-tracker: ' < "$WORK/out" || fail "PART F · a refusal of the system is a stack trace: $(cat "$WORK/out")"
echo "  ok   PART F — a wide screenshot is shrunk, and a failed resize records nothing"

# ── PART G ── starting one ───────────────────────────────────────────────────
NEW="$WORK/peach"; mkdir -p "$NEW/src"; git -C "$NEW" init -q; printf '# Peach\n\nMine.\n' > "$NEW/README.md"
( cd "$NEW/src" && "$ROOT/bin/chief" track init >/dev/null ) || fail "PART G · init"
grep -qx 'Mine\.' "$NEW/README.md" && grep -qx '<!-- roadmap:start -->' "$NEW/README.md" || fail "PART G · the README lost its text or got no section"
( cd "$NEW" && "$ROOT/bin/chief" track --check ) || fail "PART G · a tracker just started is stale or drifted"
head -1 "$NEW/.github/roadmap/LOOP.md" | has -qx '# Gauntlet loop — peach' || fail "PART G · the brief is not this repository's"
# Every rubric the brief hands to a critic came with it, and none came that it does not hand out.
[ "$(grep -o 'rubrics/[a-z]*\.md' "$NEW/.github/roadmap/LOOP.md" | sort -u)" = "$(cd "$NEW/.github/roadmap" && ls -d rubrics/*.md)" ] || fail "PART G · the brief and the rubrics disagree"
grep -q 'chief-main' "$NEW/.github/roadmap/LOOP.md" && fail "PART G · chief's own section came along"
[ "$(grep -c '^## This repo$' "$NEW/.github/roadmap/LOOP.md")" = 1 ] || fail "PART G · no section for the repository to fill in"
if command -v python3 >/dev/null 2>&1; then python3 "$ROOT/collectors/gauntlet/validate_tracker.py" "$NEW/.github/roadmap/roadmap.json" >/dev/null || fail "PART G · the new state breaks its contract"; fi
git -C "$NEW" add -A; git -C "$NEW" -c user.name=t -c user.email=t@t commit -qm x --no-verify; git -C "$NEW" worktree add -q "$WORK/peach-topic" 2>/dev/null
rm -rf "$WORK/peach-topic/.github"; ( cd "$WORK/peach-topic" && "$ROOT/bin/chief" track init >/dev/null ) || fail "PART G · init in a worktree"
[ "$(jq -r .project "$WORK/peach-topic/.github/roadmap/roadmap.json")" = peach ] || fail "PART G · a worktree's name was taken for the repository's"
echo mine >> "$NEW/.github/roadmap/LOOP.md"
( cd "$NEW" && "$ROOT/bin/chief" track add one --wave 1 --title One >/dev/null && "$ROOT/bin/chief" track init >/dev/null ) || fail "PART G · a second init"
[ "$(tail -1 "$NEW/.github/roadmap/LOOP.md")" = mine ] && [ "$(jq '.items | length' "$NEW/.github/roadmap/roadmap.json")" = 1 ] || fail "PART G · a second init replaced what was there"
( cd "$ROOT" && "$ROOT/bin/chief" track init >/dev/null 2>&1 ) && fail "PART G · init ran on chief's own tracker"
# A new repository often has no README, and one kept as a bare repository is not named after a worktree.
git init -q "$WORK/plain"; git clone -q --bare "$REPO" "$WORK/pier.git" 2>/dev/null; git -C "$WORK/pier.git" worktree add -q --orphan -b x "$WORK/a-tree" 2>/dev/null || git -C "$WORK/pier.git" worktree add -q "$WORK/a-tree" 2>/dev/null
mkdir -p "$WORK/quay"; git clone -q --bare "$REPO" "$WORK/quay/.bare" 2>/dev/null; git -C "$WORK/quay/.bare" worktree add -q "$WORK/quay/tree" -b y 2>/dev/null
for pair in plain:plain a-tree:pier quay/tree:quay; do
  rm -rf "$WORK/${pair%:*}/.github"; ( cd "$WORK/${pair%:*}" && "$ROOT/bin/chief" track init >/dev/null ) || fail "PART G · init in $pair"
  [ "$(jq -r .project "$WORK/${pair%:*}/.github/roadmap/roadmap.json")" = "${pair#*:}" ] || fail "PART G · the name in $pair"
  grep -qF "Gauntlet loop — ${pair#*:}" "$WORK/${pair%:*}/.github/roadmap/LOOP.md" || fail "PART G · the brief's name in $pair"
done
OTHER="$WORK/other"; mkdir -p "$OTHER"; git -C "$OTHER" init -q; : > "$OTHER/README.rst"
( cd "$OTHER" && "$ROOT/bin/chief" track init >/dev/null 2>&1 ) && fail "PART G · init beside a README of another kind"
[ ! -e "$OTHER/.github" ] && [ ! -e "$OTHER/README.md" ] || fail "PART G · a refused init left files"
echo "  ok   PART G — init starts a valid tracker, keeps what exists, and leaves chief's own alone"

# ── PART C ───────────────────────────────────────────────────────────────────
track --check 2>&1 | has -q 'no vendored renderer' || fail "PART C · an absent copy was not reported"
track vendor >/dev/null || fail "PART C · vendor"
cmp -s "$ROOT/scripts/roadmap-tracker.mjs" "$COPY" || fail "PART C · the vendored copy is not byte-identical"
node "$COPY" --check || fail "PART C · the vendored copy does not run on its own"
track --check || fail "PART C · an identical copy reads as drift"
printf ' ' >> "$COPY"
track --check >"$WORK/out" 2>&1 && fail "PART C · one changed byte passed the drift gate"
track render --check >/dev/null 2>&1 && fail "PART C · 'render --check' passed a drifted copy"
grep -q 'chief track vendor' "$WORK/out" || fail "PART C · the drift report does not name its fix"
track set two review 2>&1 | has -q 'drifted' || fail "PART C · a write beside a drifted copy was silent"
track vendor >/dev/null; track --check || fail "PART C · vendor did not repair the drift"
# chief's own checkout holds the ORIGINAL: an older installed chief must neither call it
# drift nor replace it with its own copy.
mkdir -p "$REPO/engine"; : > "$REPO/engine/driver.sh"; printf ' ' >> "$COPY"
track --check || fail "PART C · chief's own checkout reads as drift"
track vendor >/dev/null 2>&1 && fail "PART C · vendor overwrote the original in chief's own checkout"
cmp -s "$ROOT/scripts/roadmap-tracker.mjs" "$COPY" && fail "PART C · the original was replaced"
echo "  ok   PART C — absent is reported, one byte is drift, vendor repairs it"

# ── PART I ───────────────────────────────────────────────────────────────────
# A stand-in gh writes down each call and its body. The fork is `origin`; its parent is `base`, which git lists first.
GHB="$WORK/ghb"; HUB="$WORK/hub"; mkdir -p "$GHB" "$HUB/.github/roadmap"; git -C "$HUB" init -q
cat > "$GHB/gh" <<'SH'
#!/usr/bin/env bash
cat > "$GH_LOG.body"
case "$4" in */statuses/*) jq -e '[.context, .description | explode[] | select(. > 65535)] == []' "$GH_LOG.body" >/dev/null || { echo "gh: Description doesn't accept 4-byte Unicode (HTTP 422)" >&2; exit 1; } ;; esac
grep -q "\"${GH_FAILS:-none}\"" "$GH_LOG.body" && { echo 'gh: No commit found for SHA (HTTP 422)' >&2; exit 1; }
jq -c --arg to "$3/$4" '{to: $to, body: .}' "$GH_LOG.body" >> "$GH_LOG"
SH
cat > "$GHB/ssh" <<'SH'
#!/usr/bin/env bash
case "$*" in '-G -- work'|'-G -- github.com-work') echo 'user git'; echo 'hostname github.com' ;; *nossh.test) exit 127 ;; *) echo "hostname $3" ;; esac
SH
chmod +x "$GHB/gh" "$GHB/ssh"
now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"; old=2019-12-31T16:00:00-08:00
jq -n --arg now "$now" --arg old "$old" --arg long "$(printf 'x%.0s' $(seq 200))" '{schemaVersion: "chief.readme-tracker/v1", waves: [{id: 1}],
  items: [{id: "one", wave: 1, title: "A | B", status: "in-progress", rounds: ([range(1; 12) | {score: 6, blockers: 0, majors: 2, note: "gap \(.)"}] + [{score: 8}, {note: "unscored"}])},
          {id: "zero", wave: 1, title: "Zero", status: "todo", rounds: [{score: 0}]}, {id: $long, wave: 1, title: "Long", status: "todo", rounds: [{note: ("🚢" * 20000)}]}],
  loops: [{id: "main", status: "active", item: "one", stage: "build", round: 14, summary: "Going <b>on</b>", harness: "codex", updatedAt: $old}, {id: "stuck", status: "blocked", item: $long, stage: ("🚢" * 150)}, {id: "ended", status: "complete", updatedAt: $now},
          {id: "undated", status: "complete", item: "zero"}, {id: "off", status: "cancelled", machine: "laptop"}, {id: "old", status: "complete", updatedAt: $old}, {id: "gone", status: "cancelled", updatedAt: $old}]}' > "$HUB/.github/roadmap/roadmap.json"
hub() { git -C "$HUB" -c user.name=t -c user.email=t@t "$@"; }
echo '# hub' > "$HUB/README.md"; hub add -A; hub commit -qm one; SHA="$(hub rev-parse HEAD)"
checks() { ( cd "$HUB" && export PATH="$GHB:$PATH" GH_LOG="$WORK/gh.log" && : > "$GH_LOG" && env -u GITHUB_ACTIONS -u GITHUB_REPOSITORY -u GH_REPO "$@" ); }
track_checks() { checks "$ROOT/bin/chief" track checks "$@"; }
logged() { jq -rs "$1" "$WORK/gh.log"; }
hub remote add base https://github.com/parent/r.git; hub remote add origin git@github.com:me/r.git
track_checks >"$WORK/out" 2>&1 && fail "PART I · guessed between two remotes"
grep -q 'which of base, origin has .*GH_REPO' "$WORK/out" || fail "PART I · an unpushed commit: $(cat "$WORK/out")"
for remote in base origin; do hub update-ref "refs/remotes/$remote/main" "$SHA"; done
echo broken > "$HUB/.github/roadmap/roadmap.json"        # not committed, so not what is published
track_checks >"$WORK/out" 2>/dev/null || fail "PART I · statuses"
grep -q 'on github.com/me/r@' "$WORK/out" || fail "PART I · it does not say where it published: $(cat "$WORK/out")"
[ "$(logged '[.[].body | .context + "=" + .state] | join(" ")')" = 'loop/main=pending loop/stuck=pending loop/ended=success loop/undated=success loop/off=pending' ] || fail "PART I · the statuses: $(cat "$WORK/gh.log")"
[ "$(logged '.[0] | .to + " " + .body.description + " " + .body.target_url')" = "github.com/repos/me/r/statuses/$SHA ▶ active · one · round 14 · last score 8 · build · reported 2020-01-01 00:00 UTC https://github.com/me/r/blob/$SHA/README.md" ] || fail "PART I · a status reads $(logged '.[0]')"
[ "$(logged '.[1].body.description | length')" = 140 ] && ! logged '.[1].body.description' | has -q $'\xef\xbf\xbd' && logged '.[1].body.description' | has -q 'reported at an unknown time$' || fail "PART I · a long description: $(logged '.[1].body.description')"
checks GH_REPO=other/r GITHUB_ACTIONS=true GITHUB_REPOSITORY=team/app GITHUB_SERVER_URL=https://ghe.test "$ROOT/bin/chief" track checks >/dev/null 2>&1 || fail "PART I · check runs"
[ "$(logged '[.[].body | .name + "=" + .status + "/" + .conclusion] | join(" ")')" = 'loop/main=completed/neutral loop/stuck=completed/neutral loop/ended=completed/success loop/undated=completed/success loop/off=completed/neutral' ] || fail "PART I · the check runs: $(cat "$WORK/gh.log")"
[ "$(logged '.[0] | .to + " " + .body.head_sha + " " + .body.output.title')" = "ghe.test/repos/team/app/check-runs $SHA ▶ active · one · round 14 · last score 8 · build · reported 2020-01-01 00:00 UTC" ] || fail "PART I · the check run: $(logged '.[0]')"
logged '.[0].body.output.summary' > "$WORK/summary"
for said in 'Going &lt;b>on' 'Working on `one`: A | B' 'Last reported 2020-01-01 00:00 UTC by codex' 'does not show that it still runs' '| 11 | 6 | 0 | 2 | gap 11 |' '| 12 | 8 | – | – |' "(https://ghe.test/team/app/blob/$SHA/README.md)"; do
  grep -qF -- "$said" "$WORK/summary" || fail "PART I · the summary lacks '$said': $(cat "$WORK/summary")"
done
grep '^| 1' "$WORK/summary" | head -1 | has -q '^| 13 ' || fail "PART I · the newest round is not first"
grep -q '^| 3 ' "$WORK/summary" && fail "PART I · more than the last ten rounds"
logged '.[3].body.output.title' | has -qF 'complete · zero · last score 0 ·' || fail "PART I · a score of 0: $(logged '.[3].body.output.title')"
logged '.[4].body.output.summary' | has -q ' by laptop\.' || fail "PART I · a machine alone"
[ "$(logged '.[1].body.output.summary | utf8bytelength')" -lt 65000 ] || fail "PART I · a summary longer than GitHub takes"
# Where it goes, for each way a remote is written; a repository name decides over all of them.
while read -r url to; do
  hub remote set-url origin "$url"; track_checks >/dev/null 2>&1 || fail "PART I · $url"
  [ "$(logged '.[0].to')" = "$to/statuses/$SHA" ] || fail "PART I · $url went to $(logged '.[0].to')"
done <<'URLS'
https://token@ghe.test/team/app ghe.test/repos/team/app
ssh://git@ssh.github.com:443/me/r.git github.com/repos/me/r
work:me/r.js github.com/repos/me/r.js
git@github.com-work:me/r.git github.com/repos/me/r
git@ghe.test:/me/r.git ghe.test/repos/me/r
https://ghe/me/r/ ghe/repos/me/r
https://www.github.com/me/.github github.com/repos/me/.github
git@nossh.test:me/r nossh.test/repos/me/r
URLS
for url in /srv/git/r ../r o/r https://me:hush@github.com/a/b/c; do
  hub remote set-url origin "$url"; track_checks >"$WORK/out" 2>&1 && fail "PART I · published to a folder, $url"
  grep -q GH_REPO "$WORK/out" || fail "PART I · a folder: $(cat "$WORK/out")"
  grep -q hush "$WORK/out" && fail "PART I · a remote's credential was printed"
done
checks GH_REPO=named/r GH_HOST=ghe.test "$ROOT/bin/chief" track checks >/dev/null 2>&1 && [ "$(logged '.[0].to')" = "ghe.test/repos/named/r/statuses/$SHA" ] || fail "PART I · GH_HOST"
checks GH_REPO=work/named/r "$ROOT/bin/chief" track checks >/dev/null 2>&1 && [ "$(logged '.[0].to')" = "work/repos/named/r/statuses/$SHA" ] || fail "PART I · GH_REPO with a host"
checks GH_REPO=named/r "$ROOT/bin/chief" track checks >/dev/null 2>&1 && [ "$(logged '.[0].to')" = "github.com/repos/named/r/statuses/$SHA" ] || fail "PART I · GH_REPO"
hub update-ref -d refs/remotes/origin/main; track_checks >/dev/null 2>&1 || true; [ "$(logged '.[0].to')" = "github.com/repos/parent/r/statuses/$SHA" ] || fail "PART I · the one remote that holds it"
# A shallow clone keeps no ref for a branch it pushed. With one remote, GitHub is asked.
hub remote remove origin; hub update-ref -d refs/remotes/base/main
track_checks >/dev/null 2>&1 || true; [ "$(logged '.[0].to')" = "github.com/repos/parent/r/statuses/$SHA" ] || fail "PART I · a pushed branch of a shallow clone"
mkdir -p "$WORK/nogh"; for tool in bash node git jq dirname cat ps; do ln -sf "$(command -v "$tool")" "$WORK/nogh/$tool"; done
( cd "$HUB" && PATH="$WORK/nogh" ROADMAP_ROOT="$HUB" node "$ROOT/scripts/roadmap-tracker.mjs" checks ) >"$WORK/out" 2>&1 && fail "PART I · no gh read as published"
grep -q 'needs the gh CLI' "$WORK/out" || fail "PART I · no gh: $(cat "$WORK/out")"
touch "$HUB/.git/roadmap-tracker.lock"; track_checks >/dev/null 2>&1 & held=$!
for _ in $(seq 100); do kill -0 "$held" 2>/dev/null || break; sleep 0.1; done
kill "$held" 2>/dev/null && fail "PART I · it waits for a writer, and writes nothing"; rm "$HUB/.git/roadmap-tracker.lock"
for where in x=x GITHUB_ACTIONS=true; do
  checks "$where" "$ROOT/bin/chief" track checks --dry-run 2>/dev/null | has -q 'would publish .* loop/main on github.com/parent/r@' || fail "PART I · a rehearsal says nothing ($where)"
  [ ! -s "$WORK/gh.log" ] || fail "PART I · a rehearsal was sent ($where)"
done
checks GH_FAILS=loop/stuck "$ROOT/bin/chief" track checks >"$WORK/out" 2>&1 && fail "PART I · GitHub's refusal read as published"
grep -q 'loop/stuck was not published on github.com/parent/r@.*No commit found' "$WORK/out" || fail "PART I · GitHub's reason was not passed on"
[ "$(logged '[.[].body.context] | join(" ")')" = 'loop/main loop/ended loop/undated loop/off' ] || fail "PART I · one refusal stopped the rest"
for bad in "--sha nothing" "--sha --output=x" "--when now" "main"; do
  # shellcheck disable=SC2086
  track_checks $bad >/dev/null 2>&1 && fail "PART I · accepted: checks $bad"
done
GIT_COMMITTER_DATE=2020-01-01T12:00:00Z hub commit -q --allow-empty -m then; hub update-ref refs/remotes/base/main HEAD
track_checks 2>/dev/null | has -q loop/old || fail "PART I · a finished loop's day is counted from now, not from the commit"
hub show HEAD:.github/roadmap/roadmap.json > "$WORK/sound"
for unsound in '.loops[0].item = "nobody"' '.items[0].rounds = [null]'; do
  jq "$unsound" "$WORK/sound" > "$HUB/.github/roadmap/roadmap.json"; hub commit -qam unsound; hub update-ref refs/remotes/base/main HEAD
  track_checks >"$WORK/out" 2>&1 && fail "PART I · published a state with $unsound"
  grep -q '^roadmap-tracker: ' "$WORK/out" || fail "PART I · $unsound: $(cat "$WORK/out")"
done
mkdir -p "$HUB/my app#1/.github"; hub show "$SHA:.github/roadmap/roadmap.json" > "$HUB/state"; mkdir "$HUB/my app#1/.github/roadmap"; mv "$HUB/state" "$HUB/my app#1/.github/roadmap/roadmap.json"; hub add -A; hub commit -qm sub
checks ROADMAP_ROOT="$HUB/my app#1" node "$ROOT/scripts/roadmap-tracker.mjs" checks >/dev/null 2>&1 && logged '.[0].body.target_url' | has -q '/my%20app%231/README.md$' || fail "PART I · a tracker in a subdirectory: $(logged '.[0]')"
hub rm -qrf .github; hub commit -qm two; hub update-ref refs/remotes/base/main HEAD
[ "$(track_checks 2>/dev/null)" = "no tracker in $(hub rev-parse HEAD | cut -c1-7)" ] || fail "PART I · a commit that removes the tracker"
sed -n '/^```yaml/,/^```$/p' "$ROOT/docs/reference/readme-tracker.md" | sed '1d;$d' | cmp -s - <(sed 1d "$ROOT/.github/workflows/loops.yml") || fail "PART I · the documented workflow is not the one chief runs"
echo "  ok   PART I — a commit's loops are published as it states them, never red, and a refusal is said"

# ── PART J ───────────────────────────────────────────────────────────────────
# This gh answers from files, and keeps the comments the way GitHub does.
API="$WORK/api"; mkdir -p "$API/bin"; cat > "$API/bin/gh" <<'SH'
#!/usr/bin/env bash
path="${4#repos/o/r/}"; echo "$6 $path" >> "$API/log"
[ "$4" != user ] || { [ -z "${GITHUB_ACTIONS:-}" ] && echo '{"login": "me"}'; exit; }
[ "$3" = github.com ] && [ "$path" != "$4" ] || { echo "gh: wrong repository $3 $4" >&2; exit 1; }
case "$6 $path" in
  "GET contents/"*) [ ! -e "$API/down" ] || { echo 'gh: Bad gateway (HTTP 502)' >&2; exit 1; }; case "$*" in *raw+json*) cat "$API/state-${path##*=}" 2>/dev/null || { echo 'gh: Not Found (HTTP 404)' >&2; exit 1; } ;; esac ;;
  "GET pulls?state=open&head=o%3A"*) cat "$API/heads" 2>/dev/null || echo '[]' ;;
  "GET pulls/"*) echo '{"number": 7, "head": {"sha": "head000000"}, "state": "'"$(cat "$API/is" 2>/dev/null || echo open)"'", "base": {"sha": "stale", "ref": "release/1"}}' ;;
  "GET collaborators/me/permission") if [ -e "$API/outsider" ]; then echo 'gh: Must have push access (HTTP 403)' >&2; exit 1; fi; echo '{"permission": "admin"}' ;;
  "GET collaborators/writer/permission") echo '{"permission": "write"}' ;;
  "GET collaborators/"*) echo '{"permission": "read"}' ;;
  "GET commits/"*) cat "$API/pulls" ;;
  "GET compare/stale...head000000"*) [ -e "$API/is" ] && echo '{"merge_base_commit": {"sha": "head000000"}}' ;;
  "GET compare/release/1...head000000"*) echo '{"merge_base_commit": {"sha": "fork"}}' ;;
  "GET issues/7/comments?per_page=100&page="*) jq --argjson page "${path##*=}" '.[($page - 1) * 100:$page * 100]' "$API/comments" ;;
  "POST issues/7/comments") jq --argjson b "$(cat)" '. + [{id: 900, body: $b.body, user: {type: "Bot", login: "b"}, html_url: "https://github.test/900"}]' "$API/comments" > "$API/c" && mv "$API/c" "$API/comments"; jq '.[-1]' "$API/comments" ;;
  "PATCH issues/comments/"*) jq --argjson id "${path##*/}" --argjson b "$(cat)" 'map(if .id == $id then .body = $b.body else . end)' "$API/comments" > "$API/c" && mv "$API/c" "$API/comments"; jq --argjson id "${path##*/}" '.[] | select(.id == $id)' "$API/comments" ;;
  *) echo "gh: unexpected $6 $path" >&2; exit 1 ;;
esac
SH
chmod +x "$API/bin/gh"; export API
jq -n '{schemaVersion: "chief.readme-tracker/v1", title: "Plan", waves: [{id: 1}], items: [{id: "same", wave: 1, title: "Same", status: "done"}, {id: "moved", wave: 1, title: "Moved | on <b>", status: "in-progress", rounds: [{score: 5, note: "first"}], shots: [{before: "old.png"}]}, {id: "left", wave: 1, title: "L", status: "todo"}, {id: "kept", wave: 1, title: "Kept", status: "todo", shots: [{after: "old.png"}]}],
  loops: [{id: "quiet", status: "paused"}]}' > "$API/state-fork"
jq '.items = [(.items[0] | .extensions = {github: {issue: 4}}), (.items[1] + {status: "done", target: 9, note: "~~~ Thanks https://@sam [https://x.test/@sam] @sam, see #12, GH-3, `@code | #4`, _GH-5_ `x|y`, www.x.test/@w, a@b.test <b>, https://x.test/`q`@sam &num;6, https://x.test/@a/b#2-c, [x](https://x.test/@d)@kim &#64;sam <https://x.test/@e>\r# <b>", rounds: [{score: 1, note: "sixth back"}, {score: 5}, {score: 5}, {score: 5}, {score: 5}, {score: 9, blockers: 0, majors: 0, note: "by @kim"}], shots: [{before: "old.png"}, {before: ".github/roadmap/shots/a b.png", after: "https://x.test/r@v1/b@2x.png", caption: "~~~ Now"}]}), (.items[3] | .status = "review"), {id: "new", wave: 1, title: "New", status: "todo"}]
  | .loops += [{id: "main", status: "active", item: "moved", updatedAt: "2026-01-02T03:04:00Z"}]' "$API/state-fork" > "$API/state-head000000"
# Somebody else wrote the marker, a hundred others wrote in between, and one wrote in it by hand.
jq -n '[{id: 1, body: "<!-- chief track comment -->\nnot ours", user: {type: "User", login: "stranger"}}] + [range(2; 105) | {id: ., body: "talk", user: {type: "User", login: "writer"}}]' > "$API/comments"
echo '[{"number": 7, "state": "open", "base": {"repo": {"full_name": "o/r"}}}, {"number": 5, "state": "closed"}]' > "$API/pulls"
comment() { ( cd "$HUB" && : > "$API/log" && env -u GITHUB_ACTIONS PATH="$API/bin:$PATH" GH_REPO=o/r "$@" ); }
said() { jq -r '.[-1].body' "$API/comments"; }
touch "$HUB/.git/roadmap-tracker.lock"; comment "$ROOT/bin/chief" track comment --dry-run >/dev/null 2>&1 & held=$!
for _ in $(seq 100); do kill -0 "$held" 2>/dev/null || break; sleep 0.1; done
kill "$held" 2>/dev/null && fail "PART J · it waits for a writer, and writes nothing here"; rm "$HUB/.git/roadmap-tracker.lock"
comment "$ROOT/bin/chief" track comment --dry-run 2>/dev/null > "$WORK/out" || fail "PART J · a rehearsal"
grep -q '^#### `moved`' "$WORK/out" && ! grep -qv '^GET ' "$API/log" || fail "PART J · a rehearsal wrote, or showed nothing: $(cat "$API/log")"
comment "$ROOT/bin/chief" track comment 2>/dev/null | has -qx 'wrote https://github.test/900' || fail "PART J · the first comment"
Z="$(printf '\342\200\213')"
for line in '<!-- chief track comment -->' '### Plan' '**2 of 4 items done** (+1 here).' '- `loop/main` ▶ active · moved · last score 9 · reported 2026-01-02 03:04 UTC' '#### `moved` Moved | on &lt;b>' '#### `kept` Kept' '**review** (was todo)' 'Before and after: ~~~ Now' \
  "**done** (was in-progress) · rounds 1 → 5 → 5 → 5 → 5 → 9 (target 9)<br>~~~ Thanks https://@${Z}sam [https://x.test/@sam] @${Z}sam, see #${Z}12, GH-${Z}3, \`@code | #4\`, _GH-${Z}5_ \`x|y\`, www.x.test/@w, a@b.test &lt;b>, https://x.test/\`q\`@${Z}sam &amp;num;6, https://x.test/@a/b#2-c, [x](https://x.test/@d)@${Z}kim &amp;#${Z}64;sam <https://x.test/@e><br># &lt;b>" "| 6 | 9 | 0 | 0 | by @${Z}kim |" \
  '| <img src="https://github.com/o/r/raw/head000000/.github/roadmap/shots/a%20b.png" width="400"> | <img src="https://x.test/r@v1/b@2x.png" width="400"> |' '**Added to the board, to do:**' '- `new` New' '**Taken off the board:** `left`'; do
  said | has -qxF -- "$line" || fail "PART J · the comment lacks '$line': $(said)"
done
said | has -q 'sixth back\|old\.png\|`same`\|loop/quiet' && fail "PART J · the comment shows what did not change: $(said)"
jq '.items[1].status = "review"' "$API/state-head000000" > "$API/s" && mv "$API/s" "$API/state-head000000"
echo '{"pull_request": {"number": 7}}' > "$WORK/event"; mv "$API/pulls" "$API/kept"; echo '[]' > "$API/pulls"   # a merge commit is on none
( cd "$HUB" && env -u GH_REPO PATH="$API/bin:$PATH" GITHUB_ACTIONS=true GITHUB_REPOSITORY=o/r GITHUB_SERVER_URL=https://github.com GITHUB_EVENT_PATH="$WORK/event" "$ROOT/bin/chief" track comment 2>/dev/null ) | has -qx 'edited https://github.test/900' || fail "PART J · the second run"
mv "$API/kept" "$API/pulls"
[ "$(jq length "$API/comments")" = 105 ] && [ "$(jq -r '.[0].body' "$API/comments" | tail -1)" = 'not ours' ] && said | has -q '^\*\*review\*\*' || fail "PART J · a second run did not edit its own comment, or edited another's"
# A tracker in a subdirectory has a comment of its own, and one that a person with write access wrote counts.
jq '. + [{id: 901, body: "<!-- chief track comment my%20app%231/-->\nold", user: {type: "User", login: "writer"}, html_url: "https://github.test/901"}]' "$API/comments" > "$API/c" && mv "$API/c" "$API/comments"
mkdir -p "$HUB/my app#1"; comment ROADMAP_ROOT="$HUB/my app#1" node "$ROOT/scripts/roadmap-tracker.mjs" comment --pr 7 | has -qx 'edited https://github.test/901' && grep -q 'contents/my%20app%231/.github/roadmap/roadmap.json?ref=fork' "$API/log" || fail "PART J · a tracker in a subdirectory: $(cat "$API/log")"
# More than a comment holds: whole items are left out, and said to be.
jq '.items += [range(60) | {id: "big\(.)", wave: 1, title: "Big", status: "review", note: ("é" * 3000)}] | .items += [range(24) | {id: "todo\(.)", wave: 1, title: "T", status: "todo"}]' "$API/state-head000000" > "$API/s" && cp "$API/state-head000000" "$API/kept" && mv "$API/s" "$API/state-head000000"
comment "$ROOT/bin/chief" track comment --pr 7 >/dev/null 2>&1; body="$(jq -r '.[] | select(.id == 900).body' "$API/comments")"
[ "$(printf %s "$body" | wc -c)" -lt 61000 ] && printf %s "$body" | has -q '^\*\*Also changed, too long for here:\*\* .*`big59`$' && printf %s "$body" | has -q 'Edited in place' && printf %s "$body" | has -qx -- '- and `todo19`, `todo20`, `todo21`, `todo22`, `todo23`' || fail "PART J · a long comment"
# Nothing changed: a comment that is there says so, and none is made for it. No tracker in the base is an empty one.
cp "$API/state-fork" "$API/state-head000000"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1; jq -r '.[] | select(.id == 900).body' "$API/comments" | has -q 'changes no item' || fail "PART J · an old comment was left standing"
echo '[]' > "$API/comments"; comment "$ROOT/bin/chief" track comment 2>/dev/null | has -q 'changes no item or loop' && [ "$(cat "$API/comments")" = '[]' ] || fail "PART J · a comment about nothing"
cp "$API/kept" "$API/state-head000000"; mv "$API/state-fork" "$API/kept-state"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1 && said | has -q '^#### `same`' || fail "PART J · the pull request that brings the tracker"
echo '{broken' > "$API/state-fork"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1 && said | has -q "started from cannot be read" || fail "PART J · the pull request that repairs the tracker"
jq '.items[0].status = "odd"' "$API/kept" > "$API/state-head000000"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1 && fail "PART J · an unsound state was described"; cp "$API/kept" "$API/state-head000000"
touch "$API/down"; comment "$ROOT/bin/chief" track comment >"$WORK/out" 2>&1 && fail "PART J · a tracker it could not read passed for none"
grep -q 'did not give the tracker in fork: .*502' "$WORK/out" || fail "PART J · GitHub's reason: $(cat "$WORK/out")"; rm "$API/down"
jq '.loops = [range(14) | {id: "l\(.)", status: "active"}]' "$API/state-head000000" > "$API/s" && mv "$API/s" "$API/state-head000000"
comment "$ROOT/bin/chief" track comment >/dev/null 2>&1; [ "$(said | grep -c '^- `loop/')" = 10 ] && said | has -qx -- '- and 4 more' || fail "PART J · fourteen loops"
# Somebody with no rights here, on a fork's pull request, may not edit the bot's: their own is edited, not added to.
jq '. + [.[0] | .id = 902 | .user = {type: "User", login: "me"} | .html_url = "https://github.test/902"]' "$API/comments" > "$API/c" && mv "$API/c" "$API/comments"; touch "$API/outsider"
comment "$ROOT/bin/chief" track comment 2>/dev/null | has -qx 'edited https://github.test/902' && [ "$(jq length "$API/comments")" = 2 ] || fail "PART J · a second comment by the same person, or an edit of the bot's"; rm "$API/outsider"
jq '.[:1]' "$API/comments" > "$API/c" && mv "$API/c" "$API/comments"
# A closed one is compared with the base it was closed on; a base with holes in it is said to be unreadable.
echo closed > "$API/is"; comment "$ROOT/bin/chief" track comment --dry-run 2>/dev/null | has -q 'changes no item' || fail "PART J · a closed pull request"; rm "$API/is"
echo '{"items": [null], "loops": []}' > "$API/state-fork"; comment "$ROOT/bin/chief" track comment --dry-run 2>/dev/null | has -q 'cannot be read' || fail "PART J · a base with an empty item"
# An added item that was already judged is told in full, but only so much of it.
jq '.items = [{id: "judged", wave: 1, title: "J", status: "todo", note: ("n" * 1600), rounds: [range(12) | {score: .}]}] | .loops = []' "$API/kept" > "$API/state-head000000"
comment "$ROOT/bin/chief" track comment --dry-run 2>/dev/null > "$WORK/out"; grep -q '· rounds 2 → 3 .* → 11<br>n*…$' "$WORK/out" && [ "$(sed -n 's/.* → 11<br>\(n*\)…$/\1/p' "$WORK/out" | tr -d '\n' | wc -c | tr -d ' ')" = 1500 ] || fail "PART J · an added item with rounds: $(cat "$WORK/out")"
cp "$API/kept-state" "$API/state-fork"; rm "$API/state-head000000"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1; said | has -q '^\*\*Taken off the board:\*\* `same`' || fail "PART J · the pull request that takes the tracker away: $(said)"
rm "$API/state-fork"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1; said | has -q '^\*\*0 of 0 items done\*\*' || fail "PART J · a tracker that came and went"
echo '[]' > "$API/comments"; comment "$ROOT/bin/chief" track comment >/dev/null 2>&1; [ "$(cat "$API/comments")" = '[]' ] || fail "PART J · a comment without a tracker"
# In Actions a push is on no pull request, on one, or on two.
cp "$API/kept-state" "$API/state-head000000"; echo '{}' > "$WORK/event"
push() { ( cd "$HUB" && env -u GH_REPO PATH="$API/bin:$PATH" GITHUB_ACTIONS=true GITHUB_REPOSITORY=o/r GITHUB_SERVER_URL=https://github.com GITHUB_REF_NAME=main GITHUB_EVENT_PATH="$WORK/event" "$ROOT/bin/chief" track comment 2>/dev/null ); }
push | has -q '^wrote ' || fail "PART J · a push to a pull request"
echo '[{"number": 7, "state": "open", "base": {"repo": {"full_name": "o/r"}}}, {"number": 7, "state": "open", "base": {"repo": {"full_name": "o/r"}}}]' > "$API/pulls"; [ "$(push | grep -c '^edited ')" = 2 ] || fail "PART J · a push to two pull requests"
sed -i.bak 's#o/r#parent/r#g' "$API/pulls"; push | has -q '^no open pull request has' || fail "PART J · a fork's workflow went to the parent"
comment "$ROOT/bin/chief" track comment >"$WORK/out" 2>&1 && fail "PART J · fixture"; grep -q 'parent/r' "$WORK/out" || fail "PART J · from a fork, the parent's pull request: $(cat "$WORK/out")"
# From the default branch, GitHub names no open pull request for the commit. Its branch does, if that is where it stands.
echo '[]' > "$API/pulls"; jq -n --arg s "$(git -C "$HUB" rev-parse HEAD)" '[{number: 7, head: {sha: $s}}, {number: 8, head: {sha: "older"}}]' > "$API/heads"
push | has -q '^edited ' && comment "$ROOT/bin/chief" track comment --dry-run >/dev/null 2>&1 || fail "PART J · a pull request from the default branch"; rm "$API/heads"
push | has -q '^no open pull request has' || fail "PART J · a push to a branch without a pull request failed the workflow"
echo '[]' > "$API/pulls"; for bad in "" "--pr x" "--pr 0" "--sha a"; do
  # shellcheck disable=SC2086
  comment "$ROOT/bin/chief" track comment $bad >/dev/null 2>&1 && fail "PART J · accepted: comment $bad"
done
echo "  ok   PART J — one comment says what a pull request changes, is edited in place, and notifies nobody"

# ── PART H ───────────────────────────────────────────────────────────────────
export HOME="$WORK/home" XDG_DATA_HOME="$WORK/home/.local/share"
case "$(uname -s)" in Darwin) SET="$HOME/Library/Application Support/Chief Observatory" ;; *) SET="$XDG_DATA_HOME/chief-observatory" ;; esac
mkdir -p "$HOME/my code" "$SET"
"$ROOT/bin/chief" track follow "$HOME/my code" >/dev/null 2>&1 && fail "PART H · followed a folder with no settings to change"
echo '{"workspace": {"name": "Old", "root": "~/Old"}, "observers": {"gitRoots": ["'"$HOME"'/Old"], "claude": true}}' > "$SET/portfolio.json"; cp "$SET/portfolio.json" "$WORK/before"
"$ROOT/bin/chief" track follow "$HOME/none" >/dev/null 2>&1 && fail "PART H · followed a folder that is not there"
cmp -s "$WORK/before" "$SET/portfolio.json" || fail "PART H · a refusal changed the settings"
( cd "$HOME" && "$ROOT/bin/chief" track follow "my code" >/dev/null ) || fail "PART H · follow"
[ "$(jq -c '[.workspace.name, (.workspace.root | endswith("/home/my code")), .observers]' "$SET/portfolio.json")" = '["my code",true,{"claude":true,"git":true}]' ] || fail "PART H · the settings read $(cat "$SET/portfolio.json")"
echo broken > "$SET/portfolio.json"; "$ROOT/bin/chief" track follow "$HOME/my code" >/dev/null 2>&1 && fail "PART H · broken settings read as changed"
[ "$(cat "$SET/portfolio.json")" = broken ] && [ ! -e "$SET/portfolio.json.new" ] || fail "PART H · broken settings were replaced"
echo "  ok   PART H — follow names another folder in one change, and a refusal changes nothing"

# ── PART K ── two branches, one tracker ──────────────────────────────────────
# Both report, both draw the section and the bars: git cannot join that, and `merge` does.
M="$WORK/joined"; STATE="$M/.github/roadmap/roadmap.json"; mkdir -p "$M/.github/roadmap"; export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
g() { git -C "$M" "$@" >/dev/null 2>&1; }
at() { ( cd "$M" && "$ROOT/bin/chief" track "$@" ); }
save() { g add -A && g commit -q -m "$1"; }
g init -q -b main; printf '# joined\n\nIntro.\n\n## Usage\n\nsteps\n' > "$M/README.md"
echo '{"schemaVersion": "chief.readme-tracker/v1", "project": "j", "waves": [{"id": 1, "theme": "First"}, {"id": 2, "theme": "Second"}], "items": [{"id": "a", "wave": 1, "title": "A", "status": "todo"}, {"id": "b", "wave": 1, "title": "B", "status": "todo", "note": "old"}], "loops": []}' > "$STATE"
at merge | has -q '^no merge conflict' || fail "PART K · merge outside a merge"
at round a --score 5 >/dev/null; at loop lane --status active --summary start >/dev/null
jq '.items[0].rounds[0].at = "2026-01-01T00:00:00Z"' "$STATE" > "$WORK/j" && cp "$WORK/j" "$STATE" && at >/dev/null; save base
g checkout -q -b side; at add from-side --wave 2 --title S >/dev/null; at round a --score 8 >/dev/null; at set b 'done' >/dev/null; at loop lane --summary older >/dev/null; save side
sleep 1.1; g checkout -q main; at add from-main --wave 1 --title M >/dev/null; at round a --score 9 >/dev/null; at set b todo --note 'new' >/dev/null; at loop lane --summary newer >/dev/null; save main
joined() {  # $1 = label: what both sides said is there, whichever is ours
  [ "$(state '[([.items[].id] | sort | join(",")), ([.items[0].rounds[].score] | join(",")), .items[1].status, .items[1].note, (.items[1].doneAt != null), .loops[0].summary, (.loops | length)] | map(tostring) | join(" ")')" = 'a,b,from-main,from-side 5,8,9 done new true newer 1' ] || fail "PART K · $1: $(cat "$STATE")"
  at --check 2>/dev/null || fail "PART K · $1: the section or a bar is stale"
  [ -z "$(git -C "$M" diff --name-only)$(git -C "$M" ls-files -u)" ] || fail "PART K · $1: not everything was staged: $(git -C "$M" status --short)"
}
g merge side && fail "PART K · the fixture does not conflict"
before="$(cksum < "$STATE")"; at set a 'done' > "$WORK/out" 2>&1 || true; has -q 'chief track merge' < "$WORK/out" || fail "PART K · a command that meets the conflict does not name the way out"
[ "$(cksum < "$STATE")" = "$before" ] || fail "PART K · a command wrote into a conflict"
at merge > "$WORK/out" || fail "PART K · merge: $(cat "$WORK/out")"; joined "a merge"; has -q 'go on with the merge' < "$WORK/out" || fail "PART K · merge said $(cat "$WORK/out")"
g commit --no-edit || fail "PART K · the merge could not be concluded"
g checkout -q side; g rebase main~1 && fail "PART K · the rebase does not conflict"
at merge >/dev/null || fail "PART K · in a rebase"; joined "a rebase"; GIT_EDITOR=true g rebase --continue || fail "PART K · the rebase could not go on"
# Two answers to one question are the operator's to settle.
g checkout -q -b left main; at set from-main review --note L >/dev/null; printf 'left\n' >> "$M/README.md"; save left
g checkout -q -b right main; at set from-main 'done' >/dev/null; printf 'right\n' >> "$M/README.md"; save right
g merge left && fail "PART K · the second fixture does not conflict"
before="$(cksum "$STATE" "$M/README.md")"; at merge > "$WORK/out" 2>&1 && fail "PART K · two statuses were joined: $(cat "$WORK/out")"
has -q 'items · from-main · status: ours "done", theirs "review"' < "$WORK/out" || fail "PART K · the contradiction is not named: $(cat "$WORK/out")"
[ "$(cksum "$STATE" "$M/README.md")" = "$before" ] && [ -n "$(git -C "$M" ls-files -u)" ] || fail "PART K · a refusal changed something"
at merge --take theirs > "$WORK/out" || fail "PART K · --take: $(cat "$WORK/out")"
[ "$(state '.items[] | select(.id == "from-main") | [.status, .note, .doneAt] | map(tostring) | join(" ")')" = 'review L null' ] || fail "PART K · theirs was not taken: $(cat "$STATE")"
# The text below the section conflicts too, and that is not the tracker's.
[ "$(git -C "$M" diff --name-only --diff-filter=U)" = README.md ] && has -q '  README.md' < "$WORK/out" && grep -q '^<<<<<<<' "$M/README.md" || fail "PART K · a conflict outside the section was staged: $(cat "$WORK/out")"
grep -v '^\(<<<<<<<\|=======\|>>>>>>>\)' "$M/README.md" > "$WORK/readme"; cp "$WORK/readme" "$M/README.md"; at --check || fail "PART K · the section inside a README that conflicts is stale"
save left-in; g checkout -q main
# conflict OURS THEIRS: two branches from main, each a function that changes it, and the merge of them.
conflict() { local f; for f in "$1" "$2"; do g checkout -q -B "$f" main; "$f" >/dev/null; save "$f"; done; g checkout -q -B joined "$1"; g merge "$2" && fail "PART K · $1 and $2 do not conflict"; return 0; }
refused_merge() {  # $1 = label, $2 = words it says
  local was; was="$(cksum "$STATE" "$M/README.md"; git -C "$M" ls-files -s)"; at merge > "$WORK/out" 2>&1 && fail "PART K · $1: accepted: $(cat "$WORK/out")"
  has -qF "$2" < "$WORK/out" || fail "PART K · $1: '$2' is not said: $(cat "$WORK/out")"
  [ "$(cksum "$STATE" "$M/README.md"; git -C "$M" ls-files -s)" = "$was" ] || fail "PART K · $1: a refusal changed something"
}
over() { g reset -q --hard; g checkout -q main; }
edit() { jq "$1" "$STATE" > "$WORK/j" && cp "$WORK/j" "$STATE" && at; }
# The newer report counts, also where it is theirs, and the first day an item was done.
early() { edit '.loops[0] += {summary: "early", updatedAt: "2026-01-01T10:00:00+02:00"} | (.items[] | select(.id == "a")) += {status: "done", doneAt: "2026-01-02T00:00:00Z"}'; }
late() { edit '.loops[0] += {summary: "late", updatedAt: "2026-01-01T09:00:00Z"} | (.items[] | select(.id == "a")) += {status: "done", doneAt: "2026-01-01T00:00:00Z"}'; }
conflict early late; at merge >/dev/null || fail "PART K · early and late"
[ "$(state '.loops[0].summary + " " + (.items[] | select(.id == "a").doneAt)')" = 'late 2026-01-01T00:00:00Z' ] || fail "PART K · the newer report or the first day done was lost: $(cat "$STATE")"; over
# A corrected round stays where it was, a new order stays, and a new item goes behind the one it followed.
fixes() { edit '(.items[] | select(.id == "a")).rounds[0].note = "corrected" | .items |= reverse'; }
goes_on() { at round a --score 10; edit '.items |= [.[0], {id: "second", wave: 1, title: "2", status: "todo"}] + .[1:]'; }
conflict fixes goes_on; at merge >/dev/null || fail "PART K · fixes and goes_on"
[ "$(state '[(.items[] | select(.id == "a").rounds | map(.score) | join(",")), (.items[] | select(.id == "a").rounds[0].note), (.items | map(.id) | join(","))] | join(" ")')" = "5,8,9,10 corrected $(git -C "$M" show main:.github/roadmap/roadmap.json | jq -r '.items | map(.id) | reverse | join(",") | sub("(?<x>a)$"; "a,second")')" ] || fail "PART K · rounds or order: $(state '.items')"; over
# Removed on one side, and named by something new on the other.
drops() { edit '.waves |= map(select(.id != 2)) | .items |= map(select(.wave != 2))'; rm "$M/.github/roadmap/wave-2.svg"; }
fills() { at add new --wave 2 --title N; }
drops_first() { edit '.waves |= map(select(.id != 1)) | .items |= map(select(.wave != 1)) | .loops = []'; rm "$M/.github/roadmap/wave-1.svg"; }; fills_first() { at add new --wave 1 --title N; }
conflict drops fills; refused_merge "a wave that is gone" 'items · new names it'
at merge --take theirs >/dev/null && [ "$(state '[.waves[].id, .items[-1].id] | map(tostring) | join(" ")')" != "1 new" ] && [ "$(state '[.items[] | select(.id == "new")] | length')" = 1 ] || fail "PART K · the wave did not come back with its item"; over
conflict drops fills; at merge --take ours >/dev/null && [ "$(state '[(.waves | length), ([.items[] | select(.id == "new")] | length)] | join(" ")')" = '1 0' ] || fail "PART K · an item stayed in a wave that is gone: $(cat "$STATE")"
[ ! -e "$M/.github/roadmap/wave-2.svg" ] && [ -z "$(git -C "$M" ls-files -u)" ] || fail "PART K · the bar of a wave that is gone stayed"; over
# One that both sides have never goes with a wave: it is where the side that was taken has it.
folds() { at round a --score 9; edit '(.items[] | select(.wave == 2)).wave = 1 | .waves |= map(select(.id != 2))'; rm "$M/.github/roadmap/wave-2.svg"; }
moves() { at round a --score 8; edit '(.items[] | select(.id == "a")).wave = 2'; }
for way in 'folds moves ours' 'moves folds theirs'; do
  set -- $way; conflict "$1" "$2"; refused_merge "an item moved into a wave that is gone" 'items · a names it'; at merge --take "$3" >/dev/null || fail "PART K · $way"
  [ "$(state '(.items[] | select(.id == "a") | [.wave, (.rounds | length)] | map(tostring) | join(" ")) + " " + (.waves | length | tostring)')" = '1 5 1' ] || fail "PART K · $way: $(cat "$STATE")"; over
done
conflict drops_first fills_first; at merge --take theirs >/dev/null; [ "$(state '[.waves[].id] | map(tostring) | join(",")')" = 1,2 ] || fail "PART K · a wave came back in another place"; over
# What comes back with a loop may need its own wave back.
on_side() { at loop lane --item from-side; edit '.updated = "2026-01-09T00:00:00Z"'; }; drops_too() { drops; edit '.updated = "2026-01-08T00:00:00Z"'; }
conflict drops_too on_side; at merge --take theirs >/dev/null || fail "PART K · an item came back without its wave"; [ "$(state '.waves | length')" = 2 ] || fail "PART K · the wave of an item that came back"; over
conflict drops fills; at merge --take ours | has -q 'new is not taken over: it was added in wave 2, which ours removed' || fail "PART K · an item was left out without a word"; over
# Finished, opened again on both sides, and finished again on one: the status is the question, and its day goes with it.
g checkout -q -B was-open main; at set b review >/dev/null; save open; at set b 'done' >/dev/null; edit '(.items[] | select(.id == "b")).doneAt = "2026-01-01T00:00:00Z"' >/dev/null; save closed; g branch -q -f main-then main; g checkout -q -B main
reopen() { at set b in-progress --note regressed; }; again() { reopen; at round b --score 9; at set b 'done' --note regressed; }
for way in 'reopen again theirs' 'again reopen ours'; do
  set -- $way; conflict "$1" "$2"; refused_merge "$way" 'items · b · status: '; at merge --take "$3" >/dev/null
  [ "$(state '.items[] | select(.id == "b") | .status + " " + (.doneAt > "2026-01-02" | tostring)')" = 'done true' ] || fail "PART K · $way: $(state '.items[] | select(.id == "b")')"; over
  conflict "$1" "$2"; at merge --take "$([ "$3" = ours ] && echo theirs || echo ours)" >/dev/null
  [ "$(state '.items[] | select(.id == "b") | .status + " " + (has("doneAt") | tostring)')" = 'in-progress false' ] || fail "PART K · $way, the other: $(state '.items[] | select(.id == "b")')"; over
done
g checkout -q -B main main-then
# One side has no tracker: that is not the command's to decide, and nothing else writes meanwhile.
none() { rm "$STATE" "$M/.github/roadmap/"*.svg; }
conflict none fills; refused_merge "a tracker that only theirs has" 'ours has no tracker'; at set a review > "$WORK/out" 2>&1 && fail "PART K · a command wrote into a conflict without marks"; over
# Git left one side's file without a mark in it.
echo '*.json -merge' > "$M/.git/info/attributes"; conflict fixes goes_on; at merge >/dev/null; rm "$M/.git/info/attributes"
[ "$(state '.items[] | select(.id == "a").rounds | length')" = 4 ] || fail "PART K · the other side of an unmarked conflict was lost"; over
# Settled by hand stays as it was settled; added with the marks still in it does not pass.
conflict fixes goes_on; git -C "$M" show main:.github/roadmap/roadmap.json | jq '.nextUp = "by hand"' > "$STATE"; at merge >/dev/null
[ "$(state .nextUp)" = 'by hand' ] && [ -z "$(git -C "$M" ls-files -u)" ] || fail "PART K · what was settled by hand was replaced"; over
# So does one that ends up as one side had it: only where git joins no text is that what git left.
conflict fixes goes_on; git -C "$M" show :2:.github/roadmap/roadmap.json > "$STATE"
at merge --take theirs > "$WORK/out" 2>&1 && fail "PART K · --take over what was settled by hand"; has -q 'is settled already' < "$WORK/out" || fail "PART K · --take over a settled file: $(cat "$WORK/out")"
at merge >/dev/null; [ "$(state '[.items[].id] | index("second")')" = null ] && [ -z "$(git -C "$M" ls-files -u)" ] || fail "PART K · ours, chosen by hand, was joined again"; over
conflict fixes goes_on; g add .github; refused_merge "marks that were added" 'git checkout -m'; over
# A README that git did not join is the person's, though the section in it is drawn.
usage() { sed "s/^steps\$/$1/" "$M/README.md" > "$WORK/readme" && cp "$WORK/readme" "$M/README.md"; }
fixes_too() { fixes; usage "our steps"; }; goes_too() { goes_on; usage "their steps"; }
echo 'README.md -merge' > "$M/.git/info/attributes"; conflict fixes_too goes_too; at merge > "$WORK/out"; rm "$M/.git/info/attributes"
[ "$(git -C "$M" diff --name-only --diff-filter=U)" = README.md ] || fail "PART K · their text in a README that git did not join was dropped: $(cat "$WORK/out")"; over
unread() { rm "$M/README.md"; }
conflict unread goes_on; at merge > "$WORK/out" || fail "PART K · a README that one side removed: $(cat "$WORK/out")"; has -q '  README.md' < "$WORK/out" || fail "PART K · that one side removed the README was settled unasked"; over
# Rounds that say the same are as many as there were, and one that both sides have is there once.
twice() { edit '(.items[] | select(.id == "a")).rounds |= [{at: "2026-01-01", score: 7}, {at: "2026-01-01", score: 7}, {score: 4}] + .'; }
g checkout -q -B main-was main; twice >/dev/null; save twice; g checkout -q -B main
more() { at round a --score 1; }; most() { at round a --score 2; }
conflict more most; at merge >/dev/null; [ "$(state '[.items[] | select(.id == "a").rounds[].score] | join(",")')" = 7,7,4,5,8,9,1,2 ] || fail "PART K · rounds of one day: $(state '[.items[] | select(.id == "a").rounds[].score] | join(",")')"; over
picked() { git -C "$M" show more:.github/roadmap/roadmap.json > "$STATE"; at round a --score 3; }
conflict more picked; at merge >/dev/null; [ "$(state '[.items[] | select(.id == "a").rounds[].score] | join(",")')" = 7,7,4,5,8,9,1,3 ] || fail "PART K · a round both sides have is there twice"; over
# A report with a time is newer than one without; an item that is gone is named, and leaves the loop on --take.
untimed() { edit '.loops[0] |= (del(.updatedAt) | .title = "by hand")'; }; reports() { at loop lane --summary fresh; }
conflict untimed reports; at merge >/dev/null; [ "$(state '.loops[0].summary')" = fresh ] || fail "PART K · a report without a time won"; over
gone_b() { edit '.items |= map(select(.id != "b")) | .updated = "2026-01-08T00:00:00Z"'; }; on_b() { at loop lane --item b; edit '.updated = "2026-01-09T00:00:00Z"'; }
conflict gone_b on_b; refused_merge "an item that is gone" 'loops · lane names it'; at merge --take ours >/dev/null && [ "$(state '.loops[0] | has("item")')" = false ] || fail "PART K · a loop stayed on an item that is gone"; over
conflict gone_b on_b; at merge --take theirs >/dev/null && [ "$(state '[.items[] | select(.id == "b")] | length')" = 1 ] || fail "PART K · the item did not come back with its loop"; over
# The older schema meets the newer one, and a side that cannot be drawn is refused with a way on.
older() { edit '.schemaVersion = "chief.readme-tracker/v0"'; jq '.schemaVersion = "chief.readme-tracker/v0" | .updated = "2026-01-08T00:00:00Z"' "$STATE" > "$WORK/j"; cp "$WORK/j" "$STATE"; }
conflict older more; at merge >/dev/null || fail "PART K · v0 against v1"; [ "$(state .schemaVersion)" = chief.readme-tracker/v1 ] || fail "PART K · v0 against v1"; over
broken() { more; jq '.items += [.items[0]]' "$STATE" > "$WORK/j"; cp "$WORK/j" "$STATE"; }
conflict most broken; refused_merge "a side that cannot be drawn" 'duplicate item id'; over
conflict more most; git -C "$M" show :2:.github/roadmap/roadmap.json | jq '.items[0].wave = 99' > "$STATE"; refused_merge "a hand settlement that cannot be drawn" 'Settle that by hand'; over
# Settled by hand, and all of it added: the section still has marks in it, and is drawn anew.
conflict more most; git -C "$M" show :2:.github/roadmap/roadmap.json > "$STATE"; g add -A; grep -q '^<<<<<<<' "$M/README.md" || fail "PART K · the README has no marks in it"
at merge >/dev/null && at --check || fail "PART K · a section added with its marks stayed"; [ -z "$(git -C "$M" diff --name-only)" ] || fail "PART K · the section was not staged"; over
# Marks that somebody committed are not this command's to settle, and it does not send anybody in a circle.
torn() { more; printf '<<<<<<< HEAD\n' >> "$STATE"; }
conflict most torn; refused_merge "marks that were committed" 'That is in theirs'; at merge 2>&1 | has -q 'track merge' && fail "PART K · sent in a circle"
at init > "$WORK/out" 2>&1 && fail "PART K · init in a conflict"; [ ! -e "$M/.github/roadmap/LOOP.md" ] || fail "PART K · init wrote into a conflict"; over
# Each had merged the other: two common ancestors, which git joins as text.
g checkout -q -B x main; at add only-x --wave 1 --title X >/dev/null; save x; g checkout -q -B y main; at add only-y --wave 1 --title Y >/dev/null; save y
for f in x:y y:x; do g checkout -q -B "m${f%:*}" "${f%:*}"; g merge "${f#*:}" || true; at merge >/dev/null || fail "PART K · $f"; g commit -q --no-edit; at round "only-${f%:*}" --score 7 >/dev/null; save again; done
g merge mx && fail "PART K · the crossed branches do not conflict"; [ "$(git -C "$M" merge-base --all my mx | grep -c .)" = 2 ] || fail "PART K · the branches are not crossed"
at merge > "$WORK/out" 2>&1 || fail "PART K · crossed branches: $(cat "$WORK/out")"
[ "$(state '[.items[] | select(.id | startswith("only-")) | "\(.id)\(.rounds | length)"] | sort | join(" ")')" = 'only-x1 only-y1' ] || fail "PART K · crossed branches lost something: $(cat "$STATE")"
# Put back, after the crossing, to what one of the two ancestors had: that is an answer too.
# Every report has a time of its own: git joins two of one second by itself, and nothing conflicts.
on_day() { edit ".updated = \"2026-01-0$1T00:00:00Z\"" >/dev/null; }
over; g checkout -q -B open main; at set a in-progress >/dev/null; on_day 1; save open; g checkout -q -B x open; at set a 'done' >/dev/null; on_day 2; save x; g checkout -q -B y open; at round b --score 4 >/dev/null; on_day 3; save y
for f in x:y y:x; do g checkout -q -B "m${f%:*}" "${f%:*}"; g merge --no-edit "${f#*:}" || true; [ -z "$(git -C "$M" ls-files -u)" ] || at merge >/dev/null; g commit -q --no-edit || true; done
at set a in-progress >/dev/null; on_day 8; save back; g checkout -q mx; at round a --score 9 >/dev/null; on_day 9; save on
g merge my && fail "PART K · the item put back does not conflict"; refused_merge "an item put back after a crossing" 'items · a · status: '; over
# What is remembered of an issue goes with that issue.
at_issue() { edit "(.items[] | select(.id == \"a\")).extensions.github = $1"; }
g checkout -q -B issue main; at_issue '{"issue": "o/r/1", "status": "todo"}' >/dev/null; save issue; g branch -q -f main-then main; g checkout -q -B main
finished() { at round a --score 9; at_issue '{"issue": "o/r/1", "status": "done", "closed": true}'; }; relinked() { at round a --score 8; at_issue '{"issue": "o/r/2"}'; }; elsewhere() { at round a --score 7; at_issue '{"issue": "o/r/3", "board": "o/1"}'; }
linked() { state '.items[] | select(.id == "a").extensions.github | tojson'; }
conflict finished relinked; at merge >/dev/null; [ "$(linked)" = '{"issue":"o/r/2"}' ] || fail "PART K · another issue took over what was known of the first: $(linked)"; over
conflict elsewhere relinked; refused_merge "two issues" 'extensions · github: '; at merge --take theirs >/dev/null; [ "$(linked)" = '{"issue":"o/r/2"}' ] || fail "PART K · two issues were joined: $(linked)"; over
g checkout -q -B main main-then
# One of two common ancestors may have had no tracker yet.
over; g checkout -q -B bare main; none; save bare; g checkout -q -B x bare; echo x > "$M/x"; save x; g checkout -q -B y bare; g checkout main -- .github; save y
for f in x:y y:x; do g checkout -q -B "m${f%:*}" "${f%:*}"; g merge --no-edit "${f#*:}"; at round a --score "$([ "$f" = x:y ] && echo 2 || echo 3)" >/dev/null; save again; done
g merge mx && fail "PART K · the late tracker does not conflict"; at merge > "$WORK/out" 2>&1 || fail "PART K · an ancestor without a tracker: $(cat "$WORK/out")"; over
# A tracker with its own copy of the script need not be at the top of its repository.
g checkout -q -B nested main; mkdir "$M/pkg"; g mv .github README.md pkg/; mkdir "$M/pkg/scripts"; cp "$ROOT/scripts/roadmap-tracker.mjs" "$M/pkg/scripts/"; save nested
for f in 2 3; do g checkout -q -B "n$f" nested; node "$M/pkg/scripts/roadmap-tracker.mjs" round a --score "$f" >/dev/null; save "n$f"; done
g merge n2 && fail "PART K · the nested trackers do not conflict"; node "$M/pkg/scripts/roadmap-tracker.mjs" merge > "$WORK/out" 2>&1 || fail "PART K · in a folder: $(cat "$WORK/out")"
[ "$(jq '[.items[] | select(.id == "a").rounds[].score] | .[-2:] | add' "$M/pkg/.github/roadmap/roadmap.json")" = 5 ] || fail "PART K · in a folder: a round was lost"
echo "  ok   PART K — a conflict in the tracker is settled item by item, a contradiction is named, and other text is left alone"

echo "TRACK PASS — one CLI drives any repo's tracker, refusals write nothing, and a drifted copy fails"
