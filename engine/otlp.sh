#!/usr/bin/env bash
# engine/otlp.sh — one run's event log as an OpenTelemetry trace (`chief events --otlp`).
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

# chief_otlp LOG RUN_ID LIVE(1|'') VERSION -> the document on stdout; 4 when it holds no run.
# It runs on jq 1.6, where `$end` is a syntax error and first(inputs) reads on to the last line.
chief_otlp() {
  local hash
  hash="$(printf 'chief-run %s' "$2" | git -C / hash-object --stdin)" || return 1
  jq -Rnce --arg id "$2" --arg live "$3" --arg version "$4" --arg hash "$hash" '
    def hex: [range(8) as $n | ((. / pow(16; 7 - $n)) | floor) % 16 | "0123456789abcdef"[.:.+1]] | add;
    def span_id: $hash[32:40] + hex;
    def ns: (. * 1000 | round | tostring) + "000000";
    # A number that no parser would take is no number: the rest of the run is worth more than it.
    def sane: isnan or fabs > 1e15 | not;
    # floor again, because jq from 1.7 keeps the 1200.0 that a line says, and that is no integer to a parser.
    def attr($key; $value):
      if $value == null or ($value | type == "number" and (sane | not)) then empty
      else {key: $key, value: ($value | if type == "boolean" then {boolValue: .}
        elif type == "number" then (if . == floor then {intValue: (floor | tostring)} else {doubleValue: .} end)
        else {stringValue: tostring} end)} end;
    # A cost is a decimal number whatever its value: a key whose type changes is refused by some backends.
    def used: (.usage | objects) as $u | attr("gen_ai.request.model"; $u.model),
      (["input_tokens", "output_tokens", "total_tokens", "turns"][] as $key | attr("chief.usage." + $key; $u[$key])),
      ($u.cost_usd | numbers | select(sane) | {key: "chief.usage.cost_usd", value: {doubleValue: .}});
    def noted: {timeUnixNano: (.ts | ns), name: .event, attributes: [
      attr("chief.tasklist"; .name), attr("chief.story"; .story), attr("chief.state"; .state), attr("chief.detail"; .detail),
      attr("chief.refusal"; .refusal), attr("chief.limit.retry_at"; .limit.retry_at?), attr("chief.limit.waits"; .limit.waits?), used]};
    def failed: . as $state | ["failed", "conflict", "verify-failed"] | index([$state]) != null;
    def ends: (.event | startswith("tasklist.")) and .event != "tasklist.rate-limit-wait" and (.state as $state
      | ["done", "failed", "blocked", "paused", "rate-limited", "provider-unavailable", "awaiting-review",
         "awaiting-approval", "awaiting-decision", "decision-declined", "retired"] | index([$state]) != null);
    def timed: .ts as $at | .event == "agent.turn" and ((.usage.duration_ms? // 0) | type == "number" and . > 0 and . <= $at * 1000);
    def span($n; $parent; $name; $start; $stop): {traceId: $hash[0:32], spanId: ($n | span_id)}
      + (if $parent == null then {} else {parentSpanId: ($parent | span_id)} end)
      + {name: $name, kind: 1, startTimeUnixNano: ($start | ns), endTimeUnixNano: ([$start, $stop] | max | ns)};
    def status($bad; $why): if $bad then {status: {code: 2, message: $why}} else {} end;

    [inputs | select(test("[^ \t\r]"))] as $lines
    | [$lines | to_entries[] | .key as $n | .value | (try fromjson catch null)
       | select(type == "object" and .v == 1 and (.ts | type == "number" and . >= 0 and . < 1e10) and (.event | type) == "string"
         and all(.name, .story, .state, .detail, .repo; . == null or type == "string")) | .line = $n + 1] as $known
    | ($known | sort_by(.ts, .line)) as $log
    | if any($log[]; .event == "run.started" or .event == "tasklist.launched") | not then empty else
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
