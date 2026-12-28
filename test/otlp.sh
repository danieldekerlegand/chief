#!/usr/bin/env bash
# test/otlp.sh — `chief events --otlp`: a run's log as an OpenTelemetry trace, printed and never sent.
#   PART A  a run that is over: its spans, their times, what failed, and what was not known left out.
#   PART B  a run that is not: killed, still going, torn, or empty.
#   PART C  the same log gives the same trace, a longer one keeps its ids, and other flags are refused.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "OTLP FAIL: $*" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "OTLP SKIP — jq not installed"; exit 0; }
export CHIEF_RUNS="$WORK/runs"; mkdir -p "$CHIEF_RUNS"

# say TS EVENT [JSON FIELDS] — one line as the engine writes it.
say() { jq -nc --argjson ts "$1" --arg event "$2" "{v:1, schema:\"chief.event/1\", ts:\$ts, runId:\"r\", repo:\"/home/ann/my-api\", event:\$event, name:null, story:null, state:null, detail:null, usage:null, limit:null} + ${3:-null}"; }
trace() { "$ROOT/bin/chief" events "$1" --otlp 2> "$WORK/said" > "$WORK/trace" || fail "$1 was refused: $(cat "$WORK/said")"; [ "$(wc -l < "$WORK/trace" | tr -d ' ')" = 1 ] || fail "$1 is not one document"; }
# Attributes as an object, so that a check can name them.
spans() { jq -r "[.resourceSpans[].scopeSpans[].spans[] | .a = (.attributes | map({key, value: (.value | to_entries[0].value)}) | from_entries)] | $1" "$WORK/trace"; }
is() { [ "$(spans "$1")" = "$2" ] || fail "$3: $(spans "$1")"; }

# ── PART A ───────────────────────────────────────────────────────────────────
{ say 1000 run.started '{state:"running"}'
  say 1001 tasklist.blocked '{name:"late", state:"blocked"}'
  say 1002 tasklist.launched '{name:"auth", state:"running"}'
  say 1002 tasklist.launched '{name:"pay", state:"running"}'
  say 1050 story.passed '{name:"auth", story:"US-1", state:"running"}'
  say 1050 agent.turn '{name:"auth", detail:"iteration 1", state:"running", usage:{input_tokens:1200, output_tokens:0, total_tokens:null, cost_usd:0.0421, duration_ms:18324, turns:3, model:"m-1"}}'
  say 1055 agent.turn '{name:"pay", state:"running", usage:{input_tokens:7, output_tokens:null, cost_usd:1, duration_ms:null, model:"m-2"}}'
  say 1060 tasklist.rate-limit-wait '{name:"pay", state:"rate-limited", limit:{hit:true, retry_at:1070, waits:1, max_waits:8}}'
  say 1080 tasklist.rate-limited '{name:"pay", state:"rate-limited"}'
  say 1081 tasklist.re-dispatch '{name:"pay", state:"pending"}'
  say 1090 tasklist.verify-failed '{name:"auth", state:"failed", detail:"verify exited 1"}'
  say 1095 tasklist.launched '{name:"pay", state:"running"}'
  say 1100 tasklist.merged '{name:"pay", state:"done"}'
  say 1101 run.finished '{state:"verify-failed"}'
} > "$CHIEF_RUNS/over.events.jsonl"
trace over
is 'map(.name) | join("|")' 'chief run|tasklist auth|agent turn|tasklist pay|tasklist pay' "PART A · the spans"
is 'map("\(.startTimeUnixNano) \(.endTimeUnixNano)") | join("|")' '1000000000000 1101000000000|1002000000000 1090000000000|1031676000000 1050000000000|1002000000000 1080000000000|1095000000000 1100000000000' "PART A · their times"
is '. as $s | [.[1:][] | .parentSpanId as $p | [$s[] | select(.spanId == $p)][0].name] | join("|")' 'chief run|tasklist auth|chief run|chief run' "PART A · what is inside what"
is 'map("\(.a["chief.outcome"]) \(.status.code)") | join("|")' 'verify-failed 2|verify-failed 2|null null|rate-limited null|merged null' "PART A · a limit is not a failure"
is '.[2].a | [."chief.detail", ."gen_ai.request.model", ."chief.usage.input_tokens", ."chief.usage.output_tokens", ."chief.usage.cost_usd", has("chief.usage.total_tokens")] | join(" ")' 'iteration 1 m-1 1200 0 0.0421 false' "PART A · a turn's figures"
is '.[0].events | map(.name) | join(" ")' 'run.started tasklist.blocked tasklist.re-dispatch run.finished' "PART A · what is not inside a launch"
is '.[3].events | map("\(.name) \(.timeUnixNano)") | join("|")' 'agent.turn 1055000000000|tasklist.rate-limit-wait 1060000000000|tasklist.rate-limited 1080000000000' "PART A · a turn of unknown length"
is '.[3].events[0].attributes | map("\(.key) \(.value | tojson)") | join("|")' 'chief.tasklist {"stringValue":"pay"}|chief.state {"stringValue":"running"}|gen_ai.request.model {"stringValue":"m-2"}|chief.usage.input_tokens {"intValue":"7"}|chief.usage.cost_usd {"doubleValue":1}' "PART A · the figures of a turn of unknown length"
is '[.[].spanId | test("^[0-9a-f]{16}$")] | all' true "PART A · span ids"; is 'map(.spanId) | unique | length' 5 "PART A · an id each"
is '[.[].traceId | test("^[0-9a-f]{32}$")] | all' true "PART A · trace id"; is 'map(.traceId) | unique | length' 1 "PART A · one trace"
grep -q '/home/ann' "$WORK/trace" && fail "PART A · the repository's path is in it"; grep -q '"my-api"' "$WORK/trace" || fail "PART A · the repository's name is not"
echo "  ok   PART A — a run, its tasklists and its turns are spans on one timeline, and nothing unknown is made up"

# ── PART B ───────────────────────────────────────────────────────────────────
head -6 "$CHIEF_RUNS/over.events.jsonl" > "$CHIEF_RUNS/cut.events.jsonl"; printf '\n{"v":1,"ts":10\n[]\n{"v":2,"ts":1,"event":"x"}\n{"v":1,"ts":10,"event":"story.passed","name":7}\n{"v":1,"ts":1e300,"event":"x"}\n' >> "$CHIEF_RUNS/cut.events.jsonl"
trace cut
is 'map("\(.a["chief.finished"]) \(.a["chief.outcome"]) \(.endTimeUnixNano)") | join("|")' 'false null 1050000000000|false null 1050000000000|null null 1050000000000|false null 1050000000000' "PART B · a run that was cut off"
is '.[0].a | [."chief.unreadable_lines", ."chief.running"] | tostring' '["5",null]' "PART B · lines that cannot be read"
printf 'pid=%s\nrunid=r\n' "$$" > "$CHIEF_RUNS/$$.run"; trace cut; is '.[0].a["chief.running"]' true "PART B · a run that is going"
{ say 100 run.started; say 101 tasklist.launched '{name:"a", state:"running"}'; say 102 agent.turn '{name:"a", usage:{input_tokens:1e20, output_tokens:5, cost_usd:1e300, duration_ms:1e17}}'
  say 103 tasklist.rate-limit-wait '{name:"a", state:"rate-limited"}'; } > "$CHIEF_RUNS/asleep.events.jsonl"; trace asleep
is 'map("\(.name) \(.a["chief.finished"])") | join("|")' 'chief run false|tasklist a false' "PART B · killed while it waited for a limit"
is '.[1].events[0].attributes | map(.key) | join(" ")' 'chief.tasklist chief.usage.output_tokens' "PART B · numbers that cannot be"
printf '%s\n' '{"v":1,"ts":100.0,"event":"tasklist.launched","name":"a"}' '{"v":1,"ts":101,"event":"agent.turn","name":"a","usage":{"input_tokens":1200.0,"output_tokens":1e2,"duration_ms":500000}}' > "$CHIEF_RUNS/spelt.events.jsonl"; trace spelt
is '.[1].events[0].attributes | map(.value.intValue // empty) | join(" ")' '1200 100' "PART B · whole numbers written as decimals"
is '[.[] | .startTimeUnixNano, .endTimeUnixNano | test("^[0-9]+$")] | all' true "PART B · a turn longer than time itself"
sleep 0 & wait $!; gone=$!; printf 'pid=%s\nrunid=old\n' "$gone" > "$CHIEF_RUNS/zz.run"; printf 'pid=%s\nrunid=other\n' "$$" > "$CHIEF_RUNS/zy.run"
trace cut; is '.[0].a["chief.running"]' true "PART B · one of several runs that are going"
cp "$CHIEF_RUNS/cut.events.jsonl" "$WORK/copy"; trace "$WORK/copy"; is '.[0].a["chief.run.id"]' r "PART B · a copy under another name"; grep -q 'still going' "$WORK/said" || fail "PART B · nobody was told that it is going"
say 1 tasklist.decision '{name:"a", state:"proceed"}' > "$CHIEF_RUNS/decisions.events.jsonl"; : > "$CHIEF_RUNS/empty.events.jsonl"
for none in decisions empty nothere; do "$ROOT/bin/chief" events "$none" --otlp > "$WORK/trace" 2> "$WORK/said" && fail "PART B · $none was taken"; [ ! -s "$WORK/trace" ] && [ -s "$WORK/said" ] || fail "PART B · $none: $(cat "$WORK/trace" "$WORK/said")"; done
"$ROOT/bin/chief" events ./no.such --otlp > /dev/null 2>&1 && fail "PART B · no file at all"
mkdir "$WORK/two"; cp "$CHIEF_RUNS/over.events.jsonl" "$WORK/two/"; touch -t 203001010000 "$CHIEF_RUNS/decisions.events.jsonl"; cp -p "$CHIEF_RUNS/decisions.events.jsonl" "$WORK/two/"
( export CHIEF_RUNS="$WORK/two"; "$ROOT/bin/chief" events --otlp > "$WORK/trace" 2>/dev/null ) || fail "PART B · the newest log is no run, and the run beside it was not found"
echo "  ok   PART B — a run that did not end says so, and a log without a run is refused"

# ── PART C ───────────────────────────────────────────────────────────────────
trace over; cp "$WORK/trace" "$WORK/first"; ( cd "$WORK" && trace over ); cmp -s "$WORK/first" "$WORK/trace" || fail "PART C · another trace for the same log"
head -6 "$CHIEF_RUNS/over.events.jsonl" > "$WORK/short"; cp "$CHIEF_RUNS/over.events.jsonl" "$WORK/long"; spans 'map(.spanId) | sort | .[]' > "$WORK/ids"
cp "$WORK/short" "$CHIEF_RUNS/over.events.jsonl"; trace over; spans '.[].spanId' | while read -r i; do grep -qx "$i" "$WORK/ids" || fail "PART C · an id that the longer log does not have"; done
for flag in -f -l "-n 3"; do "$ROOT/bin/chief" events over --otlp $flag > "$WORK/trace" 2>&1 && fail "PART C · --otlp with $flag"; done
echo "  ok   PART C — the same log is the same trace"
echo "OTLP PASS — a run as an OpenTelemetry trace, printed and never sent"
