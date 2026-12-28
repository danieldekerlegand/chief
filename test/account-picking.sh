#!/usr/bin/env bash
# test/account-picking.sh — a run starts on a listed account whose usage window is open.
#   PART A  the choice: order, limits, refusals, what lifts them, and which opens first.
#   PART B  the list: none, one that cannot be used, and that no credential is ever read.
#   PART C  real runs: one hits the limit of the first account, and the next starts on the second.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "ACCOUNT-PICKING FAIL: $*" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "ACCOUNT-PICKING SKIP — jq not installed"; exit 0; }
export CHIEF_RUNS="$WORK/runs" CHIEF_REPOS="$WORK/repos" CHIEF_PREFIX="$WORK/prefix"; mkdir -p "$CHIEF_RUNS" "$CHIEF_PREFIX"
LIST="$CHIEF_PREFIX/accounts.list"
. "$ROOT/engine/otlp.sh"; . "$ROOT/engine/accounts.sh"
NOW="$(date +%s)"
mkdir "$WORK/keys"; for one in a b c; do echo "ANTHROPIC_API_KEY=sk-secret-$one" > "$WORK/keys/$one.env"; done

log() { jq -nc --arg run "$1" --argjson ts "$((NOW - $2))" --arg event "$3" "{v:1, ts:\$ts, runId:\$run, repo:\"/r\", event:\$event} + ${4:-null}" >> "$CHIEF_RUNS/$1.events.jsonl"; }
on() { log "$1" "$2" run.started "{detail:\"provider=fake\", run:{provider:\"${4:-claude}\", account:\"any\", account_env:$([ -n "$3" ] && echo "\"$WORK/keys/$3.env\"" || echo null), preset:${5:-null}}}"; }
# picks WANT WHY — what is chosen for claude, by name.
picks() { account_pick claude 2> "$WORK/said" || fail "$2: $(cat "$WORK/said")"; [ "$ACCOUNT_PICK_LABEL" = "$1" ] || fail "$2: chose '$ACCOUNT_PICK_LABEL', not '$1': $(cat "$WORK/said")"; }
said() { grep -q "$1" "$WORK/said" || fail "$2: $(cat "$WORK/said")"; }

# ── PART A ───────────────────────────────────────────────────────────────────
printf '# mine\n\nmain claude -\npool-b  claude   %s\nother codex %s\npool-c claude %s' "$WORK/keys/b.env" "$WORK/keys/a.env" "$WORK/keys/c.env" > "$LIST"
picks main "PART A · the first, when nothing is known"; [ -z "$ACCOUNT_PICK_ENV" ] || fail "PART A · the login that is there has no env file"
on x1 500 "" codex; log x1 400 tasklist.rate-limited "{name:\"t\", limit:{retry_at:$((NOW + 900))}}"; picks main "PART A · another provider's limit"
on r1 500 ""; log r1 400 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; log r1 400 tasklist.rate-limit-wait "{name:\"t\", limit:{retry_at:$((NOW + 900))}}"
picks pool-b "PART A · a run without a name was on the login that is there"; [ "$ACCOUNT_PICK_ENV" = "$WORK/keys/b.env" ] || fail "PART A · its env file"
said '^accounts: main is at its usage limit until about ' "PART A · why"; said '^accounts: this run is on pool-b$' "PART A · what"
on r0 350 "" claude '"local"'; log r0 340 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; picks pool-b "PART A · a preset that worked opens no account"
on r2 300 b; log r2 200 tasklist.provider-unavailable '{name:"t", refusal:"exhausted"}'; picks pool-c "PART A · nothing left to spend"; said 'pool-b was refused' "PART A · why, for a refusal"
on r3 100 c; log r3 90 tasklist.provider-unavailable '{name:"t", refusal:"transient"}'; picks pool-c "PART A · an outage is not the account's"
log r3 80 tasklist.rate-limited "{name:\"t\", limit:{retry_at:$((NOW + 300))}}"
picks pool-c "PART A · all shut, and this one opens first"; said 'every account that is listed for claude is shut; pool-c is the first to open' "PART A · all shut"
log r1 60 agent.turn '{name:"t", usage:{output_tokens:0}}'; log r1 60 tasklist.rate-limit-wait "{name:\"t\", limit:{retry_at:$((NOW + 900))}}"; picks pool-c "PART A · a turn that was refused lifts nothing"
log r1 55 agent.turn '{name:"t"}'; log r1 55 tasklist.stalled '{name:"t"}'; picks pool-c "PART A · nor does one that says nothing of itself"
log r1 54 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; log r1 54 tasklist.suspected-limit '{name:"t"}'; picks pool-c "PART A · nor one that may have hit a limit"
log r1 50 agent.turn '{name:"u", usage:{cost_usd:0.1}}'; picks pool-c "PART A · nor does another tasklist's, which may have begun before"
log r1 40 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; picks main "PART A · a turn that worked does"
on r4 30000 c; log r4 29000 tasklist.provider-unavailable '{name:"t", refusal:"credential"}'; log r3 20 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; sed -i.bak /^main/d "$LIST"; picks pool-c "PART A · an old refusal is forgotten"
on r5 15 b; log r5 10 story.passed '{name:"z"}'; log r5 10 agent.turn '{name:"z"}'; log r3 9 agent.turn '{name:"t", usage:{cost_usd:0.1}}'; picks pool-b "PART A · a later run worked on the account that had been refused"
log r5 5 tasklist.provider-unavailable '{name:"z", refusal:"credential"}'; log r3 5 tasklist.provider-unavailable '{name:"t", refusal:"exhausted"}'
picks pool-b "PART A · all refused"; said 'nothing says which opens first' "PART A · all refused"; grep -q waits "$WORK/said" && fail "PART A · it does not wait"
ln -s "$CHIEF_RUNS" "$WORK/link"; ( CHIEF_RUNS="$WORK/link"; picks pool-b "x"; said 'every account' "PART A · a folder of runs behind a link" ) || exit 1
account_pick claude pool-c 2> "$WORK/said"; [ "$ACCOUNT_PICK_ENV" = "$WORK/keys/c.env" ] || fail "PART A · an account by its name"
account_pick claude nobody 2> "$WORK/said"; [ -z "$ACCOUNT_PICK_LABEL$ACCOUNT_PICK_ENV" ] || fail "PART A · a name that is not listed"; said "nobody is not in the list" "PART A · a name that is not listed"
echo "  ok   PART A — the first that is open, or the one that opens first"

# ── PART B ───────────────────────────────────────────────────────────────────
refuses() { printf '%b\n' "$1" > "$LIST"; account_pick claude 2> "$WORK/said" && fail "PART B · taken: $1"; said "$2" "PART B · $1"; }
refuses 'a b claude -' 'accounts.list:1: want NAME PROVIDER'; refuses '\na claude' ":2: want the env file's whole path"; refuses 'a claude keys/a.env' 'whole path'
refuses "a claude $WORK/keys/none.env" 'no readable credential env file'; refuses 'a claude -\na claude -' 'there twice'; ln -s a.env "$WORK/keys/link"; refuses "a claude $WORK/keys/a.env\nb claude $WORK/keys/link" 'the same account'; rm "$WORK/keys/link"
refuses 'a;b claude -' 'a name has only'; refuses 'a gemini -' 'the provider is claude'; refuses 'a claude -\nb claude -' 'the same account'
refuses 'ANTHROPIC_API_KEY=sk-secret-x' 'a name has only'; grep -q secret "$WORK/said" && fail "PART B · it repeats what may be a key"
refuses 'a claude sk-secret-x' 'whole path'; grep -q secret "$WORK/said" && fail "PART B · it repeats what may be a key"
printf 'a claude %s  \r\n\r\n' "$WORK/keys/a.env" > "$LIST"; picks a "PART B · a list from Windows"
printf 'x codex -\n' > "$LIST"; picks "" "PART B · none for this provider"; [ ! -s "$WORK/said" ] || fail "PART B · it spoke"
rm "$LIST"; ln -s "$WORK/none" "$LIST"; account_pick claude 2> /dev/null && fail "PART B · a link to nothing"
rm "$LIST"; picks "" "PART B · no list"; [ ! -s "$WORK/said" ] || fail "PART B · it spoke without a list"
( export CHIEF_ACCOUNTS_FILE="$WORK/none"; account_pick claude 2> /dev/null ) && fail "PART B · a list that was named and is not there"
echo "  ok   PART B — no list changes nothing, and one that cannot be used stops the run"

# ── PART C ───────────────────────────────────────────────────────────────────
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
rm -f "$CHIEF_RUNS"/*; mkdir "$WORK/bin" "$WORK/repo"
cat > "$WORK/bin/claude" <<'FAKE'
#!/usr/bin/env bash
cat > /dev/null; echo "${ANTHROPIC_API_KEY:-none}" >> "$SEEN"
# What is behind a link is swapped while the run goes on, as Kubernetes does with a secret.
if [ -d "${MOUNT:-}/v1" ]; then mkdir "$MOUNT/v2"; cp "$MOUNT/v1/key" "$MOUNT/v2/key"; ln -sfn v2 "$MOUNT/data"; rm "$MOUNT/v1/key"; rmdir "$MOUNT/v1"; exit 0; fi
case "${ANTHROPIC_API_KEY:-}" in *-a) echo "Claude AI usage limit reached|$(($(date +%s) + 7200))"; exit 0 ;; esac
prd=.chief/state/prd.json; name="$(jq -r .branchName "$prd" | sed 's#^chief/##')"; echo done > "$name.txt"
for f in "$prd" "tasks/chief/$name.json"; do jq '.userStories[].passes = true' "$f" > "$f.new" && mv "$f.new" "$f"; done
git add -A > /dev/null 2>&1; git commit -qm "feat: US-1 - it" > /dev/null 2>&1; echo "<promise>COMPLETE</promise>"
FAKE
chmod +x "$WORK/bin/claude"; export SEEN="$WORK/seen" PATH="$WORK/bin:$PATH" RATE_LIMIT_RETRY=0 RATE_LIMIT_REDISPATCH_MAX=0
cd "$WORK/repo"; git init -q -b main; git commit -q --allow-empty -m init; "$ROOT/bin/chief" init > /dev/null; rm -f tasks/chief/example.json
printf '#!/usr/bin/env bash\nexit 0\n' > .chief/verify.sh; chmod +x .chief/verify.sh
echo '{"project":"p","branchName":"chief/it","description":"d","iters":2,"dependsOn":[],"touches":[],"warmup":[],"userStories":[{"id":"US-1","title":"it","description":"","acceptanceCriteria":["it"],"passes":false,"notes":""}]}' > tasks/chief/it.json
git add -A; git commit -qm setup
printf 'pool-a claude %s\npool-b claude %s\n' "$WORK/keys/a.env" "$WORK/keys/b.env" > "$LIST"
"$ROOT/bin/chief" run > "$WORK/run1" 2>&1 || true; "$ROOT/bin/chief" run > "$WORK/run2" 2>&1 || true
[ "$(uniq "$SEEN" | tr '\n' ' ')" = "sk-secret-a sk-secret-b " ] || fail "PART C · the runs spent $(tr '\n' ' ' < "$SEEN"): $(tail -20 "$WORK/run2")"
grep -q 'accounts: pool-a is at its usage limit' "$WORK/run2" || fail "PART C · nobody was told: $(head -5 "$WORK/run2")"
[ -n "$(git log --oneline --grep=US-1 main)" ] || fail "PART C · the second run did not merge: $(tail -20 "$WORK/run2")"
grep -h '"run.started"' "$CHIEF_RUNS"/*.events.jsonl | jq -se --arg env "$WORK/keys/b.env" --arg keys "$(cd -P "$WORK/keys" && pwd)/" 'any(.run == {provider: "claude", account: "pool-b", account_env: $env, account_file: ($env | sub("^.*/keys/"; $keys)), preset: null})' > /dev/null || fail "PART C · the log does not say which"
"$ROOT/bin/chief" run --account-env "$WORK/keys/a.env" -n > "$WORK/run3" 2>&1; grep -q '^accounts:' "$WORK/run3" && fail "PART C · somebody named one, and it chose"
printf 'paid opencode %s\n' "$WORK/keys/a.env" > "$LIST"
CHIEF_LOCAL_ENDPOINT=http://127.0.0.1:9/v1 CHIEF_LOCAL_MODEL=x/y "$ROOT/bin/chief" run --local -n > "$WORK/run4" 2>&1; grep -q '^accounts:' "$WORK/run4" && fail "PART C · a preset was sent to a listed account"
"$ROOT/bin/chief" run --opencode -n > "$WORK/run5" 2>&1; grep -q '^accounts: this run is on paid' "$WORK/run5" || fail "PART C · without the preset it is: $(cat "$WORK/run5")"
# The same file, written another way, is the same account; and what is set, by a flag or by the run around this one, wins.
rm -f "$CHIEF_RUNS"/*; printf 'pool-a claude %s\npool-b claude %s\n' "$WORK/keys//a.env" "$WORK/repo/../keys/b.env" > "$LIST"
jq '.branchName = "chief/two" | .userStories[].passes = false' tasks/chief/completed/it.json > tasks/chief/two.json; git add -A; git commit -qm two
"$ROOT/bin/chief" run --account-env ../keys/a.env > "$WORK/run6" 2>&1 || true
"$ROOT/bin/chief" run -n > "$WORK/run7" 2>&1; grep -q '^accounts: this run is on pool-b' "$WORK/run7" || fail "PART C · a path from here: $(head -5 "$WORK/run7")"
CHIEF_ACCOUNT_LABEL=mine "$ROOT/bin/chief" run -n > "$WORK/run8" 2>&1; grep -q '^accounts: this run' "$WORK/run8" && fail "PART C · a run that has its account chose another"
"$ROOT/bin/chief" run --account-label pool-a -n > "$WORK/run8" 2>&1; grep -q '^accounts: this run is on pool-a, as you asked' "$WORK/run8" || fail "PART C · an account by its name: $(head -5 "$WORK/run8")"
CHIEF_ACCOUNT_ENV_FILE="$WORK/keys/b.env" "$ROOT/bin/chief" run --account-label pool-a -n > "$WORK/run8" 2>&1; grep -q 'this run is on pool-a' "$WORK/run8" || fail "PART C · a flag beats a setting"
CHIEF_ACCOUNT_ENV_FILE="$WORK/keys/b.env" "$ROOT/bin/chief" run -n > "$WORK/run8" 2>&1; grep -q '^accounts:' "$WORK/run8" && fail "PART C · a setting beats the list"
# A run keeps the path that it was given, and so does the log, whatever is behind it by then.
mkdir -p "$WORK/mount/v1"; cp "$WORK/keys/b.env" "$WORK/mount/v1/key"; ln -s v1 "$WORK/mount/data"; ln -s data/key "$WORK/mount/pool.env"
MOUNT="$WORK/mount" "$ROOT/bin/chief" run --account-env "$WORK/mount/pool.env" > "$WORK/run10" 2>&1 || fail "PART C · a key that was swapped: $(tail -20 "$WORK/run10")"
[ -d "$WORK/mount/v2" ] && [ -f tasks/chief/completed/two.json ] || fail "PART C · a key that was swapped, and the run did not merge"
grep -h '"run.started"' "$CHIEF_RUNS"/*.events.jsonl | jq -se --arg env "$WORK/mount/pool.env" 'any(.run.account == "pool" and .run.account_env == $env)' > /dev/null || fail "PART C · the log has another path than the one that was given"
# A link that is pointed at another account after a limit does not take the limit with it; and one that leads nowhere stops nobody.
rm -f "$CHIEF_RUNS"/*; ln -s a.env "$WORK/keys/current.env"
jq '.branchName = "chief/three" | .userStories[].passes = false' tasks/chief/completed/it.json > tasks/chief/three.json; git add -A; git commit -qm three
"$ROOT/bin/chief" run --account-env "$WORK/keys/current.env" > "$WORK/run11" 2>&1 || true
for to in b.env current.env; do ln -sfn "$to" "$WORK/keys/current.env"; "$ROOT/bin/chief" run -n > "$WORK/run12" 2>&1
  grep -q '^accounts: this run is on pool-b' "$WORK/run12" || fail "PART C · a link that was pointed at $to: $(head -5 "$WORK/run12")"; done
sed 's/,"run":{[^}]*}//' "$CHIEF_RUNS"/*.events.jsonl > "$WORK/old"; cp "$WORK/old" "$CHIEF_RUNS/old.events.jsonl"
"$ROOT/bin/chief" run -n > "$WORK/run13" 2>&1; grep -q 'before 0.9.143' "$WORK/run13" || fail "PART C · an older log went unsaid"
echo 'torn {' > "$CHIEF_RUNS/torn.events.jsonl"; "$ROOT/bin/chief" run -n > "$WORK/run9" 2>&1; grep -q 'could not be read: 1;' "$WORK/run9" || fail "PART C · a line that was cut off went unsaid"
grep -rl 'sk-secret'   "$CHIEF_RUNS" "$CHIEF_PREFIX" "$WORK"/run? "$WORK/repo" > "$WORK/leaks" && fail "PART C · a credential in $(cat "$WORK/leaks")"
echo "  ok   PART C — a limit on the first account sends the next run to the second"
echo "ACCOUNT-PICKING PASS — a run starts on an account that is open"
