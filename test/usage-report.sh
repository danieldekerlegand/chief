#!/usr/bin/env bash
# `chief usage` aggregation over real-shaped event-log fixtures.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rc=$?; rm -rf "$WORK"; exit "$rc"' EXIT
fail() { echo "USAGE-REPORT FAIL: $*" >&2; exit 1; }
command -v jq >/dev/null || fail "jq required"

mkdir -p "$WORK/runs"
now="$(date +%s)"
repo="$WORK/repo"
mkdir -p "$repo"
repo="$(cd -P "$repo" && pwd)"

# One provider reported no usage at all, but did hit a limit and waited 60s.
printf '%s\n' \
  "{\"v\":1,\"schema\":\"chief.event/1\",\"ts\":$now,\"runId\":\"null-provider\",\"repo\":\"$repo\",\"event\":\"agent.turn\",\"usage\":null,\"limit\":null}" \
  "{\"v\":1,\"ts\":$now,\"runId\":\"null-provider\",\"repo\":\"$repo\",\"event\":\"story.passed\"}" \
  "{\"v\":1,\"schema\":\"chief.event/1\",\"ts\":$now,\"runId\":\"null-provider\",\"repo\":\"$repo\",\"event\":\"tasklist.rate-limit-wait\",\"usage\":null,\"limit\":{\"hit\":true,\"retry_at\":$((now + 60)),\"waits\":1,\"max_waits\":8}}" \
  "{\"v\":1,\"ts\":$((now + 60)),\"runId\":\"null-provider\",\"repo\":\"$repo\",\"event\":\"run.finished\"}" \
  > "$WORK/runs/null-provider.events.jsonl"

# A second provider reported usage on one turn and null on another.
printf '%s\n' \
  "{\"v\":1,\"schema\":\"chief.event/1\",\"ts\":$now,\"runId\":\"measured\",\"repo\":\"$repo\",\"event\":\"agent.turn\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5,\"total_tokens\":15,\"cost_usd\":0.25},\"limit\":null}" \
  "{\"v\":1,\"schema\":\"chief.event/1\",\"ts\":$now,\"runId\":\"measured\",\"repo\":\"$repo\",\"event\":\"agent.turn\",\"usage\":null,\"limit\":null}" \
  > "$WORK/runs/measured.events.jsonl"

json="$(CHIEF_RUNS="$WORK/runs" bash "$ROOT/bin/chief" usage --repo "$repo" --json)"
jq -e '
  (.runs | length) == 2 and
  (.total.turns == 3) and (.total.input_tokens == 10) and
  (.total.output_tokens == 5) and (.total.total_tokens == 15) and
  (.total.cost_usd == 0.25) and (.total.limit_incidents == 1) and
  (.total.wait_seconds == 60) and (.total.last_reset_eta != null) and
  ([.runs[] | select(.run_id == "null-provider")][0].usage.input_tokens == null) and
  ([.runs[] | select(.run_id == "null-provider")][0].limits.incidents == 1)
' <<<"$json" >/dev/null || { echo "$json" >&2; fail "fixture aggregation did not preserve measured values, null usage, and limit wait"; }

table="$(CHIEF_RUNS="$WORK/runs" bash "$ROOT/bin/chief" usage --repo "$repo")"
[ "$(grep '^null-provider' <<<"$table" | cut -c33-39,40-54,86-97 | tr -s ' ')" = " 1 " ] || fail "a figure that is not known moved the others in its row: $table"

# A run that was started through a link is logged under that name, and is the same folder's. Its neighbour is not.
ln -s "$WORK" "$WORK/link"; mkdir -p "$WORK/repo-2" "$WORK/linked"; sed "s|\"repo\":\"$repo\"|\"repo\":\"$WORK/link/repo\"|; s/measured/linked/" "$WORK/runs/measured.events.jsonl" > "$WORK/linked/linked.events.jsonl"
printf '{"v":1,"ts":%s,"runId":"linked","repo":"%s","event":"run.started"}\n' "$now" "$WORK/link/repo" >> "$WORK/linked/linked.events.jsonl"
for at in "$repo" "$WORK/link/repo" "$WORK"; do
  [ "$(CHIEF_RUNS="$WORK/linked" bash "$ROOT/bin/chief" usage --repo "$at" --json | jq .total.turns)" = 2 ] || fail "a run started through a link is not in $at"
  CHIEF_RUNS="$WORK/linked" bash "$ROOT/bin/chief" usage --repo "$at" --prometheus | grep '^chief_agent_turns{.*} 2$' > /dev/null || fail "no figures of a run started through a link in $at"
done
[ "$(CHIEF_RUNS="$WORK/linked" bash "$ROOT/bin/chief" usage --repo "$WORK/repo-2" --json | jq .total.turns)" = 0 ] || fail "a neighbour's run was counted"

# What the provider refused was no turn, a re-dispatch is no second limit, and a wait that was cut short is not counted in full.
line() { printf '{"v":1,"ts":%s,"runId":"limited","repo":"%s","event":"%s"%s%s}\n' "$((now - $1))" "$repo" "$2" "$(case "$2" in (run.*) ;; (*) echo ',"name":"t"' ;; esac)" "${3:-}"; }
mkdir "$WORK/limited"
{ line 900 run.started; line 800 agent.turn; line 800 tasklist.rate-limited ",\"limit\":{\"hit\":true,\"retry_at\":$((now - 100))}"
  line 700 tasklist.re-dispatch ',"limit":{"hit":true}'; line 600 agent.turn ',"usage":{"cost_usd":0.1}'; line 500 agent.turn ',"usage":{"cost_usd":0.2}'; line 400 run.finished; echo 'torn {'; } > "$WORK/limited/limited.events.jsonl"
json="$(CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage --json 2> "$WORK/said")"
jq -e --argjson eta "$((now - 100))" '.total == {turns:2, input_tokens:null, output_tokens:null, total_tokens:null, cost_usd:0.3, limit_incidents:1, wait_seconds:100, last_reset_eta:$eta}' <<<"$json" > /dev/null || fail "a limit: $json"
grep -q 'could not be read: 1;' "$WORK/said" || fail "a line that was cut off went unsaid"
CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage --prometheus > "$WORK/figures"
for want in 'agent_turns{.*} 2' 'usage_limit_hits{.*} 1' 'usage_limit_wait_seconds{.*} 100' 'cost_usd{.*} 0.3'; do grep -q "^chief_$want\$" "$WORK/figures" || fail "the figures say otherwise, no $want: $(cat "$WORK/figures")"; done

# Beside a run without a limit, a wait of unknown length is still unknown in the total. A turn that passed a story was one,
# also when the provider told nothing and then refused to go on; and a run that was stopped while it waited, waited until then.
{ line 900 run.started; line 800 tasklist.rate-limited ",\"limit\":{\"hit\":true,\"retry_at\":$((now - 100))}"; line 799 run.finished ',"state":"paused"'; } > "$WORK/limited/limited.events.jsonl"
{ line 900 run.started; line 700 story.passed; line 700 agent.turn ',"usage":{"cost_usd":1237.0368}'; } | sed 's/"limited"/"plain"/' > "$WORK/limited/plain.events.jsonl"
CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage --json | jq -e '.total.wait_seconds == null and .total.limit_incidents == 1' > /dev/null || fail "a wait that is not known became a zero in the total"
CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage | grep -qE '^TOTAL +1 +1237.0368 +1 +[0-9]{10}$' || fail "the table's total: $(CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage)"
{ line 900 run.started; line 700 story.passed; line 700 agent.turn; line 700 tasklist.rate-limited ",\"limit\":{\"hit\":true,\"retry_at\":$((now - 100))}"; line 650 run.finished ',"state":"interrupted"'; } > "$WORK/limited/limited.events.jsonl"
CHIEF_RUNS="$WORK/limited" bash "$ROOT/bin/chief" usage --json | jq -e '.total.wait_seconds == 50 and .total.turns == 2' > /dev/null || fail "a run that was stopped while it waited"

help="$(CHIEF_RUNS="$WORK/runs" bash "$ROOT/bin/chief" usage --help)"
[[ "$help" == *"chief usage"* && "$help" == *"--json"* ]] || fail "usage --help omitted the command shape"

echo "USAGE-REPORT PASS — 2 fixture runs, 3 turns, 10/5/15 tokens, 0.25 cost, 1 limit, 60s wait; null usage preserved"
