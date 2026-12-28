#!/usr/bin/env bash
# test/loop-run.sh — `chief track run`: the one file per run that a loop writes and Chief reads.
#
#   PART A  a whole run, told by a repository with no tracker, is a valid chief.loop-run/v1 record at EVERY step.
#           What nobody said is null in it.
#   PART B  a refused command changes nothing.
#   PART C  a run that is given up leaves nothing that reads as still going.
#   PART D  the collector and the board read it where they are told to, once, and never write to it.
#   PART F  evidence is copied or named by its address, with its hash, and the collector says whether it is still that.
#   PART E  `chief track skill` gives a repository all that a loop without chief needs.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "LOOP-RUN FAIL: $*" >&2; exit 1; }
for tool in node python3; do command -v "$tool" >/dev/null 2>&1 || { echo "LOOP-RUN SKIP — $tool not installed"; exit 0; }; done

DEV="$WORK/dev"; REPO="$DEV/harbour"; mkdir -p "$REPO/src"; git -C "$REPO" init -q
export CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=session-one
run() { ( cd "$REPO/src" && "$ROOT/bin/chief" track run "$@" ) > "$WORK/said" 2>&1; }
valid() { python3 "$ROOT/collectors/gauntlet/validate_observation.py" "$1" > "$WORK/valid" 2>&1 || fail "$2: $(cat "$WORK/valid")"; }
file() { ls "$REPO/.github/loop-runs/$1"-2*.json | tail -1; }
ok() { run "$@" || fail "refused: $* — $(cat "$WORK/said")"; valid "$(file "$2")" "after $*"; }
at() { jq -r "$2" "$(file "$1")"; }
is() { [ "$(at "$1" "$2")" = "$3" ] || fail "$4: $(at "$1" "$2")"; }

# ── PART A ───────────────────────────────────────────────────────────────────
ok start web --title "Port the web app" --stages "map: Map: the code; port: Port it"
is web '"\(.project) \(.status) \(.lanes[0].stages | map(.title) | join("|"))"' 'harbour active Map: the code|Port it' "PART A · the start"
is web '[.runtime | .activeSeconds, .activeApproximate, .pausedSeconds] | tostring' '[null,false,null]' "PART A · a time nobody measured"
ok round web map running
ok round web map judging; is web '.lanes[0].stages[0].status' judging "PART A · a stage under judgement"
ok round web map failed --score 6 --bar 9 --blockers 0 --majors 2 --note "two gaps"
is web '.lanes[0].stages[0] | [.status, (.rounds | length), .rounds[0].measurements.majors, (.rounds[0].startedAt != null)] | tostring' '["running",1,2,true]' "PART A · one round, from its start to its verdict"
ok round web map void
ok round web map passed --score 9.5
ok round web map failed; is web '.lanes[0].stages[0].result.score' null "PART A · a round that nobody scored"; ok round web map passed --score 9.5
is web '.lanes[0].stages[0] | [.roundSummary.observed, .roundSummary.void, .roundSummary.current, .rounds[2].startedAt, .result.score, .result.scoreBar] | tostring' '[5,1,5,null,9.5,9]' "PART A · the count of rounds"
ok stage web map passed --summary Mapped
ok ask web store --question "Which store?" --options "pg: Postgres; lite: SQLite" --stage port
is web '.lanes[0].stages[1].status' blocked "PART A · a stage that waits"
CLAUDE_CODE_SESSION_ID=session-two ok answer web store lite
is web '[.lanes[0].stages[1].status, .operatorDecisions[0].selectedOptionId] | tostring' '["queued","lite"]' "PART A · an answer"
ok report web --status paused --summary "usage limit"
ok stage web port running --cap 2; is web '.status' active "PART A · a paused run that went on"
is web '[.nativeSessions[] | "\(.externalId) \(.status) \(.links[0].stageId)"] | join("|")' 'session-two unknown port|session-one unknown port' "PART A · its sessions"
ok stage web extra skipped --title "An extra"; ok stage web port capped
ok finish web complete --summary "All done" --active-seconds 5400
is web '[.status, .runtime.activeSeconds, .runtime.activeApproximate, .runtime.pauseReasons[0], .lanes[0].progress.percent, .lanes[0].summary] | tostring' '["complete",5400,true,"usage limit",100,"All done"]' "PART A · the end"
[ ! -e "$REPO/README.md" ] && [ ! -e "$REPO/.github/roadmap" ] || fail "PART A · a run made a tracker"
# A linked worktree belongs to its repository, not to its branch.
git -C "$REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m x; git -C "$REPO" worktree add -q "$WORK/lane-a" 2>/dev/null
( cd "$WORK/lane-a" && "$ROOT/bin/chief" track run start tree --title T --stages a --harness codex ) >/dev/null 2>&1
[ "$(jq -r '"\(.project) \(.nativeSessions | length)"' "$WORK"/lane-a/.github/loop-runs/tree-*.json)" = "harbour 0" ] || fail "PART A · a worktree's project, or a session of another harness"
# So does a clone in a folder of another name, which goes by the runs it holds.
mkdir "$WORK/harbour-2"; git -C "$WORK/harbour-2" init -q; cp -R "$REPO/.github" "$WORK/harbour-2/"; ( cd "$WORK/harbour-2" && "$ROOT/bin/chief" track run start web --title Second --stages a ) >/dev/null 2>&1
[ "$(cat "$WORK"/harbour-2/.github/loop-runs/*.json | jq -r .project | sort | uniq -c | tr -d ' \n')" = 2harbour ] || fail "PART A · a second clone is another project"
# A question may come in the middle of a round, and any number of stages is a valid count.
ok start many --title Many --stages "$(for n in $(seq 16); do printf 's%s;' "$n"; done)"
ok round many s1 judging; ok ask many q --question Q --options "a: A" --stage s1; ok report many --status blocked; ok answer many q a; is many .status active "PART A · a run whose last question is answered"; is many '.lanes[0].stages[0].status' judging "PART A · an answer in the middle of a round"
ok round many s1 failed; ok ask many q2 --question Q --options "a: A" --stage s1; ok ask many q3 --question Q --options "a: A" --stage s1; ok answer many q2 a; is many '.lanes[0].stages[0].status' blocked "PART A · a second question"
ok answer many q3 a; is many '.lanes[0].stages[0].status' running "PART A · an answer between two rounds"; for n in 1 2 3 4 5; do ok stage many "s$n" passed; done
run ask many r --question R --options "a: A" --stage s1 && fail "PART A · a closed stage waits"; ok finish many cancelled
echo "  ok   PART A — a run is a valid record at every step, and what was not said is null"

# ── PART B ───────────────────────────────────────────────────────────────────
ok start pier --title Pier --stages "one: One; two: Two" --session none
is pier '.nativeSessions | length' 0 "PART B · --session none"
ok stage pier one running --cap 1 --session none; ok round pier one failed --session none; ok ask pier q --question Q --options "a: A" --session none
cp "$(file pier)" "$WORK/before"
no() { local why="$1"; shift; run "$@" && fail "PART B · accepted: $*"; grep -qF -- "$why" "$WORK/said" || fail "PART B · $*: $(cat "$WORK/said")"; cmp -s "$WORK/before" "$(file pier)" || fail "PART B · $* changed the file"; }
no 'has a run that has not ended' start pier --title again --stages a
no 'is past the cap of 1' round pier one running
no 'has no stage three' round pier three running
no 'a stage must be one of' stage pier one finished
no 'a round must be one of' round pier one done
no '--score must be a number from 1 to 10' round pier two passed --score 11
no '--cap must be' stage pier two running --cap 1e21
no 'two is not-started, q is unanswered' finish pier complete
no 'the answer must be one of a' answer pier q b
no "a question's id is" ask pier '' --question Q --options "a: A"
no 'has asked q already' ask pier q --question Q --options "a: A"
no 'takes "id: Title' ask pier r --question Q --options "a b: A"
no 'names a twice' ask pier r --question Q --options "a: A; a: B"
no '--status must be one of active, paused, blocked' report pier --status complete
no 'quay has no open run' report quay --status active
no 'web has no open run' round web map running
no 'a lane is lower-case' start Quay --title Q --stages a
no "--title says" start quay --stages a
no '--stages needs at least one' start quay --title Q
no 'run takes start' begin quay
( cd "$WORK" && ROADMAP_ROOT="$WORK" node "$ROOT/scripts/roadmap-tracker.mjs" run start quay --title Q --stages a ) > "$WORK/said" 2>&1 || true; grep -qF 'is not in a Git repository' "$WORK/said" || fail "PART B · outside a repository"
no 'unknown option --blocker ' round pier one passed --blocker 1
[ "$(ls "$REPO/.github/loop-runs" | wc -l | tr -d ' ')" = 3 ] || fail "PART B · a refusal left a file"
ok stage pier two running --session none; ok round pier two running --session none; cp "$(file pier)" "$WORK/before"
no 'round 1 of two has no verdict yet' stage pier two passed
printf '{"torn' > "$REPO/.github/loop-runs/quay-20260101t000000z.json"; no 'cannot be read' start quay --title Q --stages a
printf '<<<<<<< HEAD\n' > "$REPO/.github/loop-runs/quay-20260101t000000z.json"; no 'git checkout --ours' start quay --title Q --stages a
rm "$REPO/.github/loop-runs/quay-20260101t000000z.json"
echo "  ok   PART B — a refused command says why and changes nothing"

# ── PART C ───────────────────────────────────────────────────────────────────
printf '{"torn' > "$REPO/.github/loop-runs/pier-two-20260101t000000z.json"   # another lane's
ok finish pier incomplete --session none; rm "$REPO/.github/loop-runs/pier-two-20260101t000000z.json"
is pier '[.lanes[0].stages[1].status, .lanes[0].stages[1].rounds[0].status, .operatorDecisions[0].status] | tostring' '["paused","unknown","withdrawn"]' "PART C · a run that was given up"
sleep 1; ok start pier --title "Pier again" --stages one; is pier '.title' 'Pier again' "PART C · the next run"
[ "$(ls "$REPO"/.github/loop-runs/pier-* | wc -l | tr -d ' ')" = 2 ] || fail "PART C · the next run replaced the last"
ok round pier one queued; is pier '.lanes[0].stages[0].rounds[0].startedAt' null "PART C · a round that waits has not begun"
ok round pier one running --harness codex --session thread-9; is pier '.lanes[0].stages[0].rounds[0].startedAt != null' true "PART C · a round that began"
is pier '[.nativeSessions[].id] | join(" ")' 'claude:session-one codex:thread-9' "PART C · sessions of two harnesses"
echo "  ok   PART C — a run that is given up leaves nothing going, and the next is a file of its own"

# ── PART D ───────────────────────────────────────────────────────────────────
# A second checkout holds an older copy of the same run.
mkdir -p "$DEV/copy/.github/loop-runs" "$WORK/private"; jq '.observedAt = "2020-01-01T00:00:00+00:00" | .title = "Old copy"' "$(file pier)" > "$DEV/copy/.github/loop-runs/${RANDOM}.json"
sum() { cat "$REPO"/.github/loop-runs/*.json | cksum; }
before="$(sum)"
collect() { printf '{"workspace": {"root": "%s"}, "private": {"root": "%s"%s}}' "$DEV" "$WORK/private" "$1" > "$WORK/portfolio.json"; python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null; }
collect ''; [ "$(jq '.loopRuns | length' "$WORK/snapshot.json")" = 0 ] || fail "PART D · read without being told to"
collect ", \"loopRuns\": \"$DEV/*/.github/loop-runs/*.json\""
[ "$(jq -r '[.loopRuns[].title] | sort | join("|")' "$WORK/snapshot.json")" = 'Many|Pier|Pier again|Port the web app' ] || fail "PART D · what was read: $(jq -c '[.loopRuns[].title], .sources' "$WORK/snapshot.json")"
# A loop in one of Claude Code's worktrees, with the two patterns that the page gives.
mkdir -p "$REPO/.claude/worktrees/w/.github/loop-runs"; jq '.id = "harbour:tree:1" | .title = "In a tree"' "$(file pier)" > "$REPO/.claude/worktrees/w/.github/loop-runs/tree.json"; cp "$WORK/snapshot.json" "$WORK/first.json"
edit="s|^{.*\"loopRuns\"|, \"loopRuns\"|; s|^\]}}|]|; s|~/Development|$DEV|"   # out here: inside, bash 3.2 would split it at the comma
collect "$(sed -n '/"loopRuns": \[/,/^\]}}/p' "$ROOT/docs/reference/loop-runs.md" | sed "$edit")"
[ "$(jq -r '.loopRuns | length' "$WORK/snapshot.json")" = "$(jq '.loopRuns | length + 1' "$WORK/first.json")" ] || fail "PART D · a loop in a worktree: $(jq -c .sources "$WORK/snapshot.json")"; cp "$WORK/first.json" "$WORK/snapshot.json"
node "$ROOT/scripts/portfolio-board.mjs" --snapshot "$WORK/snapshot.json" --out "$WORK/board" >/dev/null || fail "PART D · the board"
grep -qF '| harbour | Pier again | ▶ active | one · 0 of 1 closed | 1 |' "$WORK/board/README.md" || fail "PART D · the board's row: $(grep Pier "$WORK/board/README.md")"
jq '.observedAt = "soon"' "$(file pier)" > "$DEV/copy/.github/loop-runs/soon.json"; collect ", \"loopRuns\": \"$DEV/*/.github/loop-runs/*.json\"" || fail "PART D · a time that is none stopped the collection"
jq -r '.sources[].message' "$WORK/snapshot.json" | grep -qF 'soon.json: invalid: observedAt is not a time' || fail "PART D · a time that is none was not named"
! grep -qF '| Pier |' "$WORK/board/README.md" || fail "PART D · a run that was given up, and begun again, is listed as open"
# The runs of a program that writes such files itself share a definition, and are not one loop.
jq '.loopRuns = [.loopRuns[] | select(.title | test("^Pier")) | .definitionId = "a-runner"]' "$WORK/snapshot.json" > "$WORK/other.json"; node "$ROOT/scripts/portfolio-board.mjs" --snapshot "$WORK/other.json" --out "$WORK/board2" >/dev/null
grep -F '| Pier: ' "$WORK/board2/README.md" >/dev/null || grep -F '| Pier | ' "$WORK/board2/README.md" | grep -qF incomplete || fail "PART D · another program's unfinished run is hidden: $(grep Pier "$WORK/board2/README.md")"
[ "$(sum)" = "$before" ] || fail "PART D · a reader changed a file"
echo "  ok   PART D — read where the configuration says, each run once, and never written"

# ── PART F ───────────────────────────────────────────────────────────────────
printf 'one line\n' > "$REPO/src/test run.log"; printf 'SECRET=1\n' > "$REPO/src/.env"; printf 'film' > "$WORK/film.mp4"; HASH="$(python3 -c 'import hashlib; print(hashlib.sha256(b"one line\n").hexdigest())')"
ok start proof --title Proof --stages "a: A; b: B"; ok round proof a judging; ok evidence proof "test run.log" --stage a --title "The tests"
is proof '.evidence[0] | [.id, .kind, .mediaType, .sha256, .links.roundId] | join(" ")' "e1 log text/plain $HASH a/r1" "PART F · what is recorded"; is proof '.lanes[0].stages[0].rounds[0].evidenceIds | join(" ")' e1 "PART F · the round"
KEPT="$REPO/.github/loop-runs/$(at proof '.evidence[0].uri')"; cmp -s "$REPO/src/test run.log" "$KEPT" || fail "PART F · the copy"
ok evidence proof s3://films/walk.mp4 --file "$WORK/film.mp4" --stage b; is proof '.evidence[1] | [.kind, .uri, (.sha256 | length), .links.roundId] | tostring' '["video","s3://films/walk.mp4",64,null]' "PART F · an address"
ok evidence proof https://example.org/ci/7; is proof '.evidence[2] | [.kind, .sha256, .links.stageId] | tostring' '["link",null,null]' "PART F · an address nobody hashed"
head -c 5000001 /dev/zero > "$REPO/src/big.bin"; mkdir "$REPO/src/.hid"; echo s > "$REPO/src/.hid/key"; ln -s .env "$REPO/src/plain.txt"; echo f > "$REPO/src/fresh.txt"; cp "$REPO/src/fresh.txt" "$REPO/src/id_rsa.bak"; printf -- "x\n-----BEGIN RSA PRIVATE KEY-----\n" > "$REPO/src/pasted.txt"; printf "token=ghp_%036d\n" 7 > "$REPO/src/token.txt"; cp "$REPO/src/fresh.txt" "$REPO/src/prod.env"; was="$(ls -R "$REPO/.github/loop-runs"; cksum < "$(file proof)")"
for bad in ".env" "none.png" "." "test run.log --stage a" "big.bin" "file:///etc/hosts" "https://u:p@example.org/a" "https://example.org/a?X-Amz-Signature=1" "https://example.org/a?key=1 --public yes" "https://example.org/a#access_token=1 --public yes" "https://example.org/a?v=1" ".hid/key" "plain.txt" "id_rsa.bak" "prod.env" "pasted.txt" "token.txt" "https://example.org/a;token=abc/x.png" "https://hooks.slack.com/services/T0/B0/x" "https://example.org/ghp_$(printf %036d 7)/x" "fresh.txt --harness bogus" "https://example.org/a.png --kind nonsense" "https://example.org/a --stage none"; do
  case "$bad" in "test run.log"*) set -- "test run.log" --stage a ;; *) set -- $bad ;; esac
  run evidence proof "$@" && fail "PART F · taken: $bad"; [ "$(ls -R "$REPO/.github/loop-runs"; cksum < "$(file proof)")" = "$was" ] || fail "PART F · a refused command changed something: $bad"
done
ok evidence proof "https://example.org/50%.png?v=1" --public yes
# Git carries a log that the repository ignores everywhere else, byte for byte, to whoever clones.
printf '*.log\n' > "$REPO/.gitignore"; printf '* text=auto\n' > "$REPO/.gitattributes"; printf 'a\r\nb\r\n' > "$REPO/src/dos.log"; ok evidence proof dos.log; grep -q 'to everyone' "$WORK/said" || fail "PART F · nobody was told that Git ignores it: $(cat "$WORK/said")"
long="$(printf 'n%.0s' $(seq 240)).txt"; echo long > "$REPO/src/$long"; ok evidence proof "$long"
git -C "$REPO" add .github/loop-runs 2>/dev/null; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm runs -- .github/loop-runs; git clone -q "$REPO" "$WORK/cloned"
for uri in $(at proof '.evidence[] | select(.uri | startswith("proof")) | .uri'); do cmp -s "$REPO/.github/loop-runs/$uri" "$WORK/cloned/.github/loop-runs/$uri" || fail "PART F · another file in a clone: $uri"; done
printf '*.log\n' > "$REPO/.github/loop-runs/.gitignore"; echo two > "$REPO/src/two.log"; ok evidence proof two.log; grep -q 'git add -f' "$WORK/said" || fail "PART F · a file that Git leaves behind: $(cat "$WORK/said")"
run evidence proof big.bin || true; grep -qF -- '--file big.bin' "$WORK/said" || fail "PART F · the way out: $(cat "$WORK/said")"
states() { collect ", \"loopRuns\": \"$REPO/.github/loop-runs/*.json\""; jq -r '.loopRuns[] | select(.title == "Proof") | .extensions["chief.portfolio"].evidence | join(" ")' "$WORK/snapshot.json"; }
[ "$(states)" = 'same remote remote remote same same same' ] || fail "PART F · what is still so: $(states)"; echo more >> "$KEPT"; [ "$(states)" = 'changed remote remote remote same same same' ] || fail "PART F · a changed file: $(states)"
rm "$KEPT"; [ "$(states)" = 'missing remote remote remote same same same' ] || fail "PART F · a file that is gone: $(states)"
ok evidence proof "test run.log" --stage a; [ "$(states)" = 'same remote remote remote same same same' ] || fail "PART F · a copy that was lost: $(states)"
echo more >> "$KEPT"; ok evidence proof "test run.log" --stage a; [ "$(states)" = 'same remote remote remote same same same' ] || fail "PART F · a copy that was altered: $(states)"
ok round proof a failed; ok round proof a running; ok evidence proof "test run.log" --stage a
is proof '[.lanes[0].stages[0].rounds[].evidenceIds | join(" ")] | join("|")' "e1|e8" "PART F · the same file for the next round"; is proof '[.evidence[0].uri == .evidence[7].uri] | tostring' '[true]' "PART F · one copy for both"
echo "  ok   PART F — evidence has its hash, whether it is still that is checked, and a refused piece leaves nothing behind"

# ── PART E ───────────────────────────────────────────────────────────────────
( cd "$REPO/src" && "$ROOT/bin/chief" track skill ) > "$WORK/said" 2>&1 || fail "PART E · $(cat "$WORK/said")"
cmp -s "$ROOT/scripts/roadmap-tracker.mjs" "$REPO/scripts/roadmap-tracker.mjs" || fail "PART E · the script is not there"
grep -q '^name: loop-status$' "$REPO/.claude/skills/loop-status/SKILL.md" || fail "PART E · the skill is not there"
# The lines that the skill shows, each in a shell of its own as an agent runs them, make a whole run.
sed -n '/^node .* run /{ s/--stage <stage>/--stage port/; s/<lane>/skill/g; s/<stage>/map/g; s/<question-id>/store/; s/<option>/pg/; s|<file>|scripts/roadmap-tracker.mjs|; p; }' "$REPO/.claude/skills/loop-status/SKILL.md" > "$WORK/shown"
[ "$(wc -l < "$WORK/shown" | tr -d ' ')" = 9 ] || fail "PART E · the skill shows: $(cat "$WORK/shown")"
while IFS= read -r line; do
  case "$line" in *' finish '*) run stage skill map passed; run stage skill port skipped ;; esac
  ( cd "$REPO" && bash -c "$line" ) > "$WORK/said" 2>&1 </dev/null || fail "PART E · $line: $(cat "$WORK/said")"
done < "$WORK/shown"
valid "$(file skill)" "PART E · the run the skill shows"; is skill .status complete "PART E · the run the skill shows"
( cd "$REPO" && node scripts/roadmap-tracker.mjs run round pier one passed ) > "$WORK/said" 2>&1 || fail "PART E · the copy: $(cat "$WORK/said")"
( cd "$REPO" && echo '// changed' >> scripts/roadmap-tracker.mjs && "$ROOT/bin/chief" track skill ) > "$WORK/said" 2>&1 && fail "PART E · a copy that drifted was passed over"
grep -qF "chief track vendor" "$WORK/said" || fail "PART E · the way out: $(cat "$WORK/said")"
echo "  ok   PART E — the skill and the script are all that a loop's repository needs"
echo "LOOP-RUN PASS — one file per run, valid at every step, read once and only where it is switched on"
