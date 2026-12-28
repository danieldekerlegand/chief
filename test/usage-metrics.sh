#!/usr/bin/env bash
# test/usage-metrics.sh — `chief usage --prometheus` and `--otlp`: what the runs came to, for a dashboard.
#   PART A  outcomes, times, tokens, cost and limits, by repository and provider.
#   PART B  what was not reported has no line, and is counted as not reported.
#   PART C  the same figures as OpenTelemetry metrics; one form at a time; nothing to read.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "USAGE-METRICS FAIL: $*" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "USAGE-METRICS SKIP — jq not installed"; exit 0; }
export CHIEF_RUNS="$WORK/runs"; mkdir -p "$CHIEF_RUNS"
NOW="$(date +%s)"

# say RUN REPO SECONDS-AGO EVENT [JSON FIELDS] — one line of that run's log, as the engine writes it.
say() { jq -nc --arg run "$1" --arg repo "$2" --argjson ts "$((NOW - $3))" --arg event "$4" \
  "{v:1, schema:\"chief.event/1\", ts:\$ts, runId:\$run, repo:\$repo, event:\$event, name:null, story:null, state:null, detail:null, usage:null, limit:null} + ${5:-null}" >> "$CHIEF_RUNS/$1.events.jsonl"; }
figures() { "$ROOT/bin/chief" usage --prometheus "$@" > "$WORK/out" 2> "$WORK/said" || fail "$(cat "$WORK/said")"; }
has() { grep -qxF -- "$1" "$WORK/out" || fail "$2: no line $1 in
$(grep "^${1%%\{*}" "$WORK/out" || echo nothing)"; }

A='repo="api",path="/home/ann/api",provider="claude"'; B='repo="api",path="/srv/api",provider="codex"'
say one /home/ann/api 900 run.started '{state:"running", detail:"base=main parallel=1 provider=claude automerge=1 names: x provider=fake"}'
say one /home/ann/api 890 tasklist.launched '{name:"auth", state:"running"}'
say one /home/ann/api 850 agent.turn '{name:"auth", usage:{input_tokens:1200, output_tokens:0, cost_usd:0.25, duration_ms:30000, model:"m-1"}}'
say one /home/ann/api 800 agent.turn '{name:"auth", usage:{input_tokens:0, model:"m-1"}}'   # refused: the limit follows
say one /home/ann/api 800 tasklist.rate-limit-wait "{name:\"auth\", state:\"rate-limited\", limit:{hit:true, retry_at:$((NOW - 740)), waits:1}}"
say one /home/ann/api 700 agent.turn '{name:"auth", usage:{input_tokens:300, output_tokens:40, cost_usd:0.5, model:"m-1"}}'
say one /home/ann/api 690 agent.turn '{name:"auth", usage:{input_tokens:null, model:"m-1"}}'
say one /home/ann/api 660 tasklist.verify-failed '{name:"auth", state:"failed"}'
say one /home/ann/api 655 tasklist.launched '{name:"auth", state:"running"}'
say one /home/ann/api 610 tasklist.merged '{name:"auth", state:"done"}'
say one /home/ann/api 600 run.finished '{state:"merged"}'
# The same folder's name somewhere else, with a provider that reports nothing; it is still going, and asleep.
say two /srv/api 500 run.started '{state:"running", detail:"provider=codex"}'
say two /srv/api 490 tasklist.launched '{name:"pay", state:"running"}'
say two /srv/api 400 agent.turn '{name:"pay"}'
say two /srv/api 300 agent.turn '{name:"pay"}'
say two /srv/api 300 tasklist.rate-limit-wait "{name:\"pay\", state:\"rate-limited\", limit:{hit:true, retry_at:$((NOW + 9000))}}"
printf 'pid=%s\nrunid=two\n' "$$" > "$CHIEF_RUNS/$$.run"
# One that was killed, in a folder whose name needs care, stopped by a limit that gave no time.
say three '/srv/o"dd\' 200 tasklist.launched '{name:"a", state:"running"}'
say three '/srv/o"dd\' 190 tasklist.rate-limited '{name:"a", state:"rate-limited", limit:{hit:true}}'
say three '/srv/o"dd\' 180 tasklist.rate-limit-wait "{name:\"b\", state:\"rate-limited\", limit:{hit:true, retry_at:$((NOW - 100))}}"
printf 'torn {' >> "$CHIEF_RUNS/three.events.jsonl"
say decisions /srv/api 10 tasklist.decision '{name:"a", state:"proceed"}'

# ── PART A ───────────────────────────────────────────────────────────────────
figures
has "chief_runs{$A,outcome=\"merged\"} 1" "PART A"; has "chief_runs{$B,outcome=\"running\"} 1" "PART A"
has "chief_run_seconds{$A} 300" "PART A"; has "chief_last_run_end_timestamp_seconds{$A} $((NOW - 600))" "PART A"
has "chief_tasklists{$A,outcome=\"merged\"} 1" "PART A · a tasklist counts once, by its last end"; has "chief_tasklists{$B,outcome=\"running\"} 1" "PART A"
has "chief_agent_turns{$A,model=\"m-1\"} 3" "PART A"; has "chief_agent_seconds{$A,model=\"m-1\"} 30" "PART A"
has "chief_input_tokens{$A,model=\"m-1\"} 1500" "PART A"; has "chief_output_tokens{$A,model=\"m-1\"} 40" "PART A"; has "chief_cost_usd{$A,model=\"m-1\"} 0.75" "PART A"
has "chief_usage_limit_hits{$A} 1" "PART A"; has "chief_usage_limit_wait_seconds{$A} 60" "PART A · until the time that was named"
has "chief_usage_limit_retry_timestamp_seconds{$B} $((NOW + 9000))" "PART A"
waited="$(sed -n "s/^chief_usage_limit_wait_seconds{.*codex.*} //p" "$WORK/out")"; [ "$waited" -ge 300 ] && [ "$waited" -lt 400 ] || fail "PART A · a wait that is going on: $waited"
has 'chief_runs{repo="o\"dd\\",path="/srv/o\"dd\\",outcome="unfinished"} 1' "PART A · a killed run, and a name with a quote"
has 'chief_tasklists{repo="o\"dd\\",path="/srv/o\"dd\\",outcome="rate-limited"} 1' "PART A"
[ "$(grep -v '^#' "$WORK/out" | sed 's/ [^ ]*$//' | sort | uniq -d)" = "" ] || fail "PART A · a line twice"
[ "$(grep -c '^# TYPE chief_runs ' "$WORK/out")" = 1 ] || fail "PART A · a type twice"
C='repo="o\"dd\\",path="/srv/o\"dd\\"'
has "chief_usage_limit_retry_timestamp_seconds{$C} $((NOW - 100))" "PART A · a wait of unknown length still has its time to try again"
has "chief_unreadable_lines 1" "PART A · a torn line, and the next log is whole"
# A run that began three days ago and ended within the last one: only that day counts.
say long /srv/long 259200 run.started '{detail:"provider=claude"}'; say long /srv/long 259000 tasklist.launched '{name:"l"}'
say long /srv/long 100000 agent.turn '{name:"l", usage:{cost_usd:9}}'; say long /srv/long 90000 tasklist.rate-limit-wait "{name:\"l\", limit:{retry_at:$((NOW - 80000))}}"
say long /srv/long 75000 agent.turn '{name:"l", usage:{cost_usd:2}}'; say long /srv/long 70000 run.finished '{state:"failed"}'
figures --days 1; L='repo="long",path="/srv/long",provider="claude"'; has "chief_cost_usd{$L} 2" "PART A · --days"
for part in run_seconds:16400 usage_limit_wait_seconds:6400; do got="$(sed -n "s/^chief_${part%:*}{$(printf '%s' "$L" | sed 's#/#.#g')} //p" "$WORK/out")"
  [ "$((got - ${part#*:}))" -ge -60 ] && [ "$((got - ${part#*:}))" -le 60 ] || fail "PART A · --days cuts ${part%:*}: $got"; done
# Parked for good after a limit that was waited out: the later time counts. One that goes on in silence is still a run.
say park /srv/park 900 run.started '{detail:"provider=claude"}'; say park /srv/park 800 tasklist.rate-limit-wait "{name:\"p\", limit:{retry_at:$((NOW - 700))}}"
say park /srv/park 690 agent.turn '{name:"p", usage:{cost_usd:0.1}}'; say park /srv/park 680 agent.turn '{name:"p", usage:{cost_usd:0.2}}'
say park /srv/park 600 tasklist.rate-limited "{name:\"p\", limit:{retry_at:$((NOW + 500))}}"; say park /srv/park 599 run.finished '{state:"held"}'
sed 's/"two"/"quiet"/; s/"ts":[0-9]*/"ts":'$((NOW - 100000))'/' "$CHIEF_RUNS/two.events.jsonl" | sed 's#/srv/api#/srv/quiet#' > "$CHIEF_RUNS/quiet.events.jsonl"
printf 'pid=%s\nrunid=quiet\n' "$$" > "$CHIEF_RUNS/quiet.run"
figures --days 1; P='repo="park",path="/srv/park",provider="claude"'; has "chief_usage_limit_retry_timestamp_seconds{$P} $((NOW + 500))" "PART A · parked, and the run is over"
has "chief_usage_limit_wait_seconds{$P} 100" "PART A · only the wait that is known"; has "chief_cost_usd{$P} 0.3" "PART A · no noise in a sum"
has 'chief_runs{repo="quiet",path="/srv/quiet",provider="codex",outcome="running"} 1' "PART A · --days, and a run that goes on"
rm "$CHIEF_RUNS/park.events.jsonl" "$CHIEF_RUNS/quiet.events.jsonl" "$CHIEF_RUNS/quiet.run"
figures --repo "$WORK"; grep -v unreadable "$WORK/out" > "$WORK/none" || true; [ ! -s "$WORK/none" ] || fail "PART A · another repository"
echo "  ok   PART A — outcomes, times, tokens, cost and limits, by repository and provider"

# ── PART B ───────────────────────────────────────────────────────────────────
figures
has "chief_agent_turns{$B} 1" "PART B"; has "chief_agent_turns_unmeasured{$B,of=\"cost\"} 1" "PART B"; has "chief_agent_turns_unmeasured{$A,model=\"m-1\",of=\"tokens\"} 1" "PART B"; has "chief_agent_turns_unmeasured{$A,model=\"m-1\",of=\"time\"} 2" "PART B"
grep -E '^chief_(input_tokens|output_tokens|total_tokens|cost_usd|agent_seconds).*codex' "$WORK/out" && fail "PART B · a figure that nobody reported"
grep -E '^chief_total_tokens' "$WORK/out" && fail "PART B · a total that nobody reported"
grep -E '^chief_(usage_limit_wait|run_seconds).*o\\"dd' "$WORK/out" && fail "PART B · a time that nobody knows"
grep -q 'null' "$WORK/out" && fail "PART B · null"
echo "  ok   PART B — what was not reported has no line, and is never a zero"

# ── PART C ───────────────────────────────────────────────────────────────────
"$ROOT/bin/chief" usage --otlp > "$WORK/otlp"
jq -r '.resourceMetrics[].scopeMetrics[].metrics[] | .name as $n | .gauge.dataPoints[] | "\($n) \(.asDouble)"' "$WORK/otlp" | grep -v wait_seconds | sort > "$WORK/a"
grep -v '^#' "$WORK/out" | sed 's/{.*}//' | grep -v wait_seconds | sort > "$WORK/b"; cmp -s "$WORK/a" "$WORK/b" || fail "PART C · the two forms differ: $(diff "$WORK/a" "$WORK/b")"
for two in "--json --prometheus" "--prometheus --otlp"; do "$ROOT/bin/chief" usage $two > /dev/null 2>&1 && fail "PART C · $two"; done
jq -e '[.resourceMetrics[].scopeMetrics[].metrics[].unit | test("^(s|[{].+[}])$")] | all' "$WORK/otlp" > /dev/null || fail "PART C · a unit that a collector would add to the name"
export CHIEF_RUNS="$WORK/no-runs"; mkdir "$CHIEF_RUNS"; "$ROOT/bin/chief" usage --prometheus > "$WORK/out" 2> "$WORK/said" && fail "PART C · nothing to read was a report"
[ ! -s "$WORK/out" ] && [ -s "$WORK/said" ] || fail "PART C · nothing to read"
echo "  ok   PART C — the same figures for OpenTelemetry"
echo "USAGE-METRICS PASS — what the runs came to, for a dashboard"
