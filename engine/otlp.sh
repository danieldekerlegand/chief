#!/usr/bin/env bash
# engine/otlp.sh — one run's event log as an OpenTelemetry trace (`chief events --otlp`), and what all
# the runs came to as figures for a dashboard (`chief usage --prometheus`, `chief usage --otlp`).
#
# A PROJECTION of the NDJSON stream (engine/events.sh), which stays the source contract:
# nothing is emitted for this, nothing is stored, and NOTHING IS SENT. It prints one
# OTLP/JSON document, and whoever wants it in a trace backend posts it there.
#
#   • The run is the root span, each time a tasklist was launched is a child of it, and
#     an agent turn is a child of that. A turn is a span only when the provider said how
#     long it took; the log knows when a turn ended, never when it began, and a start
#     that chief made up would look exactly like one that was measured.
#   • Everything else the log says is an event on the span it happened in.
#   • Ids come from the run's id and the line's number, so the same log gives the same
#     trace every time, and a longer log keeps the ids it had.
#   • A span needs an end. What had not finished ends at the last thing that is known,
#     and says chief.finished=false.

# What the trace and the figures both have to know, in jq.
CHIEF_SIGNALS_JQ='
  # A number that no parser would take is no number: the rest of the run is worth more than it.
  def sane: isnan or fabs > 1e15 | not;
  # floor again, because jq from 1.7 keeps the 1200.0 that a line says, and that is no integer to a parser.
  def attr($key; $value):
    if $value == null or ($value | type == "number" and (sane | not)) then empty
    else {key: $key, value: ($value | if type == "boolean" then {boolValue: .}
      elif type == "number" then (if . == floor then {intValue: (floor | tostring)} else {doubleValue: .} end)
      else {stringValue: tostring} end)} end;
  def ends: (.event | startswith("tasklist.")) and .event != "tasklist.rate-limit-wait" and (.state as $state
    | ["done", "failed", "blocked", "paused", "rate-limited", "provider-unavailable", "awaiting-review",
       "awaiting-approval", "awaiting-decision", "decision-declined", "retired"] | index([$state]) != null);
  # Whether line $n of what a tasklist said is a turn that never was: the engine reports one before it knows that the
  # provider refused it. Nothing was spent on it, and no story was passed in it.
  def refused($said; $n): ($said[$n + 1]) as $next | $said[$n].event == "agent.turn" and ($n == 0 or $said[$n - 1].event != "story.passed") and ($next.event // "" | IN("tasklist.rate-limit-wait", "tasklist.rate-limited", "tasklist.provider-unavailable"))
    and ([$said[$n].usage | objects | .input_tokens, .output_tokens, .total_tokens, .cost_usd | numbers | select(. > 0)] | length == 0);
  # The turns that a run took, from its lines in their order.
  def taken: group_by(.name)[] | . as $said | to_entries[] | .key as $n | .value | select(.event == "agent.turn" and (refused($said; $n) | not));
  # The usage limits of a run, from its lines in their order: when each was hit, when chief meant to try again, and how
  # long was waited after $cutoff. A wait is over at that time, or before it, when the tasklist went on or the run ended.
  # One that nothing followed in a run that was killed, or that chief was not going to end by itself, has no known length.
  def limits($cutoff; $now; $live): . as $all | ([.[] | select(.event == "run.finished")][-1]) as $over
    | to_entries[] | .key as $n | .value | select(.event == "tasklist.rate-limit-wait" or .event == "tasklist.rate-limited") | . as $hit
    | ([first($all[$n + 1:][] | select(.name == $hit.name) | .ts)][0]
        // (if $live and $over == null then $now elif .event == "tasklist.rate-limit-wait" or $over.state == "interrupted" then $over.ts else null end)) as $on
    | ([.limit.retry_at?, $on | numbers | select(sane)] | if length == 2 then min else null end) as $until | select(.ts >= $cutoff or ($until // 0) > $cutoff)
    | {ts, retry: ([.limit.retry_at? | numbers | select(sane)][0]), waited: (if $until then [$until - ([$hit.ts, $cutoff] | max), 0] | max else null end)};
  # No sum of dollars is that exact, and adding them up leaves noise in the last digits.
  def dollars: if . then . * 1e9 | round / 1e9 else . end;
  # The readable lines, each with its number.
  def known: [to_entries[] | .key as $n | .value | (try fromjson catch null)
    | select(type == "object" and .v == 1 and (.ts | type == "number" and . >= 0 and . < 1e10) and (.event | type) == "string"
      and all(.name, .story, .state, .detail, .repo; . == null or type == "string")) | .line = $n + 1];
  def of_a_run: any(.[]; .event == "run.started" or .event == "run.finished" or .event == "tasklist.launched");
'

# chief_otlp LOG RUN_ID LIVE(1|'') VERSION -> the document on stdout; 4 when it holds no run.
# It runs on jq 1.6, where `$end` and `$as` are syntax errors and first(inputs) reads on to the last line.
chief_otlp() {
  local hash
  hash="$(printf 'chief-run %s' "$2" | git -C / hash-object --stdin)" || return 1
  jq -Rnce --arg id "$2" --arg live "$3" --arg version "$4" --arg hash "$hash" "$CHIEF_SIGNALS_JQ"'
    def hex: [range(8) as $n | ((. / pow(16; 7 - $n)) | floor) % 16 | "0123456789abcdef"[.:.+1]] | add;
    def span_id: $hash[32:40] + hex;
    def ns: (. * 1000 | round | tostring) + "000000";
    # A cost is a decimal number whatever its value: a key whose type changes is refused by some backends.
    def used: (.usage | objects) as $u | attr("gen_ai.request.model"; $u.model),
      (["input_tokens", "output_tokens", "total_tokens", "turns"][] as $key | attr("chief.usage." + $key; $u[$key])),
      ($u.cost_usd | numbers | select(sane) | {key: "chief.usage.cost_usd", value: {doubleValue: .}});
    def noted: {timeUnixNano: (.ts | ns), name: .event, attributes: [
      attr("chief.tasklist"; .name), attr("chief.story"; .story), attr("chief.state"; .state), attr("chief.detail"; .detail),
      attr("chief.refusal"; .refusal), attr("chief.limit.retry_at"; .limit.retry_at?), attr("chief.limit.waits"; .limit.waits?), used]};
    def failed: . as $state | ["failed", "conflict", "verify-failed"] | index([$state]) != null;
    def timed: .ts as $at | .event == "agent.turn" and ((.usage.duration_ms? // 0) | type == "number" and . > 0 and . <= $at * 1000);
    def span($n; $parent; $name; $start; $stop): {traceId: $hash[0:32], spanId: ($n | span_id)}
      + (if $parent == null then {} else {parentSpanId: ($parent | span_id)} end)
      + {name: $name, kind: 1, startTimeUnixNano: ($start | ns), endTimeUnixNano: ([$start, $stop] | max | ns)};
    def status($bad; $why): if $bad then {status: {code: 2, message: $why}} else {} end;

    [inputs | select(test("[^ \t\r]"))] as $lines
    | ($lines | known | sort_by(.ts, .line)) as $log
    | if $log | of_a_run | not then empty else
      ([$log[] | select(.event == "run.started")][0].ts // $log[0].ts) as $start
    | [$log[] | select(.event == "run.finished")][-1] as $over
    | ($over.ts // $log[-1].ts) as $stop
    # What a tasklist says before it is launched, or between two launches, belongs to the run.
    | (reduce $log[] as $e ({tasks: [], at: {}, rest: []};
        if $e.event == "tasklist.launched" and $e.name != null then .at[$e.name] = (.tasks | length) | .tasks += [[$e]]
        elif $e.name != null and .at[$e.name] != null and $e.state != "pending" then .tasks[.at[$e.name]] += [$e]
        else .rest += [$e] end)) as $told
    | [ span(0; null; "chief run"; $start; $stop) + {attributes: [
          attr("chief.run.id"; $id), attr("chief.finished"; $over != null), attr("chief.outcome"; $over.state?),
          attr("chief.running"; if $live == "1" and $over == null then true else null end),
          attr("chief.unreadable_lines"; ($lines | length) - ($log | length) | if . > 0 then . else null end)],
        events: ($told.rest | map(noted))} + status($over.state? // "" | failed; $over.state?),
        ($told.tasks[] | . as $task | $task[0] as $first | ([$task[] | select(ends)][-1]) as $last
          | span($first.line; 0; "tasklist " + $first.name; $first.ts; if $last then $task[-1].ts else $stop end) + {attributes: [
              attr("chief.tasklist"; $first.name), attr("chief.finished"; $last != null),
              attr("chief.outcome"; if $last then $last.event | ltrimstr("tasklist.") else null end)],
            events: [$task[1:][] | select(timed | not) | noted]}
            + status($last.state? == "failed"; [$last.event?, $last.detail?] | map(select(. != null)) | join(": ")),
          ($task[] | select(timed)
            | span(.line; $first.line; "agent turn"; .ts - .usage.duration_ms / 1000; .ts) + {attributes: [
                attr("chief.tasklist"; .name), attr("chief.detail"; .detail), used]})) ] as $spans
    | {resourceSpans: [{resource: {attributes: [attr("service.name"; "chief"), attr("chief.repo"; $log[0].repo // null | if . then split("/")[-1] else null end)]},
        scopeSpans: [{scope: {name: "chief.events", version: $version}, spans: $spans}]}]} end
  ' "$1"
}

# chief_repo_names REPO LOG… — REPO, a real path, and every name that the logs have for it or for something in it. A run
# is logged under the path that it was started from, and a link on the way there makes that another name for one folder.
chief_repo_names() {
  local repo="$1" name real; shift
  printf '%s\n' "$repo"
  { LC_ALL=C grep -hoE '"repo": *"([^"\\]|\\.)*"' "$@" || true; } | sort -u | jq -Rr '"{\(.)}" | fromjson? | .repo' | while IFS= read -r name; do
    real="$(cd -P "$name" 2>/dev/null && pwd)" || real="$name"
    case "$real/" in "$repo"/*) printf '%s\n' "$name" ;; esac
  done
}

# chief_figures prometheus|otlp REPOS CUTOFF NOW LIVE_IDS VERSION LOG… — what the runs in these logs came to, by
# repository and provider, for a dashboard or an alert. REPOS are names, one a line, and nothing is all. Each is a gauge over the logs that are there: chief drops old
# logs, so a counter made from them would go down. What no provider reported has no line; it is never a zero.
chief_figures() {
  local as="$1" repo="$2" cutoff="$3" now="$4" live="$5" version="$6"; shift 6
  # awk, so that a log whose last line was cut off does not run on into the next one.
  LC_ALL=C awk 1 "$@" | jq -Rnr --arg form "$as" --arg repo "$repo" --argjson cutoff "$cutoff" --argjson now "$now" --arg live "$live" --arg version "$version" "$CHIEF_SIGNALS_JQ"'
    def reported($key): [.[] | .usage | objects | .[$key] | numbers | select(sane and . >= 0)] | if length > 0 then add else null end;
    # A unit in braces is a remark: a collector that writes for Prometheus adds any other to the name.
    def figure($name; $help; $unit; $value): {name: ("chief_" + $name), help: $help, unit: $unit, value: $value};
    # One figure for each group, with what the group is by.
    def each($labels; figures): group_by(.by)[] | .[0].by as $by | map(.what) | figures
      | select(.value != null) | .labels = ([$labels, $by] | transpose | map({key: .[0], value: .[1]}) | map(select(.value != null)) | from_entries);

    ($live | split("\n")) as $going
    | [inputs | select(test("[^ \t\r]"))] as $lines | ($lines | known) as $read
    | [ $read | map(select(.runId | type == "string" and . != "")) | group_by(.runId)[] | sort_by(.ts) | select(of_a_run)
        | ([.[].repo | strings][0]) as $path | select($repo == "" or ($path | IN($repo | split("\n")[])))
        # Before 0.9.143 only the sentence said it.
        | ([.[] | select(.event == "run.started") | .run.provider? // (.detail // "" | capture("(^| )provider=(?<is>[^ ]+)").is)][0]) as $provider
        | {by: [($path // null | if . then split("/") | map(select(. != ""))[-1] else null end), $path, $provider], all: ., in: map(select(.ts >= $cutoff)),
           last: .[-1].ts, over: ([.[] | select(.event == "run.finished")][-1]), start: ([.[] | select(.event == "run.started")][0].ts)}
        | .state = if .over then .over.state // "unknown" elif .all[0].runId | IN($going[]) then "running" else "unfinished" end
        | select(.state == "running" or (.in | length > 0)) ] as $runs
    | ["repo", "path", "provider"] as $who
    # A tasklist counts once for each run, by the last end that it came to there.
    | [ $runs[] | . as $run | .all | map(select(.name != null)) | group_by(.name)[] | select(any(.[]; .event == "tasklist.launched") and .[-1].ts >= $cutoff)
        | ([.[] | select(.event == "tasklist.launched" or ends)][-1]) as $stop
        | {by: ($run.by + [if $stop.event != "tasklist.launched" then $stop.event | ltrimstr("tasklist.") elif $run.state == "running" then "running" else "unfinished" end]), what: 1} ] as $tasklists
    | [ $runs[] | . as $run | .all | taken | select(.ts >= $cutoff)
        | {by: ($run.by + [.usage | objects | .model | strings] | .[3] //= null), what: .} ] as $turns
    | [ $runs[] | . as $run | .all | limits($cutoff; $now; $run.state == "running") | {by: $run.by, what: .} ] as $limits
    | [ ($runs | map({by: (.by + [.state]), what: 1}) | each($who + ["outcome"]; figure("runs"; "Runs, by how they ended."; "{run}"; length))),
        ($runs | map({by, what: .}) | each($who;
            figure("run_seconds"; "Time that finished runs took."; "s"; [.[] | select(.over and .start) | .over.ts - ([.start, $cutoff] | max)] | if length > 0 then add else null end),
            figure("last_run_end_timestamp_seconds"; "When a run last finished."; "s"; [.[] | .over.ts // empty] | max),
            figure("usage_limit_hits"; "Times that a provider said its usage limit was reached."; "{hit}"; [.[].in[] | select(.event == "tasklist.rate-limit-wait" or .event == "tasklist.rate-limited")] | length))),
        ($tasklists | each($who + ["outcome"]; figure("tasklists"; "Tasklists that were started, by how they last ended in a run."; "{tasklist}"; length))),
        ($turns | each($who + ["model"];
            figure("agent_turns"; "Turns that an agent took."; "{turn}"; length),
            figure("agent_seconds"; "Time that turns took, where the provider reported it."; "s"; reported("duration_ms") | if . then . / 1000 else . end),
            figure("input_tokens"; "Input tokens, as the provider reported them."; "{token}"; reported("input_tokens")),
            figure("output_tokens"; "Output tokens, as the provider reported them."; "{token}"; reported("output_tokens")),
            figure("total_tokens"; "Total tokens, where the provider reported a total of its own."; "{token}"; reported("total_tokens")),
            figure("cost_usd"; "Cost in US dollars, as the provider reported it."; "{USD}"; reported("cost_usd") | dollars))),
        ($turns | map(. as $turn | ([$turn.what.usage | objects][0] // {}) as $said
            | [["tokens", ["input_tokens", "output_tokens"]], ["cost", ["cost_usd"]], ["time", ["duration_ms"]]][] as [$of, $keys]
            | {by: ($turn.by + [$of]), what: (if all($keys[]; $said[.] | type == "number") or ($of == "tokens" and ($said.total_tokens | type == "number")) then 0 else 1 end)}) | each($who + ["model", "of"];
            figure("agent_turns_unmeasured"; "Turns for which the provider did not report this."; "{turn}"; add))),
        (($lines | length) - ($read | length) | if . > 0 then figure("unreadable_lines"; "Lines of the logs that could not be read, so that what they said is missing here."; "{line}"; .) + {labels: {}} else empty end),
        ($limits | each($who;
            figure("usage_limit_wait_seconds"; "Time that tasklists waited after a usage limit, up to when chief meant to try again, added up."; "s"; [.[].waited | numbers] | if length > 0 then add else null end),
            figure("usage_limit_retry_timestamp_seconds"; "The latest time at which chief meant to try again after a usage limit."; "s"; [.[].retry | numbers] | max))) ]
    | group_by(.name)
    | if $form == "otlp" then {resourceMetrics: [{resource: {attributes: [attr("service.name"; "chief")]}, scopeMetrics: [{scope: {name: "chief.usage", version: $version},
          metrics: map({name: .[0].name, description: .[0].help, unit: .[0].unit, gauge: {dataPoints: map({timeUnixNano: ($now * 1000 | tostring + "000000"), asDouble: .value,
            attributes: [.labels | to_entries[] | attr(.key; .value)]})}})}]}]} | tojson
      else .[] | "# HELP \(.[0].name) \(.[0].help)", "# TYPE \(.[0].name) gauge", (.[]
        | "\(.name)\([.labels | to_entries[] | "\(.key)=\"\(.value | gsub("\\\\"; "\\\\") | gsub("\""; "\\\"") | gsub("\n"; "\\n"))\""] | if length > 0 then "{" + join(",") + "}" else "" end) \(.value)") end
  '
}
