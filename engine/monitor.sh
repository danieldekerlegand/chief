#!/usr/bin/env bash
# engine/monitor.sh — show active Chief runs across ALL repos on this host.
#
# Reads the global run registry (default ~/.chief/runs), where each live driver
# drops a small <pid>.run file naming its repo, schedule, and state dir. For each
# run this prints the repo, the per-tasklist scheduler state, story progress
# (passing/total), the branch, and — for a running tasklist — its latest progress
# note. Read-only. Run files whose owning pid is dead are pruned as they're seen.
#
# A tasklist paused on a Claude usage/session limit (scheduler state 'rate-limited',
# see the SCHEDULER STATES block in driver.sh) renders as 'paused' with the retry
# ETA and the re-dispatch count — a limit-interrupted run self-heals, so it must
# read as waiting, not as failed/blocked and not as a hang.
#
# There is a SECOND pause with the same glyph and a completely different meaning: an
# OPERATOR pause (scheduler state 'paused', armed by `chief pause`). Chief lifts the
# usage-limit one by itself and NEVER lifts the operator one, so a reader who cannot
# tell them apart cannot tell "wait 28 minutes" from "wait for a human". Both render
# ⏸; the note says which — 'paused: usage limit — retry at 15:10' vs 'paused: operator
# hold — … resume: chief resume' — and when BOTH are armed on a repo the run header
# says so explicitly, because lifting either one alone changes nothing.
#
# There is a THIRD hold on the same glyph: 'awaiting-review' (label 'in-review'), a
# plan-review tasklist whose plan no human has approved yet (docs/plan-review.md).
# Same reasoning again — quota, operator and reviewer are three different people to
# go and find — so it gets its own label and its own note. It is a hold, never a
# fault: the branch, the worktree and the plan are all intact.
#
# For a tasklist that is actually working, the coarse word 'running' says nothing
# about whether it is WORKING or HUNG. So each row also carries the fine-grained
# liveliness record (engine/live.sh, written by agent.sh + driver.sh): the current
# phase, how long it has been in that phase, the story and iteration, and how long
# since the run last did anything. The record is optional in every direction — no
# file, no fields, no jq — and its absence degrades to exactly the row this printed
# before it existed.
#
# And when that last-activity age crosses the threshold THIS PHASE has earned
# (CHIEF_STALE_SECONDS, default 900 = 15m, re-tuned per phase below) a RUNNING
# tasklist is flagged at-risk: a red ⚠ glyph in place of the ● and an explicit
# '⚠ stalled in <phase>' on its detail line — the state it is stuck in, not just the
# silence, because the silence alone is a thing an operator learns to ignore. A
# tasklist whose WORKER PID is gone takes a ✗ instead: absent is a different and worse
# finding than quiet, and rendering the two identically is how a working run gets
# killed. So: actively-progressing (● + a ticking heartbeat), paused on a usage limit
# (⏸ + a retry ETA), stalled (⚠ + which state), or gone (✗) — and none of them can be
# mistaken for another. All of it is derived from the record + the registry + a
# kill -0; the monitor never touches a run.
#
# The one word that had to stop meaning two things is 'stall'. The agent loop's
# counter — the iterations that advanced nothing, and the budget they are spent
# against — is normal and is rendered in those words: 'no progress last iter (1/2)'.
# The ⚠ flag is the other finding entirely: this run has not made a SOUND for longer
# than its current phase is allowed. The first is a run working its way through a hard
# story; the second is the one worth stopping.
#
# Invoked by the CLI:
#   chief ps                 -> monitor.sh once
#   chief monitor [interval] -> monitor.sh watch [interval]   (refresh in place)
#
# `once` renders and returns. `watch` loops, and a looping viewer MUST NOT outlive
# the terminal that asked for it — see THE WATCH LOOP'S STOP CONDITION at the foot of
# this file for what ends it and why one check was not enough.
#
# Bash 3.2 compatible (no associative arrays). jq is used opportunistically for
# story counts; absent jq just yields "?/?".
set -uo pipefail

# shellcheck source=engine/paths.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/paths.sh"
RUNS="$(chief_runs_dir)"
MODE="${1:-once}"
INTERVAL="${2:-2}"
ALL=0
case "$MODE" in once-all|watch-all) ALL=1 ;; esac

# How long a RUNNING tasklist may go without a heartbeat before it reads as stalled.
# The default is generous on purpose: an agent turn ticks the record every ~15s
# (agent.sh's in-turn ticker), but a driver phase with no ticker — a verify that runs
# `npm ci` + `cargo build`, a long rebase — can legitimately go quiet for minutes.
# 15m is well under the multi-hour silence this signal exists to catch.
STALE_AFTER="${CHIEF_STALE_SECONDS:-900}"
case "$STALE_AFTER" in ''|*[!0-9]*) STALE_AFTER=900 ;; esac

# QUIET-BY-DESIGN PHASES — the ONE list of record phases whose silence IS the
# behaviour rather than a symptom of it. Data, in one place: exempting a state is
# adding a word here, never a condition at a render site.
#
# MEASURED 2026-08-13. Ten tasklists across three repos rendered
# `rate-limited-waiting for 16m · ⚠ stalled — no activity for 16m` — chief printing
# the reason for the silence and then flagging the silence, on one line, from the same
# live_note() call. Every driver was alive (S+) and every run resumed when the window
# reopened. agent.sh's `_rate_limit_wait` publishes the phase and THEN sleeps, so the
# record cannot tick: the heartbeat gap IS the wait, exactly, and flagging it is
# flagging chief's own countdown.
#
# The hold phases after it are here for the same reason plus one more: they are
# normally reached with a coarse state that already excludes them from this check, so
# listing them costs nothing and stops a record whose `phase` outran its `state` from
# reproducing the bug.
#
# NOT ON THIS LIST, deliberately:
#   provider-waiting   the whole duration of an agent turn (agent.sh sets it right
#                      before the provider CLI and holds it until the CLI returns).
#                      Quiet is USUAL here, not by design — a provider that never
#                      returns is a real hang. On 2026-08-17 two runs sat in this
#                      phase having produced 0 bytes and never reached iteration 1;
#                      an exemption would have hidden the only genuine anomalies of
#                      that night. It wants a LONGER threshold, not silence.
#   provider-backoff   the bounded sleep between a transient refusal and the retry.
#                      Quiet is what it IS, but it is quiet for at most
#                      $PROVIDER_BACKOFF_CAP seconds (60 by default) and the row
#                      already carries its wake time, so the default 15m threshold is
#                      never reached by a backoff that is working. Silence past it
#                      means the sleep did not return, and that is worth the flag.
#   verifying · warmup a non-tty `cargo test` block-buffers its output, so a gate can
#                      be 36m quiet and working (cuneiform:314, 2026-08-13 — the child
#                      test binary changed between samples). Indistinguishable from a
#                      wedged one from out here, so: a longer threshold, not silence.
STALE_QUIET_PHASES=' rate-limited-waiting rate-limited operator-paused awaiting-review awaiting-decision decision-declined awaiting-approval machine-budget-waiting gate-budget-waiting provider-unavailable '

# The CEILING on that exemption — quiet by design is not quiet forever. A usage window
# that never reopens is exactly what an operator has to be told about, so the exemption
# expires rather than making a state permanently unflaggable. The figure is the
# engine's own bound on one wait rather than a round number: `_seconds_until_reset`
# (agent.sh) caps a single limit sleep at 21600s, so past 6h + one default window the
# sleep should long since have returned and the phase should have moved. The waits
# actually observed on 2026-08-13 were 5–16m and cleared on their own.
STALE_QUIET_AFTER="${CHIEF_STALE_QUIET_SECONDS:-23400}"      # 21600 + STALE_AFTER
case "$STALE_QUIET_AFTER" in ''|*[!0-9]*) STALE_QUIET_AFTER=23400 ;; esac

# PER-PHASE THRESHOLDS — `phase:seconds`, one entry per phase that was RE-TUNED
# against a measurement. This is the second half of the same idea as the list above:
# suppressing the flag outright would trade a false positive for a blind spot, so what
# moves is the THRESHOLD, never the concept. 15m is alarming for an agent turn and
# unremarkable for a usage window; both numbers can be right at once only if the
# number is per-phase.
#
# A phase ABSENT from this table takes $STALE_AFTER, so the default is unchanged for
# every phase nobody has evidence about. An entry is a claim, and a claim wants the
# figure that was actually OBSERVED — not a round number that felt safe:
#
#   verifying · warmup   36m + one default window. A non-tty `cargo test`
#                        block-buffers its output, so cuneiform:314 ran 36m (2160s)
#                        quiet on 2026-08-13 while working — sampling the child PID
#                        showed the test binary CHANGING between samples
#                        (render_oauth_session_gate -> render_offline_walker). The
#                        gate's silence IS the record's silence — `verifying` has TWO
#                        publishers now (driver.sh's merge verify, and agent.sh's
#                        boundary verify since 119) and neither beats on a TIMER: the
#                        merge verify has no ticker at all, and the boundary one is
#                        ticked by the gate's own OUTPUT, deliberately, so a wedged
#                        hook still goes quiet and still flags. So the figure has to
#                        clear the longest gate actually seen plus one window.
#   provider-waiting     the DEFAULT, stated here rather than left to fall through —
#                        an explicit entry is what makes "we looked at this one" a
#                        fact in the table rather than an omission. agent.sh's
#                        `_beat_start` ticks the record every ${LIVE_BEAT_SECONDS:-15}s
#                        for the whole provider call, so 15m of silence in this phase
#                        is ~60 missed beats: the turn is not long, the ticker is
#                        DEAD. Lengthening it would hide exactly the runs that need
#                        the flag — on 2026-08-17 two sat in this phase having
#                        produced 0 bytes and never reached iteration 1.
#
# Interpolated, not literal: re-tuning $STALE_AFTER (CHIEF_STALE_SECONDS) still moves
# every phase that only ever agreed with the default.
STALE_PHASE_SECONDS="
  verifying:3060
  warmup:3060
  provider-waiting:$STALE_AFTER
"

# Colors only on a TTY (so piping `chief ps | …` stays clean).
if [ -t 1 ]; then
  BOLD=$'\033[1m'; DIM=$'\033[2m'; GRN=$'\033[32m'; YEL=$'\033[33m'
  RED=$'\033[31m'; CYN=$'\033[36m'; MAG=$'\033[35m'; RST=$'\033[0m'
else
  BOLD=; DIM=; GRN=; YEL=; RED=; CYN=; MAG=; RST=
fi

field() { sed -n "s/^$1=//p" "$2" 2>/dev/null | head -1; }

# The liveliness-record readers (live_get / live_age). Sourced via ${BASH_SOURCE[0]}
# and NEVER through a $CHIEF_HOME-derived path: an inherited CHIEF_HOME (an outer
# chief run, an older install) can point at a DIFFERENT engine tree. If the sibling
# is missing — an engine tree predating live.sh — the stubs keep every row rendering
# exactly as it did before.
_MON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [ -f "$_MON_DIR/live.sh" ]; then
  # shellcheck source=engine/live.sh
  . "$_MON_DIR/live.sh"
else
  live_get() { return 0; }
  live_age() { return 0; }
fi
live_file() { printf '%s' "$2/parallel/$1.live.json"; }   # $1 name $2 state root

# SETTLED vs PASSING (engine/terminal.sh) — `stories()` reports a delivered NEGATIVE
# distinctly from a pass and from unfinished work, and it may not invent a second
# definition of which is which. UNGUARDED, unlike live.sh above: a stub would have to
# choose one of the two renderings, and choosing either is the mistake this column
# exists to stop making. It ships in the same directory as this file.
# shellcheck source=engine/terminal.sh
. "$_MON_DIR/terminal.sh"

# Live-driver identification (engine/reap.sh): chief_find_unregistered_drivers,
# which answers the question this view never asked — is there a driver RUNNING that
# no run file knows about? Sourced through ${BASH_SOURCE[0]} and guarded exactly
# like live.sh above: against an older engine tree the stub keeps every row
# rendering as it did before, and the view simply reports nothing extra.
if [ -f "$_MON_DIR/reap.sh" ]; then
  # shellcheck source=engine/reap.sh
  . "$_MON_DIR/reap.sh"
else
  CHIEF_UNREG=""; CHIEF_UNREG_INFO=""
  chief_find_unregistered_drivers() { CHIEF_UNREG=""; CHIEF_UNREG_INFO=""; }
  # Against an engine tree without the PID-namespace helpers, every record reads as
  # local — which is exactly how this view behaved before they existed.
  chief_run_file_ns() { printf ''; }
  chief_ns_foreign()  { return 1; }
fi
# A killed driver nobody has waited on is a zombie, and a zombie answers `kill -0`.
command -v chief_pid_alive >/dev/null 2>&1 || chief_pid_alive() { kill -0 "$1" 2>/dev/null; }

# Shared machine-activity reader. It uses the same registry and liveness
# predicate as the reaper; this is the operator-visible answer to "why is my
# run holding?" and the driver uses the same line before it launches work.
if [ -f "$_MON_DIR/concurrency.sh" ]; then
  # shellcheck source=engine/concurrency.sh
  . "$_MON_DIR/concurrency.sh"
else
  chief_machine_activity() { :; }
  chief_machine_activity_line() { printf 'machine activity unavailable'; }
  chief_machine_load_sample() { :; }
  chief_machine_headroom_line() { printf 'headroom unavailable'; }
  # No concurrency reader is no admission control, so nothing is being held.
  chief_machine_admits() { CHIEF_MACHINE_HOLD_REASON=""; return 0; }
fi

dur() {       # $1 = seconds -> "45s" / "12m" / "3h04m"
  local s="${1:-}"
  case "$s" in ''|*[!0-9]*) printf '?'; return ;; esac
  if   [ "$s" -lt 60 ]; then printf '%ds' "$s"
  elif [ "$s" -lt 3600 ]; then printf '%dm' "$(( s / 60 ))"
  else printf '%dh%02dm' "$(( s / 3600 ))" "$(( (s % 3600) / 60 ))"; fi
}

elapsed() {   # $1 = start epoch -> how long ago that was
  local start="${1:-}" now s
  case "$start" in ''|*[!0-9]*) printf '?'; return ;; esac
  now=$(date +%s)
  s=$(( now - start )); [ "$s" -lt 0 ] && s=0
  dur "$s"
}

# PROGRESS, and the SHAPE of it: "2/3" while every story that is done passed, and
# "2+1/4" when one of them is done with the answer NO (engine/terminal.sh). The `+n`
# is the whole point of the column here — collapsing a delivered negative into the
# passing count would say the tasklist agreed, and leaving it out of the count would
# say it is unfinished. `283` rendered as unfinished work for three days.
# ASCII on purpose: this field is printf-padded to a byte width, and a multibyte glyph
# would shift the columns beside it.
stories() {   # $1 name $2 wtroot $3 staterel $4 stateroot $5 tasks -> "pass[+neg]/total"
  local prd out p g t
  for prd in "$2/$1/$3/prd.json" "$4/snapshots/$1.json" "$5/$1.json"; do
    [ -f "$prd" ] || continue
    out="$(terminal_counts "$prd" >/dev/null 2>&1; printf '%s\t%s\t%s' \
             "$TERMINAL_PASSED" "$TERMINAL_NEGATIVE" "$TERMINAL_TOTAL")"
    IFS=$'\t' read -r p g t <<< "$out"
    case "$t" in ''|'?'|*[!0-9]*) continue ;; esac
    if [ "${g:-0}" != "0" ]; then printf '%s+%s/%s' "$p" "$g" "$t"; else printf '%s/%s' "$p" "$t"; fi
    return
  done
  printf '?/?'
}

# The same "pass[+neg]/total" shape stories() renders, off the liveliness record
# instead of the prd.json — and it must agree with it, or which of the two a caller
# happened to reach would decide whether a delivered negative looked like a pass.
live_prog() { # $1 name $2 stateroot -> "pass[+neg]/total" from the record (jq-free)
  local lf p g t
  lf="$(live_file "$1" "$2")"
  p="$(live_get "$lf" passing)"; g="$(live_get "$lf" negative)"; t="$(live_get "$lf" total)"
  case "$t" in ''|0|*[!0-9]*) printf '?/?'; return ;; esac
  case "$p" in ''|*[!0-9]*) p=0 ;; esac
  case "$g" in ''|*[!0-9]*) g=0 ;; esac
  if [ "$g" != "0" ]; then printf '%s+%s/%s' "$p" "$g" "$t"; else printf '%s/%s' "$p" "$t"; fi
}

# Elapsed-in-phase. live.sh moves `phase_since` only when the phase ACTUALLY changes,
# so this is the age of the current phase, not of the last write — it is what separates
# "verifying for 20s" from "verifying for 40m".
live_phase_age() { # $1 name $2 stateroot -> "12m" ('' when unknown)
  local ps
  ps="$(live_get "$(live_file "$1" "$2")" phase_since)"
  case "$ps" in ''|0|*[!0-9]*) return 0 ;; esac
  elapsed "$ps"
}

# How much silence THIS phase is allowed before it reads as stalled. The single place
# the policy is consulted, so the row's at-risk decision and the note it renders
# cannot drift apart — which is the whole defect: one half of the line said
# `rate-limited-waiting`, the other half called the same silence a stall.
#
# Three tiers, most specific first, and every phase resolves through exactly one of
# them: a measured per-phase entry, the quiet-by-design ceiling, then the default.
# Re-tuning a phase is one line in the table; exempting one is one word in the list.
stale_threshold_for_phase() { # $1 phase ('' = unknown) -> seconds
  local p="${1:-}" e
  # 1. an explicit entry — a number someone measured for THIS state. It wins over the
  #    tier below on purpose: a figure with an observation behind it beats a bucket.
  if [ -n "$p" ]; then
    for e in $STALE_PHASE_SECONDS; do
      case "$e" in "$p":*) printf '%s' "${e#*:}"; return 0 ;; esac
    done
  fi
  # 2. quiet by design — the ceiling, so the exemption expires instead of being one.
  case "$STALE_QUIET_PHASES" in
    *" $p "*) printf '%s' "$STALE_QUIET_AFTER"; return 0 ;;
  esac
  # 3. everything else, including an unknown phase: the pre-existing behaviour.
  printf '%s' "$STALE_AFTER"
}

# Is this heartbeat age past the staleness threshold FOR THIS PHASE? Unknown age (no
# record, no heartbeat) is NEVER stale — absent evidence must not manufacture an alarm.
# An unknown PHASE takes the default threshold, which is the pre-existing behaviour.
#
# WHICH FACT THE FLAG RESTS ON, now that the record can also say what the agent is
# doing. It rests on the HEARTBEAT and on nothing else: the age of the last write
# chief's OWN in-turn ticker made (`_beat_start`, engine/agent.sh). `tool`/
# `tool_since`/`tools` are rendered beside the phase and are NEVER read here, in
# EITHER direction, and both directions are mistakes worth naming:
#
#   Feeding them in to SUPPRESS — "there is a stream, so the row is alive" — is how
#   the flag gets defeated by exactly the runs it exists for. The ticker's cadence is
#   unchanged by streaming (the activity rides on the heartbeat write that was already
#   happening — one writer, no second loop), so a record that stops ticking stops
#   ticking whether or not a stream was open, and it flags at the same threshold it
#   always did, with its last-known tool name and that name's age rendered beside the
#   flag — corroboration, not contradiction.
#
#   Feeding them in to RAISE one — "the stream stopped advancing, so the turn is
#   wedged" — would manufacture an alarm chief cannot stand behind. A tool call that
#   takes forty minutes and a provider that died after starting one are the same
#   record from out here (a downstream repository ran a block-buffered gate 36m while working,
#   and an agent turn can run that same gate through Bash). So the AGE is displayed
#   and left to the operator: `provider-waiting for 43m · ⚙ Bash 42m ago` is a fact
#   worth reading, and it is not a verdict chief is entitled to reach.
is_stale() { # $1 age in seconds [$2 phase]
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  [ "$1" -ge "$(stale_threshold_for_phase "${2:-}")" ]
}

# IS THE WORKER STILL THERE? A quiet run and an ABSENT one are different conditions
# — the first wants patience, the second wants `chief reap` — and until now both
# rendered as the same yellow note, which is how nine runs came to be killed on
# 2026-08-17 on the assumption they were the same thing. Two files the scheduler
# already maintains answer it without touching the run:
#   <name>.pid      driver.sh writes it when it forks the worker, removes it in reap()
#   <name>.status   run_worker TRUNCATES it at its top and writes the verdict on the
#                   way out — so a non-empty status means the worker FINISHED and the
#                   scheduler simply has not reaped it yet (one $POLL_SECONDS tick).
#                   Finishing is not dying, and a row must not flash ✗ for a tick.
# Unknown in either direction is NOT dead: no pid file, an unreadable one, a pid that
# is alive — absent evidence must not manufacture an alarm, the same rule is_stale
# follows. The pid is read raw, which is only meaningful because the caller has
# already excluded runs from another PID NAMESPACE (render skips a foreign run before
# it reaches its rows); a bare pid from another namespace means nothing here.
worker_gone() { # $1 name $2 stateroot -> 0 when its worker died without a verdict
  local pid
  pid="$(cat "$2/parallel/$1.pid" 2>/dev/null || echo)"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  chief_pid_alive "$pid" && return 1
  [ -s "$2/parallel/$1.status" ] && return 1
  return 0
}

# The at-risk detail line when there is NO record to read, or one with no phase in it.
# live_note's line names the state that went quiet; here there is no state to name, so
# this stays the generic sentence it has always been — one for each finding.
# It still carries ELAPSED-IN-PHASE when the record has a `phase_since` but no phase
# to put beside it: this is the second of the two render paths, and a duration that
# appears in one view and not the other reproduces the very split this file keeps
# closing — one half of the line saying more than the other half.
flag_fallback() { # $1 dead-flag $2 age $3 elapsed-in-phase ('' unknown) -> the line
  local held=""
  [ -n "${3:-}" ] && held=" · in this state for $3"
  if [ "${1:-0}" = 1 ]; then printf '✗ dead — its worker pid is gone and left no verdict%s · chief reap' "$held"
  else printf '⚠ stalled — no activity for %s%s' "$(dur "${2:-}")" "$held"; fi
}

# The fine-grained detail line: what this tasklist is doing RIGHT NOW (the record's
# phase, rendered verbatim — the monitor never switches on an allow-list), how long it
# has been in that phase, which story and iteration it is on, and the time since its
# last activity. Empty when there is no record or no phase, which is what makes the
# fallback automatic. With $3=stale the trailing age becomes the at-risk flag instead.
live_note() { # $1 name $2 stateroot [$3 stale] -> one line ('' when nothing to add)
  local lf note phase story iter stall slimit age pa at left nt ntl tname tsince tcount
  lf="$(live_file "$1" "$2")"
  [ -f "$lf" ] || return 0
  phase="$(live_get "$lf" phase)"
  [ -n "$phase" ] || return 0
  story="$(live_get "$lf" story)"; iter="$(live_get "$lf" iter)"
  stall="$(live_get "$lf" stall)"; slimit="$(live_get "$lf" stall_limit)"
  age="$(live_age "$lf")"
  pa="$(live_phase_age "$1" "$2")"
  note="$phase"
  [ -n "$pa" ] && note="$note for $pa"
  [ -n "$story" ] && note="$note · $story"
  case "$iter"  in ''|0|*[!0-9]*) ;; *) note="$note · iter $iter"   ;; esac
  # THE TURN'S INTERIOR, beside the phase — `tool`/`tool_since`/`tools`
  # (engine/live.sh), the three fields a streaming provider publishes while the turn
  # is still running. Without them `provider-waiting for 16m · 2s ago` and a hang
  # render identically: the trailing age is CHIEF'S ticker, which says only that
  # chief is alive, and the phase age says only that the turn is long. Neither says
  # the AGENT did anything. `⚙ Bash 8s ago · 12 tools` does, and that is the whole
  # row-level point of the feature (measured 2026-09-15: a tasklist looked dead for
  # seventeen minutes while its provider was running a Bash call 8 seconds earlier).
  #
  # The name only — never the model's prose. A row is scanned in a terminal beside
  # other people; it is not a transcript.
  #
  # Every part is OPTIONAL and the segment is absent unless the record names a tool,
  # so a record from an older engine, from a provider with no streaming mode, and
  # from an operator who set CHIEF_STREAM_ACTIVITY=0 all render exactly as they did
  # before — which is the same `if the record carries it` discipline the backoff
  # numbers below keep.
  tname="$(live_get "$lf" tool)"
  if [ -n "$tname" ]; then
    tsince="$(live_get "$lf" tool_since)"; tcount="$(live_get "$lf" tools)"
    note="$note · ⚙ $tname"
    # chief's own clock, stamped when chief FIRST SAW the call (agent.sh's
    # `_stream_activity`), so this is an age the monitor can subtract without
    # borrowing the provider's notion of now.
    case "$tsince" in ''|0|*[!0-9]*) ;; *) note="$note $(elapsed "$tsince") ago" ;; esac
    case "$tcount" in
      ''|0|*[!0-9]*) ;;
      1) note="$note · 1 tool" ;;
      *) note="$note · $tcount tools" ;;
    esac
  fi
  # NO PROGRESS LAST ITERATION vs NOT DOING ANYTHING — two findings an operator acts
  # on differently, and until now both wore the word 'stall'. This is the first: the
  # agent loop's budget counter, a fact about the boundary that has already passed. It
  # is NORMAL (an iteration that only re-read the tree spends one) and the run is
  # working while it shows. The second is the ⚠ flag below — silence past what this
  # phase is allowed — and that is the one worth stopping. The budget is rendered with
  # the count when the record carries it: '2/2' is one iteration from the end of the
  # run and '1/5' is a shrug, and 'stall 2' could not tell them apart.
  case "$stall" in ''|0|*[!0-9]*) ;; *)
    case "$slimit" in
      ''|0|*[!0-9]*) note="$note · no progress last iter ($stall)" ;;
      *)             note="$note · no progress last iter ($stall/$slimit)" ;;
    esac ;;
  esac
  # A PROVIDER BACKOFF is a deliberate SLEEP, and the phase word alone cannot carry
  # the two numbers that make it legible: how long the wait is, and which attempt this
  # is out of how many. Without them the row is indistinguishable from a tasklist that
  # is merely quiet — which is exactly the render the wait exists to avoid ("rather
  # than appearing to work or appearing hung"). Both are optional: a record written by
  # an older engine, or one whose retry_at has already elapsed, still renders.
  if [ "$phase" = provider-backoff ]; then
    at="$(live_get "$lf" retry_at)"
    case "$at" in ''|0|*[!0-9]*) ;; *)
      left=$(( at - $(date +%s) )); [ "$left" -lt 0 ] && left=0
      note="$note · retry at $(clock "$at") (in ${left}s)" ;;
    esac
    nt="$(live_get "$lf" noturn)"; ntl="$(live_get "$lf" noturn_limit)"
    case "$nt" in ''|0|*[!0-9]*) ;; *)
      case "$ntl" in
        ''|0|*[!0-9]*) note="$note · provider attempt $nt" ;;
        *)             note="$note · provider attempt $nt/$ntl" ;;
      esac ;;
    esac
  fi
  # The caller asks for the flag; this asks the POLICY whether this phase has earned
  # it. Same predicate the row's glyph uses, so the two halves of the line always
  # agree — and a caller that has not consulted the policy cannot reintroduce
  # `rate-limited-waiting for 16m · ⚠ stalled — no activity for 16m`.
  # GONE outranks QUIET. Checked first and independently of $3, because a worker that
  # died is worth saying however fresh its last heartbeat was — a run killed ten
  # seconds ago is not stale yet and is still never coming back.
  if [ "$(live_get "$lf" state)" = running ] && worker_gone "$1" "$2"; then
    note="$note · ✗ dead — its worker pid is gone and left no verdict · chief reap"
  elif [ "${3:-}" = stale ] && is_stale "$age" "$phase"; then
    # The flag carries the DIAGNOSIS, not just the silence: which state it was stuck
    # in, and the limit that state has earned. 'stalled in rate-limited-waiting …
    # past its 6h30m limit' is actionable; 'no activity for 2h' is a thing to ignore.
    note="$note · ⚠ stalled in $phase — no activity for $(dur "${age:-}"), past its $(dur "$(stale_threshold_for_phase "$phase")") limit"
  else
    [ -n "$age" ] && note="$note · $(dur "$age") ago"
  fi
  printf '%s' "$note"
}

branch_of() { # $1 name $2 tasks
  local b
  b="$(jq -r '.branchName // empty' "$2/$1.json" 2>/dev/null)"
  if [ -n "$b" ] && [ "$b" != "null" ]; then printf '%s' "$b"; else printf 'chief/%s' "$1"; fi
}

# A progress note is MARKDOWN and the row gets exactly ONE line of it, so the line
# has to be chosen by SHAPE and not merely by "the last non-empty one". The old rule
# (`NF && !/^#/ && !/^---/`) skipped blanks, headings and the seed rule and nothing
# else, which is why a live run rendered ``` as its activity line for seventeen
# minutes: the agent's note ended in a fenced block, the fence is non-empty, and a
# row that says ``` is worse than a row that says nothing — it spends the one line
# an operator scans and carries no information.
#
# So structure is skipped (fences either way, headings, horizontal rules) and what
# survives must still hold an alphanumeric character AFTER the markdown markers come
# off — which is what disqualifies a whitespace-only line and a line of pure
# punctuation in one rule rather than three. `_` is deliberately NOT stripped as an
# emphasis marker: this codebase's prose is full of snake_case, and `live_set` must
# not reach the row as `liveset`. A rule is only a rule when the line is NOTHING but
# its marker, so `--- the base moved` is prose and renders.
#
# Truncation is VISIBLE (a trailing …), and backs off to a word boundary when one is
# near enough — which also keeps a byte-wise cut away from the middle of a multi-byte
# character, since LC_ALL=C is mandatory here (BSD awk aborts on the em-dashes the
# agent writes, see CLAUDE.md) and makes length()/substr() count bytes.
activity_of() { # $1 = progress.txt path -> latest INFORMATIVE line, one line, truncated
  [ -f "$1" ] || return 0
  LC_ALL=C awk -v max=76 '
    /^[[:space:]]*(```|~~~)/ { next }                              # a fence, open or close
    /^[[:space:]]*#/         { next }                              # a heading marker
    /^[[:space:]]*(-{3,}|\*{3,}|_{3,}|={3,})[[:space:]]*$/ { next } # a horizontal rule
    {
      line = $0
      sub(/^[[:space:]]*([-+>][[:space:]]+|[0-9]+[.)][[:space:]]+)/, "", line)  # list / quote marker
      gsub(/[`*]/, "", line)                                       # inline-code + emphasis markers
      gsub(/[[:space:]]+/, " ", line); sub(/^ /, "", line); sub(/ $/, "", line)
      if (line ~ /[[:alnum:]]/) last = line                        # ... and it has to SAY something
    }
    END {
      if (last == "") exit 0
      if (length(last) > max) {
        cut = substr(last, 1, max - 1); sub(/[^ ]*$/, "", cut); sub(/ +$/, "", cut)
        if (length(cut) < max / 2) cut = substr(last, 1, max - 1)  # no boundary worth backing off to
        last = cut "…"
      }
      print last
    }' "$1" 2>/dev/null
}

# `ps -a` is a repo-scoped aggregate view. The verdicts and reasons come directly
# from status.sh's JSON so this view cannot grow a second dependency resolver.
render_all_inflight() {
  local repo="${CHIEF_PS_REPO:-}" report n reason file prog state tasks
  [ -n "$repo" ] || return 0
  report="$(cd "$repo" && bash "$_MON_DIR/status.sh" --json 2>/dev/null || echo '{}')"
  printf '\n%s%s · all non-done tasklists%s\n' "$BOLD" "$(basename "$repo")" "$RST"
  printf '   %-32s %-12s %-7s %s\n' NAME STATE PROGRESS REASON
  printf '   %-32s %-12s %-7s %s\n' '--------------------------------' '------------' '-------' '------'
  tasks="${CHIEF_TASKS_DIR:-tasks/chief}"
  while IFS=$'\t' read -r n reason; do
    [ -n "$n" ] || continue
    file="$repo/$tasks/$n.json"; prog='?/?'; state=ready
    if tasklist_running "$repo" "$n"; then state=running; fi
    [ -f "$file" ] && prog="$(jq -r '([.userStories[]?|select(.passes==true)]|length|tostring) + "/" + (.userStories|length|tostring)' "$file" 2>/dev/null || echo '?/?')"
    printf '   %-32s %-12s %-7s %s\n' "$n" "$state" "$prog" "${reason:-ready}"
  done < <(jq -r '.runnable[]? | [. , ""] | @tsv' <<<"$report")
  while IFS=$'\t' read -r n reason; do
    [ -n "$n" ] || continue
    printf '   %-32s %-12s %-7s %s\n' "$n" blocked '-' "needs ${reason:-dependency}"
  done < <(jq -r '.blocked[]? | [.tasklist, ((.detail // .blocked_by) // "dependency")] | @tsv' <<<"$report")
  while IFS=$'\t' read -r n reason; do
    [ -n "$n" ] || continue
    printf '   %-32s %-12s %-7s %s\n' "$n" parked '-' "${reason:-no reason given}"
  done < <(jq -r '.parks.tasklists[]? | [.tasklist, (.reason // "")] | @tsv' <<<"$report")
}

tasklist_running() {
  local repo="$1" wanted="$2" rf rrepo names pid
  for rf in "$RUNS"/*.run; do
    [ -f "$rf" ] || continue
    rrepo="$(field repo "$rf")"; pid="$(field pid "$rf")"
    [ "$rrepo" = "$repo" ] && chief_pid_alive "$pid" || continue
    names="$(field names "$rf")"
    case " $names " in *" $wanted "*) return 0 ;; esac
  done
  return 1
}

glyph_for() { # $1 = state -> "<color><glyph><reset>|<label>"
  case "$1" in
    running)         printf '%s●%s|running' "$YEL" "$RST" ;;
    done)            printf '%s✓%s|done'    "$GRN" "$RST" ;;
    failed)          printf '%s✗%s|failed'  "$RED" "$RST" ;;
    blocked)         printf '%s⤬%s|blocked' "$RED" "$RST" ;;
    rate-limited)    printf '%s⏸%s|paused'  "$CYN" "$RST" ;;
    # The API never served us (agent.sh exit 8). A HOLD, so the same ⏸ and never
    # a failure glyph — that render is the bug: a tasklist whose work is intact
    # in its worktree used to appear here as '✗ failed · no progress last iter'.
    # Its own label, because the row's one job is to say WHO is holding the work,
    # and 'the provider would not answer' is not 'the account is out of quota'.
    # `no-credit` and `bad-key` are the same state wearing the verdict the record
    # carries (the row loop's override below) — this is the one that is left when the
    # API refused and chief could not say why.
    provider-unavailable) printf '%s⏸%s|no-api' "$CYN" "$RST" ;;
    # The OPERATOR pause. Same ⏸ (it is a pause, not a fault — never a failure
    # glyph), a distinct label so `chief ps | grep` can tell the two apart, and a
    # distinct note below.
    paused)          printf '%s⏸%s|paused-op' "$YEL" "$RST" ;;
    # Parked on a HUMAN VERDICT (docs/plan-review.md). A hold, so the same ⏸ and
    # never a failure glyph — and its own label, because "who is holding this" is
    # the only question the row has to answer: an account's quota, an operator, or
    # a reviewer who has not looked yet.
    awaiting-review) printf '%s⏸%s|in-review' "$CYN" "$RST" ;;
    awaiting-decision) printf '%s⏸%s|decision' "$CYN" "$RST" ;;
    # The answer, once it is no. NOT a hold (nothing is waiting) and NOT a failure
    # glyph (nothing went wrong) — the row's job is to say the question was decided
    # against, so the work it gated is on a branch that is never going to merge.
    decision-declined) printf '%s⊘%s|declined' "$CYN" "$RST" ;;
    # Held at an OVERLAP ZONE (docs/reference/overlap-zones.md). The same ⏸ once
    # more — it is a hold, not a fault — and its own label, because this row is the
    # one whose branch already PASSED everything: rebased, verified green, waiting
    # only on the judgement no gate can make.
    awaiting-approval) printf '%s⏸%s|zone-hold' "$MAG" "$RST" ;;
    pending)         printf '%s○%s|pending' "$DIM" "$RST" ;;
    *)               printf '%s·%s|%s'      "$DIM" "$RST" "${1:-unknown}" ;;
  esac
}

clock() {     # $1 = epoch -> "14:22"  (BSD date, then GNU date, then the raw epoch)
  date -r "$1" '+%H:%M' 2>/dev/null || date -d "@$1" '+%H:%M' 2>/dev/null || printf '%s' "$1"
}

# The paused-tasklist detail line. Everything it reads is what driver.sh's
# usage-limit self-heal writes: <name>.retry-at (this tasklist's reset epoch), the
# liveliness record's retry_at (the same epoch, stamped with the phase change),
# .limit-pause-until (the run-wide window, since one account = one window) and
# <name>.retries (re-dispatches spent). Any of them may be absent — the pause is
# still legible without an ETA, which is the whole point of the line. It closes
# with the heartbeat age, so a pause that has stopped ticking is visible too.
# Retry annotation. driver.sh writes <name>.attempts when a FAILED tasklist is re-armed
# (see RETRY ON FAILURE there); it is absent until a first retry, so an untouched tasklist
# renders exactly as before. Shown for running rows (this is attempt 2 of 3) and for failed
# ones (it used all 3), because "failed" means something different once retries are spent.
retry_note() {  # $1 name  $2 stateroot  $3 cap ("" if unknown) -> "attempt n/max" or ""
  local n="$1" sd="$2/parallel" cap="$3" tries
  tries="$(cat "$sd/$n.attempts" 2>/dev/null || echo 0)"
  case "$tries" in ''|*[!0-9]*) tries=0 ;; esac
  [ "$tries" -lt 2 ] && return 0
  case "$cap" in ''|*[!0-9]*) printf 'attempt %s' "$tries" ;; *) printf 'attempt %s/%s' "$tries" "$cap" ;; esac
}

limit_note() {  # $1 name  $2 stateroot  $3 cap ("" if unknown) -> one line
  local n="$1" sd="$2/parallel" cap="$3" at now left tries note age pa
  at="$(cat "$sd/$n.retry-at" 2>/dev/null || echo)"
  case "$at" in ''|0|*[!0-9]*) at="$(live_get "$(live_file "$n" "$2")" retry_at)" ;; esac
  case "$at" in ''|0|*[!0-9]*) at="$(cat "$sd/.limit-pause-until" 2>/dev/null || echo)" ;; esac
  case "$at" in ''|0|*[!0-9]*) at= ;; esac
  note='paused: usage limit'
  if [ -n "$at" ]; then
    now="$(date +%s)"; left=$(( (at - now + 59) / 60 )); [ "$left" -lt 0 ] && left=0
    note="$note — retry at $(clock "$at") (${left}m)"
  else
    note="$note — retries when the window resets"
  fi
  tries="$(cat "$sd/$n.retries" 2>/dev/null || echo 0)"
  case "$tries" in ''|*[!0-9]*) tries=0 ;; esac
  case "$cap" in ''|*[!0-9]*) ;; *) note="$note · re-dispatch $tries/$cap" ;; esac
  pa="$(live_phase_age "$n" "$2")"
  [ -n "$pa" ] && note="$note · paused $pa"
  age="$(live_age "$(live_file "$n" "$2")")"
  [ -n "$age" ] && note="$note · $(dur "$age") ago"
  printf '%s' "$note"
}

# The usage-limit WINDOW for a repo (run-wide, one account = one window): the future
# epoch in .limit-pause-until, or '' when nothing is armed. An expired stamp is not a
# hold, so it reads as absent — the driver clears it lazily.
limit_window() {  # $1 stateroot -> epoch | ''
  local at
  at="$(cat "$1/parallel/.limit-pause-until" 2>/dev/null || echo)"
  case "$at" in ''|0|*[!0-9]*) return 0 ;; esac
  [ "$at" -gt "$(date +%s)" ] && printf '%s' "$at"
  return 0
}

# The OPERATOR pause flag for a repo. PRESENCE is the gate (bin/chief pause writes an
# informational epoch stamp into it, but a truncated file must still read as armed —
# same rule the driver and agent gate on).
op_armed()  { [ -f "$1/parallel/.paused" ]; }
op_since()  {  # $1 stateroot -> epoch | ''  (the stamp, when it is one)
  local s; s="$(cat "$1/parallel/.paused" 2>/dev/null || echo)"
  case "$s" in ''|0|*[!0-9]*) return 0 ;; esac
  printf '%s' "$s"
}

# The paused-tasklist detail line for an OPERATOR pause — the sibling of limit_note
# above, and deliberately not shaped like it: there is no ETA to show and no
# re-dispatch budget being spent, because Chief will never lift this one. What the
# reader needs instead is that nothing was lost (branch AND worktree kept) and the
# exact command that picks it back up. It closes with the phase/heartbeat ages, so a
# park that happened days ago still dates itself.
# THE HOLD, in the words the SCHEDULER used. `chief_machine_admits` is the same
# predicate the launch loop and the gate boundary call, and it names the resource
# that actually refused — which the old fixed string could not: it reported the
# agent-turn budget as full whatever had said no, and there are now three things
# that can (agent turns, gates, the load ceiling).
machine_budget_note() { # $1 launch|gate -> one line
  if chief_machine_admits "${1:-launch}"; then
    # Held records are refreshed on a poll, not on an event, so a slot that opened
    # between the worker's last poll and this render is a normal reading — and it
    # is a different thing to tell an operator than "still full".
    printf 'waiting: a slot has opened — resumes at its next poll'
    return 0
  fi
  printf 'waiting: %s — resumes when a slot opens' "$CHIEF_MACHINE_HOLD_REASON"
}

op_note() {   # $1 name  $2 stateroot -> one line
  local n="$1" note since lim pa age
  note='paused: operator hold'
  since="$(op_since "$2")"
  if op_armed "$2"; then
    note="$note (chief pause)${since:+ — armed $(clock "$since")}"
  else
    # Parked by a pause that has since been lifted without a resume sweep: the
    # tasklist stays parked until something re-arms it, so name that something.
    note="$note — the flag is already lifted; 'chief resume' re-arms this as pending"
  fi
  note="$note · branch + worktree kept · resume: chief resume"
  # BOTH holds: resuming alone would not start it. Say so on the row itself — the
  # header banner is easy to scroll past when a run has many tasklists.
  lim="$(limit_window "$2")"
  [ -n "$lim" ] && note="$note · usage-limit window also armed until $(clock "$lim")"
  pa="$(live_phase_age "$n" "$2")"
  [ -n "$pa" ] && note="$note · parked $pa"
  age="$(live_age "$(live_file "$n" "$2")")"
  [ -n "$age" ] && note="$note · $(dur "$age") ago"
  printf '%s' "$note"
}

# The detail line for a row the PROVIDER is responsible for — both shapes of it, in
# one function because they are one shape: read the report the engine already wrote,
# say what it means for the OPERATOR, and date it. Beside limit_note/op_note rather
# than folded into either: those two report a hold chief KNOWS it will lift itself
# and can give an ETA for, and neither of these will be lifted by waiting.
#
#   suspected  a stop chief SUSPECTS was a usage limit no pattern recognised
#              (agent.sh exit 10) — a GUESS about a run that is already over. Saying
#              it in limit_note's words would claim the account is spent, which is
#              exactly what the unmatched pattern means chief cannot say. It reads
#              the report the WORKER wrote (<name>.suspected-limit, copied out of the
#              worktree by run_worker) and re-derives nothing: a second place deciding
#              what looks like a limit is a second place to drift. Line 2 of that
#              report is the provider's own words — the thing an operator actually
#              needs on the row — and it is TRUNCATED, because a CLI error line can be
#              paragraphs and a row that wraps ten times is a row nobody reads.
#   refused    the API refused the request outright (agent.sh exit 8). Until 0.9.37
#              this row fell through to the generic phase line and read
#              `provider-unavailable for 4m` — less than the END-OF-RUN summary says
#              about the same tasklist, while the operator is still watching. The
#              reason is not re-derived here either: the HTTP code and error type come
#              off <name>.unavailable (what driver.sh copied out of the worktree at
#              exit 8) and the VERDICT comes off the liveliness record's `refusal`
#              field, the same one the label above is keyed on. Rendering is all this
#              does — it never re-classifies, so a row and the summary cannot disagree.
#
# An absent report still renders the conclusion rather than an empty line: the label
# already said `limit?` / `no-api`, and a blank note beneath it says nothing. With no
# reason recorded at all the refused arm says the provider refused the request and
# invents nothing to put after it.
provider_note() {  # $1 name  $2 stateroot  $3 suspected|refused -> one line
  local n="$1" sd="$2/parallel" lf note line why nt ntl pa
  if [ "$3" = suspected ]; then
    note='suspected usage limit — the provider exited non-zero and committed nothing'
    line="$(sed -n '2p' "$sd/$n.suspected-limit" 2>/dev/null | cut -c1-110 || true)"
    [ -n "$line" ] && note="$note · ${line#the line, verbatim: }"
    note="$note · chief neither waited nor re-dispatched — check the account's remaining usage, then engine/agent.sh's limit patterns"
  else
    # The recorded line is `<why> — <verdict sentence> — <timestamp>`; the row takes
    # the HEAD (the code and type) because the verdict sentence is already printed in
    # full by the run summary, and says the operator's next action in one clause below
    # instead of wrapping the same paragraph across a terminal.
    why="$(head -1 "$sd/$n.unavailable" 2>/dev/null || true)"; why="${why%% — *}"
    note='the provider refused the request'
    [ -n "$why" ] && note="$note — $why"
    # The refusal accounting, for every kind and not just the retried one: `1/3` is
    # how a permanent verdict SHOWS that it stopped on the first refusal, and `3/3` is
    # a transient one that spent the whole budget. Both numbers are the agent's
    # (noturn / noturn_limit), carried on the record.
    lf="$(live_file "$n" "$2")"
    nt="$(live_get "$lf" noturn)"; ntl="$(live_get "$lf" noturn_limit)"
    case "$nt" in ''|0|*[!0-9]*) ;; *)
      case "$ntl" in
        ''|0|*[!0-9]*) note="$note · refusal $nt" ;;
        *)             note="$note · refusal $nt/$ntl" ;;
      esac ;;
    esac
    case "$(live_get "$lf" refusal)" in
      exhausted)  note="$note · the account has no usage left to spend · PERMANENT — not retried, because no delay lifts it · add credit, raise the plan limit, or point the run at an account that has usage" ;;
      credential) note="$note · the credential is wrong, revoked, or not entitled to this model · PERMANENT — not retried, because no delay lifts it · fix or replace the credential" ;;
      transient)  note="$note · each refusal was waited out first and the budget is spent · re-run once the provider answers again" ;;
    esac
    note="$note · branch + worktree kept"
  fi
  pa="$(live_phase_age "$n" "$2")"
  if [ -n "$pa" ]; then
    # A guess about a run that ENDED dates itself from the stop; a hold is dated by
    # how long it has been held — the word the other hold notes already use.
    if [ "$3" = suspected ]; then note="$note · stopped $pa ago"; else note="$note · held $pa"; fi
  fi
  printf '%s' "$note"
}

# The HUMAN-VERDICT holds' detail lines — the plan-review park, the decision park and
# the overlap-zone park. Unlike the usage-limit and operator holds there is no per-tasklist ETA or budget
# to read: the whole answer is WHICH person has not looked yet, and how to unblock it.
# They were written inline in render()'s row loop; they live here because both of them
# were missing the one thing every other row already had — HOW LONG the hold has been
# held. 'awaiting review' says nothing an operator can act on; 'awaiting review · held
# 3h12m' is the difference between a checkpoint working and a checkpoint forgotten, and
# it is the same `phase_since` reading limit_note and op_note already print.
# Prints the whole ↳ line (both arms are a hold, so both keep the row's ⏸ colouring).
hold_note() { # $1 name $2 stateroot $3 coarse state -> one full '↳' line
  local pa held zreq zz zf app change
  pa="$(live_phase_age "$1" "$2")"; held="${pa:+ · held $pa}"
  if [ "$3" = awaiting-review ]; then
    printf '       %s↳ awaiting review: a human has not approved its plan · branch + worktree + plan kept%s · approve it, then: chief run%s\n' \
      "$CYN" "$held" "$RST"
    return 0
  fi
  # The decision park. Its own sentence rather than the review one, because what is
  # waiting is different in both halves an operator acts on: the artifact to open is a
  # decision BRIEF, not a plan, and the thing that lifts it is `chief decide`, not an
  # approval. Same ⏸ colouring and the same `held` age — a decision nobody has answered
  # for three days is exactly the checkpoint this line exists to keep visible.
  if [ "$3" = awaiting-decision ]; then
    printf '       %s↳ awaiting decision: stories complete, branch + worktree + brief kept; only a human verdict finishes it%s · chief decide %s <verdict> --note … --proceed%s\n' \
      "$CYN" "$held" "$1" "$RST"
    return 0
  fi
  # Reading the request the driver wrote: the interesting part is which domain stopped
  # it, and that is the whole answer to "why is a green branch not merged". Degrades to
  # the bare fact when the request (or jq) is unavailable.
  zreq="$2/parallel/$1.zone-request.json"
  zz="$(jq -r '[(.zones // [])[] | .zone] | join(", ")' "$zreq" 2>/dev/null || echo)"
  zf="$(jq -r '(.files // []) | length' "$zreq" 2>/dev/null || echo)"
  app="$2/parallel/$1.zone-approval.json"
  change="$(jq -r '.change // empty' "$zreq" 2>/dev/null || echo)"
  if [ -s "$app" ] && [ "$(jq -r '.decision // empty' "$app" 2>/dev/null || echo)" = approved ] \
      && [ -n "$change" ] && [ "$(jq -r '.change // empty' "$app" 2>/dev/null || echo)" = "$change" ]; then
    printf '       %s↳ awaiting-approval: APPROVED but not merged — approval alone does not merge; next run: chief run%s%s\n' \
      "$MAG" "$held" "$RST"
  else
    printf '       %s↳ awaiting-approval: rebased + verified GREEN, held at %s%s%s · approve: chief approve %s%s\n' \
      "$MAG" "${zz:-a review-policy overlap zone}" \
      "$([ -n "$zf" ] && printf ' (%s changed file(s))' "$zf")" "$held" "$1" "$RST"
  fi
}

# The run-level HOLDS banner: what is stopping this repo from launching anything,
# printed under the run header before the per-tasklist rows. Silent when nothing is
# armed (the normal case). Both holds gate the launch loop independently, so with
# both armed the run resumes only when the window resets AND a human runs
# `chief resume` — the one fact neither line says on its own.
holds_render() {  # $1 stateroot  $2 names
  local lim now left n draining=""
  lim="$(limit_window "$1")"
  op_armed "$1" || { [ -n "$lim" ] || return 0; }
  if op_armed "$1"; then
    local since=""
    since="$(op_since "$1")"
    printf '   %s⏸ OPERATOR PAUSE armed%s%s%s — no tasklist launches, no new agent iterations · lift: chief resume%s\n' \
      "$YEL" "${since:+ $(elapsed "$since") ago}" "$RST" "$DIM" "$RST"
    # Workers still alive under an armed pause are DRAINING, not ignoring it: each
    # stops at its next iteration boundary (and one already past its agent loop
    # finishes verify+merge). Without this the rows read as a pause that isn't working.
    for n in $2; do
      [ "$(cat "$1/parallel/$n.state" 2>/dev/null || echo)" = running ] && draining="$draining $n"
    done
    [ -n "$draining" ] && printf '     %s↳ draining:%s — each stops at its next iteration boundary, then parks%s\n' \
      "$DIM" "$draining" "$RST"
  fi
  if [ -n "$lim" ]; then
    now="$(date +%s)"; left=$(( (lim - now + 59) / 60 )); [ "$left" -lt 0 ] && left=0
    printf '   %s⏸ usage-limit window until %s (%dm)%s%s — Chief waits this one out itself%s\n' \
      "$CYN" "$(clock "$lim")" "$left" "$RST" "$DIM" "$RST"
  fi
  if op_armed "$1" && [ -n "$lim" ]; then
    printf '     %s↳ BOTH holds are armed — lifting either one alone changes nothing%s\n' "$YEL" "$RST"
  fi
  return 0
}

# ── the registry's INVERSE ────────────────────────────────────────────────────
# Pruning a run file whose pid is dead was only half the job. The other half — a
# driver that is ALIVE with no run file — is the half that hurt: the field report
# that produced this work read 'no active runs' while an agent was mid-iteration,
# burning quota nothing was watching. An unregistered driver is therefore shown as
# such, never hidden, and never counted as if it were a healthy run.
UNREG_N=0
unreg_scan() {
  UNREG_N=0
  chief_find_unregistered_drivers
  [ -n "$CHIEF_UNREG" ] || return 0
  # shellcheck disable=SC2086
  set -- $CHIEF_UNREG
  UNREG_N="$#"
  return 0
}

# Identify it back to its repo and its work, because "something is wrong" is not
# actionable: the operator needs to know what this pid is driving before deciding
# to kill it, and what state the single-driver lock is in afterwards.
unreg_render() {
  local pid tag repo lock work label
  printf '\n%s⚠ %d unregistered driver(s)%s — alive, but missing from the run registry (%s):\n' \
    "$RED" "$UNREG_N" "$RST" "$RUNS"
  printf '%s\n' "$CHIEF_UNREG_INFO" | while IFS=$'\t' read -r pid tag repo lock work; do
    [ -n "$pid" ] || continue
    label="$(basename "${repo:-unknown}")"
    printf '   %s⚠%s %s%s%s  %s(pid %s · run %s)%s\n' \
      "$RED" "$RST" "$BOLD" "$label" "$RST" "$DIM" "$pid" "${tag:-?}" "$RST"
    printf '     %s%s%s\n' "$DIM" "${repo:-?}" "$RST"
    if [ -n "$work" ]; then
      # shellcheck disable=SC2086
      set -- $work                                  # "<name> <state>" pairs
      while [ "$#" -ge 2 ]; do
        printf '       %s↳ in flight: %-22s %s%s\n' "$CYN" "$1" "$2" "$RST"
        shift 2
      done
    else
      printf '       %s↳ no scheduler state yet — it may not have dispatched a tasklist%s\n' "$DIM" "$RST"
    fi
    case "$lock" in
      held)     printf '       %s↳ holds this repo'"'"'s driver.lock — a new run here will refuse to start%s\n' "$DIM" "$RST" ;;
      missing)  printf '       %s↳ driver.lock is GONE — only this check stands between it and a second driver%s\n' "$YEL" "$RST" ;;
      other:*)  printf '       %s↳ driver.lock is held by pid %s, not this one%s\n' "$YEL" "${lock#other:}" "$RST" ;;
      stale:*)  printf '       %s↳ driver.lock names dead pid %s%s\n' "$YEL" "${lock#stale:}" "$RST" ;;
      foreign:*) printf '       %s↳ driver.lock was taken in ANOTHER PID namespace (pid %s) — liveness unknowable from here%s\n' \
                   "$YEL" "${lock#foreign:}" "$RST" ;;
    esac
    printf '       %s↳ stop it:  kill %s    then:  chief reap    (reaps whatever it leaves behind)%s\n' "$DIM" "$pid" "$RST"
  done
  return 0
}

# Run files this process must not interpret: written where their pids were numbered
# in a different PID namespace. Named, so an operator who is sharing a prefix between
# containers sees WHY `chief ps` is quieter than the directory listing suggests.
foreign_note() {   # $1 = count
  [ "${1:-0}" -gt 0 ] || return 0
  printf '%s%d run file(s) belong to another PID namespace (another container sharing %s) — not shown, not removed.%s\n' \
    "$DIM" "$1" "$RUNS" "$RST"
}

# The two host-wide lines, wherever the header ends up. ACTIVITY is what is
# running; HEADROOM is what admission would do about one more of it — the pair the
# incident display was missing, since `5 agent turn(s) · 0 gate(s)` beside a
# saturated load average read as eight idle slots on a machine that had none.
machine_render() {
  printf '%sMachine activity: %s%s\n' "$DIM" "$(chief_machine_activity_line)" "$RST"
  printf '%s  %s%s\n' "$DIM" "$(chief_machine_headroom_line)" "$RST"
}

render() {
  local now runfiles="" f pid n_active=0 n_foreign=0 n_files=0
  now="$(date '+%Y-%m-%d %H:%M:%S')"
  set -- "$RUNS"/*.run
  [ -e "$1" ] && runfiles="$*"

  chief_machine_activity "$RUNS"
  # Sampled ONCE per render, by the function that owns the reading. Every line
  # below reads it through a `$( )`, and a subshell's write to the global is lost —
  # so without this the note that explains a hold would be deciding on an EMPTY
  # load average while the line beside it printed a freshly sampled one.
  chief_machine_load_sample

  # Header (count active first so a run whose pid just died isn't counted).
  #
  # This loop DELETES the run file of a run whose pid is gone — reasonable when the
  # pid is ours to check, destructive when it is not. A shared $CHIEF_PREFIX (a
  # bind-mounted ~/.chief, one volume in two containers) puts another PID namespace's
  # entries in this directory, where their pids mean nothing here and would read as
  # dead: a `chief ps` in a container would quietly delete the registry of a live run
  # in another. Those entries are left ALONE — not counted, not rendered, not removed
  # — and reported as a one-line footnote instead.
  for f in $runfiles; do
    [ -e "$f" ] || continue
    n_files=$(( n_files + 1 ))
    if chief_ns_foreign "$(chief_run_file_ns "$f")"; then n_foreign=$(( n_foreign + 1 )); continue; fi
    pid="$(field pid "$f")"
    if chief_pid_alive "$pid"; then n_active=$(( n_active + 1 )); else rm -f "$f" 2>/dev/null; fi
  done
  # Scanned BEFORE the header prints: a driver nobody registered is still a run, and
  # a headline that omits it is the exact lie this fixes.
  unreg_scan
  if [ "$n_active" -eq 0 ] && [ "$UNREG_N" -eq 0 ]; then
    if [ -z "$runfiles" ]; then
      printf '%sCHIEF%s · no active runs · %s%s%s\n' "$BOLD" "$RST" "$DIM" "$now" "$RST"
      printf '%sStart one with:  chief run -p N%s\n' "$DIM" "$RST"
      machine_render
    else
      printf '%sCHIEF%s · %s0 active run(s)%s · %s%s%s\n' "$BOLD" "$RST" "$CYN" "$RST" "$DIM" "$now" "$RST"
      # Only claim they exited if any of them were ours to check.
      [ "$n_foreign" -lt "$n_files" ] && printf '%sAll registered runs have exited.%s\n' "$DIM" "$RST"
      foreign_note "$n_foreign"
      machine_render
    fi
    [ "$ALL" -eq 1 ] && render_all_inflight
    return 0
  fi
  printf '%sCHIEF%s · %s%d active run(s)%s%s · %s%s%s\n' "$BOLD" "$RST" "$CYN" "$n_active" "$RST" \
    "$([ "$UNREG_N" -gt 0 ] && printf ' · %s⚠ %d unregistered%s' "$RED" "$UNREG_N" "$RST")" "$DIM" "$now" "$RST"
  machine_render
  foreign_note "$n_foreign"
  if [ "$n_active" -eq 0 ]; then
    # Only a registry that HAD entries can have "all exited" — with no run files at
    # all the only thing running is the unregistered driver below.
    [ -n "$runfiles" ] && [ "$n_foreign" -lt "$n_files" ] && printf '%sAll registered runs have exited.%s\n' "$DIM" "$RST"
    unreg_render
    [ "$ALL" -eq 1 ] && render_all_inflight
    return 0
  fi

  for f in $runfiles; do
    [ -e "$f" ] || continue
    chief_ns_foreign "$(chief_run_file_ns "$f")" && continue
    pid="$(field pid "$f")"
    chief_pid_alive "$pid" || continue

    local repo base par tool model state staterel tasks wt names label started limitmax retrymax pm \
          acct acctfile
    repo="$(field repo "$f")";       base="$(field base "$f")"
    par="$(field parallel "$f")";    tool="$(field tool "$f")"
    model="$(field model "$f")"
    state="$(field state "$f")";     staterel="$(field staterel "$f")"
    tasks="$(field tasks "$f")";     wt="$(field wt "$f")"
    names="$(field names "$f")";     started="$(field started "$f")"
    limitmax="$(field limitmax "$f")"
    retrymax="$(field retrymax "$f")"
    # ACCOUNT DESIGNATION (docs/reference/account-credentials.md) — WHICH account this run
    # spends, never its credentials: the registry carries the operator's label and the
    # env-file PATH, and the file's values are never written anywhere the monitor reads.
    acct="$(field accountlabel "$f")"; acctfile="$(field account "$f")"
    [ -n "$acct" ] || acct="$([ -n "$acctfile" ] && basename "$acctfile")"
    [ -n "$staterel" ] || staterel=".chief/state"
    label="$(basename "$repo")"
    # provider, plus its model when one was selected: "devin · claude-opus-5-high"
    pm="${tool:-claude}"; [ -n "$model" ] && pm="$pm · $model"
    # An undesignated run says nothing here — the segment appears only when the run
    # was actually pinned to an account, so "no segment" still reads as "inherited".
    [ -n "$acct" ] && pm="$pm · acct:$acct"

    printf '\n%s%s%s  %s(pid %s · -p%s · %s · %s · →%s)%s\n' \
      "$BOLD" "$label" "$RST" "$DIM" "$pid" "${par:-1}" "$pm" "$(elapsed "${started:-}")" "${base:-main}" "$RST"
    printf '%s  %s%s\n' "$DIM" "$repo" "$RST"
    holds_render "$state" "$names"

    local n st glyph gl lbl br prog act live age stale dead rn bo lf lph pw pwc hold_kind
    for n in $names; do
      st="$(cat "$state/parallel/$n.state" 2>/dev/null || echo)"
      lf="$(live_file "$n" "$state")"
      # The record also carries the coarse state (set_state writes both), so a row
      # survives a missing/half-written <name>.state file.
      [ -n "$st" ] || st="$(live_get "$lf" state)"
      [ -n "$st" ] || st=unknown
      # At-risk = scheduler says RUNNING but the record stopped ticking FOR LONGER
      # THAN ITS PHASE ALLOWS. A paused tasklist is deliberately excluded: it has its
      # own glyph and an ETA, and a long quiet wait is what it is SUPPOSED to be
      # doing. The record's phase says the same thing one level down — a run asleep on
      # a usage limit is quiet on purpose while the scheduler still calls it running —
      # so the threshold is per-phase (STALE_QUIET_PHASES above), not one number.
      age="$(live_age "$lf")"
      lph="$(live_get "$lf" phase)"
      stale=0
      [ "$st" = running ] && is_stale "$age" "$lph" && stale=1
      dead=0                       # …and ABSENT is not the same finding as quiet
      [ "$st" = running ] && worker_gone "$n" "$state" && dead=1
      glyph="$(glyph_for "$st")"; gl="${glyph%%|*}"; lbl="${glyph##*|}"
      # TWO machine holds, and they are not the same finding. `budget-hold` is work
      # that has not STARTED (the launch loop refused it an agent turn); `gate-hold`
      # is a live worker stopped at the gate boundary, which is neither pending nor
      # dependency-blocked and used to render as an ordinary `running` row with
      # nothing said about it — indistinguishable from a slow verify.
      hold_kind=""
      [ "$st" = pending ] && [ "$lph" = machine-budget-waiting ] && hold_kind=launch
      [ "$lph" = gate-budget-waiting ] && hold_kind=gate
      [ "$hold_kind" = launch ] && { gl="${CYN}⏸${RST}"; lbl=budget-hold; }
      [ "$hold_kind" = gate ]   && { gl="${CYN}⏸${RST}"; lbl=gate-hold; }
      # A SUSPECTED usage limit (agent.sh exit 10). Keyed off the PHASE and not off
      # the coarse state, because the coarse state is deliberately the stall's own
      # `failed` — chief suspects the account and does not know it, so nothing about
      # scheduling may move on the guess. The label is the one thing that must: `✗
      # failed` on a row whose provider said it was out of credit is the entire
      # defect. `?` and `limit?` say a suspicion in the two columns an operator
      # scans, and the note below says what it rests on.
      [ "$lph" = suspected-limit ] && { gl="${YEL}?${RST}"; lbl='limit?'; }
      # WHICH refusal is holding it (engine/agent.sh's `refusal` verdict, carried on
      # the record). `no-api` says the provider would not answer and deliberately does
      # NOT say the account is spent — so the two verdicts chief actually KNOWS get
      # their own word, because the operator action is different for each: top the
      # account up, or fix the credential. A transient refusal that spent its retries
      # keeps `no-api`, which is what it is: the API never answered and chief does not
      # know why. Read only on a row the scheduler already calls provider-unavailable,
      # so a verdict left on the record by an earlier refusal cannot label a live row.
      if [ "$st" = provider-unavailable ]; then
        case "$(live_get "$lf" refusal)" in
          exhausted)  lbl='no-credit' ;;
          credential) lbl='bad-key' ;;
        esac
      fi
      # Braced: an unbraced $RED before a multibyte glyph is parsed as part of the
      # variable NAME by bash 3.2 ("RED⚠: unbound variable").
      [ "$stale" = 1 ] && gl="${RED}⚠${RST}"
      # …and the LABEL moves with the glyph. A gone row that still reads `running` in
      # the one column an operator scans is the 2026-08-17 mistake in miniature: the
      # scheduler's word for it is stale by definition (nothing survives to update it),
      # so the row says what is TRUE, not what was last written down.
      [ "$dead" = 1 ] && { gl="${RED}✗${RST}"; lbl=gone; }   # outranks ⚠: gone is not slow
      br="$(branch_of "$n" "$tasks")"
      prog="$(stories "$n" "$wt" "$staterel" "$state" "$tasks")"
      [ "$prog" = '?/?' ] && prog="$(live_prog "$n" "$state")"
      rn="$(retry_note "$n" "$state" "$retrymax")"
      printf '   %b %-22s %-9s %-7s %s%s%s%s\n' "$gl" "$n" "$lbl" "$prog" "$DIM" "$br" \
        "$([ -n "$rn" ] && printf ' · %s' "$rn")" "$RST"
      if [ -n "$hold_kind" ]; then
        printf '       %s↳ %s%s\n' "$CYN" "$(machine_budget_note "$hold_kind")" "$RST"
      elif [ "$st" = rate-limited ]; then
        printf '       %s↳ %s%s\n' "$CYN" "$(limit_note "$n" "$state" "$limitmax")" "$RST"
      elif [ "$st" = paused ]; then
        # The operator hold. Same ⏸, its own note — and NOT the live_note line: the
        # record's phase here is always 'operator-paused', which would only repeat
        # the word without saying what was kept or how to pick it back up.
        printf '       %s↳ %s%s\n' "$YEL" "$(op_note "$n" "$state")" "$RST"
      elif [ "$st" = awaiting-review ] || [ "$st" = awaiting-decision ] || [ "$st" = awaiting-approval ]; then
        hold_note "$n" "$state" "$st"
      elif [ "$lph" = suspected-limit ]; then
        # Its own arm rather than the generic live_note below, for the same reason
        # the operator pause has one: the phase there would only repeat the label.
        printf '       %s↳ %s%s\n' "$YEL" "$(provider_note "$n" "$state" suspected)" "$RST"
      elif [ "$st" = provider-unavailable ]; then
        # THE REFUSAL, in the words chief already wrote down. Without this arm the row
        # fell to live_note and said `provider-unavailable for 4m` — the coarse phase
        # and nothing else, while the reason (`HTTP 402 (billing_error)`) sat on disk
        # and was read out only by the end-of-run summary. An operator WATCHING a run
        # saw strictly less than one reading its epilogue, which is backwards.
        printf '       %s↳ %s%s\n' "$CYN" "$(provider_note "$n" "$state" refused)" "$RST"
      else
        # What it's doing right now (phase · elapsed-in-phase · story · iter · age)
        # above the note the agent last wrote. Both are optional; neither line prints
        # empty. A stale row says so in words, in red, so the flag survives a grep.
        if [ "$stale" = 1 ] || [ "$dead" = 1 ]; then
          live="$(live_note "$n" "$state" stale)"
          [ -n "$live" ] || live="$(flag_fallback "$dead" "$age" "$(live_phase_age "$n" "$state")")"
          printf '       %s↳ %s%s\n' "$RED" "$live" "$RST"
        else
          live="$(live_note "$n" "$state")"
          [ -n "$live" ] && printf '       %s↳ %s%s\n' "$CYN" "$live" "$RST"
        fi
        if [ "$st" = running ]; then
          act="$(activity_of "$wt/$n/$staterel/progress.txt")"
          [ -n "$act" ] && printf '       %s↳ %s%s\n' "$DIM" "$act" "$RST"
        fi
      fi
      # The per-story DIFF-SIZE BUDGET's finding (engine/budget.sh), on a row in ANY
      # state and silent unless a story went over. It belongs outside the arms above
      # because the case it exists for is the default one: under `warn` the branch
      # MERGES, so this row will read `done`, and the oversize would otherwise have
      # been visible only in a worker log nobody reopens.
      bo="$(jq -r 'select(.over == true)
             | "diff budget: " + ([ (.stories // [])[] | select(.over)
                 | .story + " " + (.lines | tostring) + "L/" + (.files | tostring) + "F" ] | join(", "))
               + " · budget " + (.limit.lines | tostring) + "L/" + (.limit.files | tostring) + "F per story ("
               + (.mode // "warn") + ")"' "$state/parallel/$n.budget.json" 2>/dev/null || echo)"
      [ -n "$bo" ] && printf '       %s↳ %s%s\n' "$YEL" "$bo" "$RST"
      # WORK PRODUCED BUT NOT COMMITTED vs NO WORK PRODUCED. Two findings an operator
      # acts on differently — the first is recoverable by reading a directory, the
      # second is a real signal about the agent — and until now they rendered
      # identically as `✗ failed · no progress last iter`. That row is what sent
      # someone to re-scope tasklist 71 (talos, 2026-08-24) while 2,029 correctly
      # placed files sat uncommitted in its worktree.
      #
      # The driver DECIDED this (pending_record in engine/driver.sh) and the monitor
      # renders it verbatim — the same discipline as the phase field: one writer, no
      # allow-list here, and no second `git status` from a view that refreshes every
      # second. Outside the state arms above because a stop that keeps a worktree can
      # wear more than one coarse state, and silent unless the file exists, so every
      # row that never stopped renders exactly as before.
      pw="$(head -1 "$state/parallel/$n.pending" 2>/dev/null || echo)"
      if [ -n "$pw" ]; then
        case "$pw" in "work pending:"*) pwc="$YEL" ;; *) pwc="$DIM" ;; esac
        printf '       %s↳ %s%s\n' "$pwc" "$pw" "$RST"
      fi
    done
  done
  [ "$UNREG_N" -gt 0 ] && unreg_render
  [ "$ALL" -eq 1 ] && render_all_inflight
  return 0
}

# `lib` renders NOTHING. It is the seam a test uses to source this file and drive the
# rendering helpers (stale_threshold_for_phase · is_stale · live_note) directly against
# a synthetic record — which is how "which phases are exempt from the stall flag" stays
# a checkable table instead of a reading of the shell. Unreachable from the CLI:
# bin/chief only ever passes `once` (chief ps) or `watch` (chief monitor).
# ── THE WATCH LOOP'S STOP CONDITION ──────────────────────────────────────────
#
# `watch` is the only arm that loops, and until this existed nothing could end that
# loop except a human pressing Ctrl-C. Close the window instead and the watcher was
# simply re-parented to init and kept rendering, on its refresh interval, into a
# terminal that no longer existed. Measured on this host 2026-08-19: NINE
# `monitor.sh watch 1` processes, every one with PPID 1, from three abandoned views
# — the oldest 11.5 hours old — found only because someone read the process list by
# hand. `once` (chief ps) was never the defect: it renders and returns.
#
# The stop condition is asked once per tick, and it is deliberately two questions,
# because either one alone misses a real case:
#
#   THE TTY.  The terminal we render to was there when we started and is not there
#   now. This is the direct reading of "the terminal went away", and it is also what
#   keeps the tick below from spinning: a `read` against a hung-up tty returns
#   instantly, so without this the wait could degrade into a busy loop.
#
#   THE PARENT.  We have been re-parented to init. SIGHUP — trapped below — is what
#   a dying terminal sends its FOREGROUND process group, so a watcher started in the
#   background, or one whose parent dies first, never receives it. That is exactly
#   the shape of the nine: no signal ever arrived, and none was ever going to.
#   Skipped when init was ALREADY our parent, which is the normal state under a
#   container entrypoint and a symptom of nothing.
#
# PID reuse could in principle make a dead parent look alive. The failure mode of
# that race is one more tick of a view nobody is reading, never a killed process, so
# it is left alone.
WATCH_PPID="$PPID"
WATCH_TTY=0; [ -t 1 ] && WATCH_TTY=1

watch_should_stop() {
  [ "${WATCH_TTY:-0}" = 1 ] && [ ! -t 1 ] && return 0
  [ "${WATCH_PPID:-1}" = 1 ] && return 1
  ps -o pid= -p "$WATCH_PPID" >/dev/null 2>&1 && return 1
  return 0
}

# ONE PROCESS PER VIEW, not three. `chief monitor` used to leave bin/chief, the
# monitor.sh it forked, and a `sleep` per tick — which is why the nine orphans were
# also the machine's nine `sleep` processes. bin/chief now EXECs into this file, so
# the wrapper is gone; the tick below is bash's own `read` timeout, so the sleep is
# too. `read` needs something to block on: with stdin redirected or closed it returns
# at EOF immediately, and bash 3.2 (macOS) rejects a fractional -t, so both of those
# keep the forked `sleep`. A keypress ending the wait early just refreshes sooner.
WATCH_READ_TICK=0
case "$INTERVAL" in ''|*[!0-9]*) : ;; *) [ -t 0 ] && WATCH_READ_TICK=1 ;; esac

watch_tick() {
  if [ "${WATCH_READ_TICK:-0}" = 1 ]; then
    read -r -t "$INTERVAL" _ 2>/dev/null || :
  else
    sleep "$INTERVAL"
  fi
}

if [ "$MODE" = lib ]; then
  :
elif [ "$MODE" = watch ] || [ "$MODE" = watch-all ]; then
  trap 'printf "\033[?25h"' EXIT                  # always restore the cursor
  # Ctrl-C is unchanged. HUP joins it so the terminal-sent signal ALSO runs the EXIT
  # trap above, instead of taking bash's default terminate and leaving the cursor
  # hidden in whatever shell inherits the tty.
  trap 'exit 0' INT TERM HUP                      # clean exit on Ctrl-C (EXIT trap runs)
  printf '\033[?25l'                              # hide cursor while watching
  while :; do
    watch_should_stop && exit 0
    printf '\033[2J\033[H'                        # clear + home
    render
    printf '\n%s(refresh %ss · Ctrl-C to exit)%s\n' "$DIM" "$INTERVAL" "$RST"
    watch_tick
  done
else
  render
fi
