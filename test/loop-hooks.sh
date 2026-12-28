#!/usr/bin/env bash
# test/loop-hooks.sh — `chief track hooks`: Claude Code says when a loop's session stopped, failed or ended.
#
#   PART A  the command that is installed, run as Claude Code runs it, puts a halted loop on hold with the reason, and
#           the loop's next report takes it up again. Settings that were there stay.
#   PART B  it says nothing of a session that goes on, that is not the loop's, or that it cannot tell about.
#   PART C  a subagent is recorded with the stage and the round it was sent for, and nowhere when that is not plain.
#   PART D  it never fails and never prints: a Stop hook that exits 2 keeps the session from stopping.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "LOOP-HOOKS FAIL: $*" >&2; exit 1; }
for tool in node python3; do command -v "$tool" >/dev/null 2>&1 || { echo "LOOP-HOOKS SKIP — $tool not installed"; exit 0; }; done

REPO="$WORK/my repo"; mkdir -p "$REPO/.claude" "$REPO/src"; git -C "$REPO" init -q; printf '# r\n' > "$REPO/README.md"
export CLAUDECODE=1 CLAUDE_CODE_SESSION_ID=s1 CLAUDE_PROJECT_DIR="$REPO"
track() { ( cd "$REPO" && "$ROOT/bin/chief" track "$@" ) > "$WORK/said" 2>&1; }
ok() { track "$@" || fail "refused: $* — $(cat "$WORK/said")"; }
printf '{"permissions": {"allow": ["Bash(ls)"]}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "mine"}]}]}}' > "$REPO/.claude/settings.json"
track hooks && fail "PART A · hooks with nothing to call"
ok init; ok skill; ok hooks; sed -i.bak 's/2>.dev.null; node/; node/' "$REPO/.claude/settings.json"; rm "$REPO/.claude/settings.json.bak"; ok hooks   # an earlier version's line is replaced
SET="$REPO/.claude/settings.json"
[ "$(jq -r '[.permissions.allow[0], (.hooks.Stop | length), .hooks.Stop[0].hooks[0].command, (.hooks.SessionEnd | length)] | join(" ")' "$SET")" = 'Bash(ls) 2 mine 1' ] || fail "PART A · the settings: $(cat "$SET")"
# As Claude Code runs it: the settings' own command line, in a shell, where the session stands, with the event on stdin.
hook() { ( cd "$REPO/src" && printf '%s' "$1" | bash -c "$(jq -r --arg e "$(jq -r .hook_event_name <<<"$1")" '.hooks[$e][-1].hooks[0].command' "$SET")" ) > "$WORK/out" 2> "$WORK/err" || fail "a hook exited $?: $1"; [ ! -s "$WORK/out" ] || fail "a hook printed: $(cat "$WORK/out")"; }
event() { jq -nc --arg e "$1" --arg s "$2" --arg t "$WORK/transcript" --argjson more "${3:-null}" '{hook_event_name: $e, session_id: $s, transcript_path: $t} + $more'; }
says() { printf '%s\n' "$@" > "$WORK/transcript"; }
ASKED='{"type":"user","message":{"role":"user","content":"go"}}'
RESULT='{"type":"user","message":{"content":[{"type":"tool_result","content":"ok"}]}}'
QUIET='{"background_tasks":[],"session_crons":[]}'
run() { jq -r "$1" "$REPO"/.github/loop-runs/web-*.json; }
row() { jq -r '.loops[0] | "\(.status) \(.stage)"' "$REPO/.github/roadmap/roadmap.json"; }
held() { [ "$(run '"\(.status) \(.runtime.pauseReasons[-1])"')" = "paused $2" ] && [ "$(row)" = "paused $2" ] || fail "$1: $(run '.status, .runtime.pauseReasons[-1]') / $(row)"
  python3 "$ROOT/collectors/gauntlet/validate_observation.py" "$REPO"/.github/loop-runs/web-*.json >/dev/null || fail "$1 · the record"; python3 "$ROOT/collectors/gauntlet/validate_tracker.py" "$REPO/.github/roadmap/roadmap.json" > "$WORK/valid" 2>&1 || fail "$1 · the tracker: $(cat "$WORK/valid")"; track --check || fail "$1 · the README: $(cat "$WORK/said")"; }
going() { [ "$(run .status)" = active ] && [ "$(row)" = 'active critic' ] || fail "$1: $(run .status) / $(row)"; }
again() { ok run stage web map running; ok loop web; going "$1 · taken up again"; }
ok loop web --status active --stage critic --title Web; ok run start web --title Web --stages "map: Map it"
says "$ASKED" "$RESULT"
hook "$(event Stop s1 "$QUIET")"; held "PART A · nothing scheduled" 'Its session stopped with nothing scheduled'
[ "$(run '.nativeSessions[-1] | "\(.status) \(.attribution)"')" = 'waiting hook' ] || fail "PART A · the session's own state"
again "PART A"; [ "$(run '.nativeSessions[-1] | "\(.status) \(.attribution)"')" = 'unknown tracker' ] || fail "PART A · a session that went on"
hook "$(event StopFailure s1 '{"error":"rate_limit"}')"; held "PART A · a limit" 'The account reached its limit'; [ "$(run '.nativeSessions[-1].status')" = rate-limited ] || fail "PART A · a session at its limit"; again "PART A · after a limit"
ok run report web --status paused --summary "Out for lunch"; ok run report web --summary "Still out"; [ "$(run .status)" = paused ] || fail "PART A · a pause that the loop itself reported"; again "PART A · after a pause of its own"
hook "$(event SessionEnd s1)"; ok loop web --status active --round 3; [ "$(row)" = 'active critic' ] || fail "PART A · the reason outlived the pause: $(row)"
ok run report web; hook "$(event SessionEnd s1 '{"reason":"other"}')"; held "PART A · the end" 'Its session ended'; ok run report web --summary "Back"; [ "$(run .status)" = active ] || fail "PART A · a report took nothing up"; again "PART A · after the end"
ok add imp --wave 1 --title Import; ok loop web --item imp
for report in "round imp --score 7" "set imp review"; do hook "$(event SessionEnd s1)"; ok $report; [ "$(row)" = 'active critic' ] || fail "PART A · $report took nothing up: $(row)"; ok run report web; done
# Somebody else's session that looks after the item is not the loop.
hook "$(event StopFailure s1 '{"error":"rate_limit"}')"; CLAUDE_CODE_SESSION_ID=op ok set imp in-progress; CLAUDE_CODE_SESSION_ID=op ok round imp --score 8; held "PART A · another session set its item" 'The account reached its limit'; again "PART A · the loop itself"
ok add next --wave 1 --title Next; hook "$(event SessionEnd s1)"; ok set next in-progress; [ "$(row)" = 'active critic' ] || fail "PART A · the next item took nothing up: $(row)"; ok run report web
# An answer from a terminal is the operator's, and the loop is not back with it.
ok run ask web q --question Q --options "a: A"; hook "$(event SessionEnd s1)"; ( unset CLAUDECODE CLAUDE_CODE_SESSION_ID; ok run answer web q a ); held "PART A · answered in a terminal" 'Its session ended'; again "PART A · after the answer"
echo "  ok   PART A — a halted loop is on hold with the reason, and its next report takes it up again"

# ── PART B ───────────────────────────────────────────────────────────────────
sums() { cat "$REPO"/.github/loop-runs/*.json "$REPO/.github/roadmap/roadmap.json" | cksum; }
before="$(sums)"; still() { [ "$(sums)" = "$before" ] || fail "PART B · $1"; }
hook "$(event Stop s1 '{"background_tasks":[{"id":"x"}],"session_crons":[]}')"; still "work in the background"
hook "$(event Stop s1 '{"background_tasks":[],"session_crons":[{"id":"x"}]}')"; still "a schedule"
hook "$(event Stop s1)"; still "a Claude Code that does not say what is scheduled"
for tool in mcp__claude-code-remote__send_later CronCreate; do
  says "$ASKED" "{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"t\",\"name\":\"$tool\",\"input\":{}}]}}" "$RESULT" "$ASKED"; hook "$(event Stop s1 "$QUIET")"; still "$tool"
done
hook "$(event Stop s1 "$QUIET" | jq -c '.transcript_path = "/none"')"; still "no transcript"
hook "$(event SessionEnd s2)"; still "another session"
CLAUDE_CODE_SESSION_ID=s2 ok loop web; CLAUDE_CODE_SESSION_ID=s2 ok run stage web map running; before="$(sums)"
hook "$(event SessionEnd s1)"; still "a session that handed the loop on"
ok loop web --status blocked; ok run report web --status blocked; before="$(sums)"; hook "$(event SessionEnd s1)"; still "a loop that is blocked already"
ok loop web --status active --stage critic; ok run round web map judging
echo "  ok   PART B — nothing is said of a session that goes on, is another's, or cannot be told"

# ── PART C ───────────────────────────────────────────────────────────────────
agent() { local more="{\"agent_id\":\"$2\",\"agent_type\":\"critic\"}"; hook "$(event "Subagent$1" s1 "$more")"; }   # bash 3.2 would split it at the comma in there
where() { run --arg a "$1" '[.nativeSessions[] | select(.externalId == $a) | "\(.status) \(.attribution) \(.links[0].stageId) \(.links[0].roundId) \(.extensions["claude-code"].agentType)"] | join("|")'; }
run() { jq -r "$@" "$REPO"/.github/loop-runs/web-*.json; }
agent Start a7; ok run round web map passed; ok run stage web docs running; ok run round web docs running; agent Stop a7
[ "$(where a7)" = 'complete hook map map/r1 critic' ] || fail "PART C · a round that was over before its critic: $(where a7)"
ok run round web map running; agent Start a8; agent Stop a8; [ "$(where a8)" = 'complete hook null null critic' ] || fail "PART C · two open rounds: $(where a8)"
agent Stop a9; [ -z "$(where a9)" ] || fail "PART C · an agent nobody saw start"
hook "$(event StopFailure s1 '{"error":"rate_limit"}')"; ok run round web map passed; ok run report web --status blocked; agent Start d1; ok run round web docs passed; agent Stop d1
[ "$(where d1)" = 'complete hook docs docs/r1 critic' ] || fail "PART C · an agent sent while the run was on hold: $(where d1)"; again "PART C · on hold"
ok run start api --title Api --stages build; agent Start b1; agent Stop b1; [ -z "$(where b1)" ] && [ "$(jq '.nativeSessions | length' "$REPO"/.github/loop-runs/api-*.json)" = 1 ] || fail "PART C · two runs"
going "PART C · the loop goes on"; hook "$(event SessionEnd s1)"; held "PART C · the session is still the run's" 'Its session ended'; again "PART C"
hook "$(event SessionEnd s1)"; [ "$(cat "$REPO"/.github/loop-runs/*.json | jq -r .status | tr '\n' ' ')" = 'paused paused ' ] || fail "PART C · one of two runs went on"; ok run finish api cancelled; again "PART C"
# The loop works in a worktree, and the session stands in the main checkout. That one's copy of the run is not its own.
git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm x; git -C "$REPO" worktree add -q "$WORK/tree"
( cd "$WORK/tree" && CLAUDE_CODE_SESSION_ID=s3 "$ROOT/bin/chief" track run report web --summary "In the tree" && CLAUDE_CODE_SESSION_ID=s3 "$ROOT/bin/chief" track loop web ) >/dev/null 2>&1
ok run round web docs running; agent Start e1; ( cd "$WORK/tree" && "$ROOT/bin/chief" track run report web ) >/dev/null 2>&1
agent Stop e1; [ "$(jq '[.nativeSessions[] | select(.externalId == "e1")] | length' "$WORK"/tree/.github/loop-runs/web-*.json)" = 1 ] || fail "PART C · the loop moved to another worktree while its agent worked"
ok run round web docs passed; ( cd "$WORK/tree" && CLAUDE_CODE_SESSION_ID=s3 "$ROOT/bin/chief" track run report web ) >/dev/null 2>&1
hook "$(event SessionEnd s3)"; going "PART C · another checkout's copy"
[ "$(cat "$WORK"/tree/.github/loop-runs/web-*.json "$WORK/tree/.github/roadmap/roadmap.json" | jq -r '.status // .loops[0].status' | tr '\n' ' ')" = 'paused paused ' ] || fail "PART C · a loop in a worktree"
# Another session finishes the loop there: the end of the first one is nothing to it, and its old copy stays as it is.
ok run stage web map running; ok loop web --status active --stage critic
( cd "$WORK/tree" && CLAUDE_CODE_SESSION_ID=s3 "$ROOT/bin/chief" track run finish web incomplete && CLAUDE_CODE_SESSION_ID=s3 "$ROOT/bin/chief" track loop web --status complete ) >/dev/null 2>&1
before="$(sums)"; hook "$(event SessionEnd s1)"; still "a loop that was finished in another worktree"
# On hold here, and taken up from a clone, which knows only what was committed.
again "PART C · back again"; ok loop web --status active --stage critic; agent Start c1; hook "$(event SessionEnd s1)"; agent Stop c1; held "PART C · its last agent" 'Its session ended'; [ "$(where c1)" != '' ] || fail "PART C · an agent that ended after its session"
git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm y; git clone -q "$REPO" "$WORK/clone"
( cd "$WORK/clone" && CLAUDE_CODE_SESSION_ID=s4 "$ROOT/bin/chief" track loop web --round 4 && CLAUDE_CODE_SESSION_ID=s4 "$ROOT/bin/chief" track run report web ) >/dev/null 2>&1
[ "$(cat "$WORK"/clone/.github/loop-runs/web-*.json "$WORK/clone/.github/roadmap/roadmap.json" | jq -rc '.loops[0] // . | [.status, .stage, .extensions.held]')" = "$(printf '["active",null,null]\n["active","critic",null]')" ] || fail "PART C · taken up from a clone"
# The clone's work comes back while the first session is still open here: the loop is no longer its.
again "PART C · before the hand-over"; git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm z; git -C "$WORK/clone" fetch -q; git -C "$WORK/clone" checkout -q -f -B over FETCH_HEAD; sleep 1
( cd "$WORK/clone" && CLAUDE_CODE_SESSION_ID=s4 "$ROOT/bin/chief" track loop web --round 5 && CLAUDE_CODE_SESSION_ID=s4 "$ROOT/bin/chief" track run report web && git add -A && git -c user.name=t -c user.email=t@t commit -qm over ) >/dev/null 2>&1
git -C "$REPO" pull -q "$WORK/clone" over; before="$(sums)"; hook "$(event SessionEnd s1)"; still "a loop that another clone took over"
# A worktree is merged and removed, and its session goes on until it hits a limit. Two runs in two worktrees are two.
git -C "$REPO" worktree add -q -b pr1 "$WORK/pr1"; ( cd "$WORK/pr1" && "$ROOT/bin/chief" track loop web --status active --stage critic && "$ROOT/bin/chief" track run stage web docs passed && "$ROOT/bin/chief" track run stage web map running ) >/dev/null 2>&1
git -C "$REPO" worktree add -q -b pr2 "$WORK/pr2"; ( cd "$WORK/pr2" && "$ROOT/bin/chief" track run start api --title Api --stages build ) >/dev/null 2>&1
agent Start f1; agent Stop f1; [ -z "$(jq -r '.nativeSessions[] | select(.externalId == "f1") | .id' "$WORK/pr1"/.github/loop-runs/*.json "$WORK/pr2"/.github/loop-runs/*.json)" ] || fail "PART C · two runs in two worktrees"
( cd "$WORK/pr2" && "$ROOT/bin/chief" track run finish api cancelled ) >/dev/null 2>&1; agent Start f2
git -C "$WORK/pr1" add -A; git -C "$WORK/pr1" -c user.name=t -c user.email=t@t commit -qm pr1; git -C "$REPO" merge -q pr1; git -C "$REPO" worktree remove "$WORK/pr1"
agent Stop f2; [ "$(where f2)" = 'complete hook map null critic' ] || fail "PART C · an agent whose worktree is gone: $(where f2)"
hook "$(event StopFailure s1 '{"error":"rate_limit"}')"; held "PART C · its worktree is gone" 'The account reached its limit'; again "PART C · in the main checkout"
# The loop's own session goes on in a new worktree, and says so with nothing but a round: it is found there, and taken up there.
git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm r; before="$(sums)"; git -C "$REPO" worktree add -q -b pr3 "$WORK/pr3"
there() { ( cd "$WORK/pr3" && "$ROOT/bin/chief" track "$@" ) > "$WORK/said" 2>&1 || fail "refused: $* — $(cat "$WORK/said")"; }
its() { jq -r '.loops[0] | "\(.status) \(.stage)"' "$WORK/pr3/.github/roadmap/roadmap.json"; }
there round imp --score 8; hook "$(event StopFailure s1 '{"error":"rate_limit"}')"; [ "$(its)" = 'paused The account reached its limit' ] || fail "PART C · a round in another worktree: $(its)"
[ "$(row)" = 'active critic' ] || fail "PART C · the copy that the loop left: $(row)"; there set imp review; [ "$(its)" = 'active critic' ] || fail "PART C · taken up by a status: $(its)"
# Its worktree is merged and removed. The session was started in it, and stands in the main checkout.
hook "$(event SessionEnd s1)"; git -C "$WORK/pr3" add -A; git -C "$WORK/pr3" -c user.name=t -c user.email=t@t commit -qm pr3; ok run report web; git -C "$REPO" add -A; git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm s; git -C "$REPO" -c user.name=t -c user.email=t@t merge -q pr3 >/dev/null 2>&1 || ( cd "$REPO" && git checkout -q --theirs .github/loop-runs && git add -A && git -c user.name=t -c user.email=t@t commit -qm m )
git -C "$REPO" worktree remove --force "$WORK/pr3"; ok set imp in-progress; [ "$(row)" = 'active critic' ] || fail "PART C · taken up in the main checkout: $(row)"
CLAUDE_PROJECT_DIR="$WORK/pr3" hook "$(event SessionEnd s1)"; [ "$(row)" = 'paused Its session ended' ] || fail "PART C · a session whose own directory is gone: $(row)"
# A bare repository with worktrees next to it.
git clone -q --bare "$REPO" "$WORK/all/.bare"; git -C "$WORK/all/.bare" worktree add -q -b pr4 "$WORK/all/pr4"; git -C "$WORK/all/.bare" worktree add -q "$WORK/all/main" "$(git -C "$WORK/all/.bare" symbolic-ref --short HEAD)"
( cd "$WORK/all/pr4" && CLAUDE_CODE_SESSION_ID=s6 "$ROOT/bin/chief" track loop web --status active --stage critic && git add -A && git -c user.name=t -c user.email=t@t commit -qm pr4 && cd ../main && git merge -q pr4 && git worktree remove "$WORK/all/pr4" ) >/dev/null 2>&1 || fail "PART C · next to a bare repository"
event SessionEnd s6 | ( cd "$WORK/all/main" && node scripts/roadmap-tracker.mjs hook ); [ "$(jq -r '.loops[0].stage' "$WORK/all/main/.github/roadmap/roadmap.json")" = 'Its session ended' ] || fail "PART C · next to a bare repository"
again "PART C · the end"
# Outside Git a tracker works as it did.
mkdir -p "$WORK/plain/.github"; cp -R "$REPO/.github/roadmap" "$WORK/plain/.github/"; cp "$REPO/README.md" "$WORK/plain/"; ( cd "$WORK/plain"; export ROADMAP_ROOT="$WORK/plain" GIT_CEILING_DIRECTORIES="$WORK"; node "$ROOT/scripts/roadmap-tracker.mjs" loop web --status active ) > "$WORK/said" 2>&1 || fail "PART C · outside Git: $(cat "$WORK/said")"
echo "  ok   PART C — a subagent is recorded where it was sent, and a loop is found in the worktree it reports from"

# ── PART D ───────────────────────────────────────────────────────────────────
cp "$REPO/.github/roadmap/roadmap.json" "$WORK/state"; printf '<<<<<<< HEAD\n' > "$REPO/.github/roadmap/roadmap.json"
hook "$(event SessionEnd s1)"; [ "$(run .status)" = paused ] || fail "PART D · a tracker in a conflict kept the run's file from being written"
cp "$WORK/state" "$REPO/.github/roadmap/roadmap.json"
F="$(ls "$REPO"/.github/loop-runs/web-*.json)"; cp "$F" "$WORK/run"; ok loop web --status active --stage critic; printf '<<<<<<< HEAD\n' > "$F"
hook "$(event SessionEnd s1)"; [ "$(row)" = 'paused Its session ended' ] || fail "PART D · a run's file in a conflict kept the tracker from being written: $(row)"; cp "$WORK/run" "$F"
cp "$REPO/scripts/roadmap-tracker.mjs" "$WORK/script"; sed -i.bak 's/^  hook(/  hock(/' "$REPO/scripts/roadmap-tracker.mjs"; hook "$(event Stop s1 "$QUIET")"
rm "$REPO/scripts/roadmap-tracker.mjs"; hook "$(event Stop s1 "$QUIET")"; cp "$WORK/script" "$REPO/scripts/roadmap-tracker.mjs"
printf 'not json' | ( cd "$REPO" && node scripts/roadmap-tracker.mjs hook ) > "$WORK/out" 2>/dev/null || fail "PART D · no event"
mv "$SET" "$WORK/elsewhere.json"; printf ' \n' > "$WORK/elsewhere.json"; chmod 600 "$WORK/elsewhere.json"; ln -s "$WORK/elsewhere.json" "$SET"; ok hooks
[ -L "$SET" ] && [ "$(jq '.hooks | length' "$WORK/elsewhere.json")" = 5 ] && [ -n "$(find "$WORK/elsewhere.json" -perm 600)" ] || fail "PART D · settings that are a link"
printf '{' > "$SET"; track hooks && fail "PART D · settings that cannot be read"; [ "$(cat "$SET")" = '{' ] || fail "PART D · the settings were changed"
echo "  ok   PART D — a hook never fails, and settings that cannot be read are left alone"
echo "LOOP-HOOKS PASS — a loop whose session is gone does not go on saying that it is active"
