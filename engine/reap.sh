#!/usr/bin/env bash
# engine/reap.sh — find and reap ORPHANED chief processes. TWO KINDS, reported
# separately because they cost different things to end:
#   · agent WORK still running (and still spending account quota) with no live,
#     registered run behind it — the bulk of this file, keyed on cwd/argv/env, and
#   · an abandoned VIEW: a `chief monitor` watcher that outlived the terminal that
#     asked for it. It spends nothing and holds nothing, but it loops forever, it
#     matches NONE of the three keys below, and a sweep that only knew about the
#     first kind reported "no orphaned chief processes" with nine of them running.
#     See "the other orphan" further down.
#
# WHY THIS EXISTS. The driver's startup sweep used to be one line:
#
#     orphans="$(pgrep -f "$WT_ROOT" | grep -vx "$$")"; echo "$orphans" | xargs kill -9
#
# and it reaped exactly the wrong layer. `engine/driver.sh`, `engine/agent.sh` and
# `claude --dangerously-skip-permissions --print` carry NO worktree path in their
# command line — only their transient children do (pytest, a build, a game engine).
# So the pattern matched the leaves, killed them, and left the engine above them
# alive to spawn more. It was also silent (`kill -9` with output suppressed) and it
# only ever ran when somebody started a NEW run on that same repo, so an orphan
# could spend for hours unwatched.
#
# THE DURABLE MARKERS this uses instead — neither of which can be argued away by a
# process that chose a boring argv:
#
#   1. CWD. Every process in an agent's tree runs with its cwd inside the run's
#      git worktree (`$WT_ROOT/<tasklist>`), because that is where the driver puts
#      the agent. The path is not in argv, but it IS in the process table — via
#      /proc/<pid>/cwd on Linux, `lsof -d cwd` on macOS. And the worktree root is
#      chief's own directory (under $CHIEF_PREFIX), so a match there is chief's
#      work by construction and names the repo + tasklist it belonged to.
#   2. A SPAWN MARKER on argv, `--chief-run=<run-id>`, stamped by driver.sh on
#      itself (it re-execs once to place it) and on every `agent.sh` frame it
#      starts, and exported as $CHIEF_RUN_ID to the whole tree. The run id encodes
#      the repo (`<repo>-<cksum>-<epoch>-<pid>`), so a sweep can scope itself to
#      ONE repo's runs. This is what catches the driver, whose own cwd is wherever
#      the operator happened to be standing.
#   3. THE INHERITED MARKER, that same $CHIEF_RUN_ID read back out of a candidate's
#      ENVIRONMENT. Keys 1 and 2 are both escapable in principle — chdir out of the
#      worktree, exec with a boring argv — but an exported variable is inherited by
#      every descendant through both. It is the residual case, and it is cheap: the
#      export already exists, this only reads it. Same run id, so the same repo
#      scoping applies. Union, not replacement: matching ANY of the three keys makes
#      a process a candidate, so neither of the other two can regress.
#      How much it actually carries, and where it stops. A field census of 176
#      orphans across three repos found key 1 covering MORE than expected — the bare
#      `yes` load-generators (whose cwd `lsof` still reported after the worktree was
#      deleted) and a whole server + npm/tsx tree both sat squarely inside it. The
#      167 leaked integration-test servers that ran out of a temp dir were the
#      suspected escapees, but their cwd was never recorded before they were killed,
#      so whether they beat key 1 was never established. The shape this key exists
#      for, though, is no longer a hypothesis — it has been seen:
#      FIELD RECORD, 2026-09-11, macOS 26.5. Four runs were cut off around 00:58,
#      every driver pid dead and every state file still reading `running`. A manual
#      sweep found `UnrealEditor-Cmd -unattended` on a temporary
#      `engine-version-probe-<uuid>.uproject` spawned by a downstream tasklist's run:
#      PPID 1, cwd in `/Users/Shared/Epic Games/UE_5.8/…`, NO marker on argv, 78
#      minutes old, 199% CPU, and ignoring SIGTERM. That is exactly the residual
#      shape — chdir'd out of the worktree AND wearing an argv that says nothing —
#      and it was burning two cores on the one platform where the key built for it
#      is dark. So this key is a PROVEN hole rather than belt-and-braces, and the
#      proof arrived from the direction that makes it worst.
#      Where a host will not show another process's environment (macOS since SIP
#      accepts `ps -E` and silently prints none), this key degrades to NOTHING. The
#      availability is PROBED, never assumed, so an empty read is reported as "the
#      key is inactive" and never as "no orphans" — but an inactive key is not a
#      covered shape, and cwd + argv alone do not cover this one. What covers it on
#      such a host is KEY 4 below, which reads no environment at all; the report
#      says so in the same breath as "inactive", so an empty sweep on macOS can
#      never be read as "nothing escaped".
#      Coverage is RECORDED rather than inferred: test/reap-escaped.sh rebuilds the
#      field process and asks all four keys one at a time, printing each answer, so
#      the log says which key saw it on which platform. test/teardown.sh part 4 pins
#      this key itself on hosts that have it (detached from the tree, `sleep` for a
#      command line, in a temp dir).
#      Inheritance is also what makes key 3 the DANGEROUS one, so it alone is gated —
#      see "the inherited marker's blast radius" below.
#   4. THE DESCENDANT LEDGER (engine/ledger.sh), which is the same residual case
#      approached from the other end. Keys 1-3 all SEARCH for a process, and the
#      shape key 3 exists for is invisible to a search on a host that will not show
#      another process's environment — on macOS, key 3 is inert and that shape has no
#      key at all. So while a run is LIVE its driver RECORDS its own process tree
#      (pid · start time · command) beside its <pid>.run file, once per scheduler
#      poll; a still-live pid in a DEAD run's ledger is a candidate whatever its cwd,
#      argv or environment now say. PID REUSE is the failure to refuse, so an entry
#      whose pid is alive with a DIFFERENT start time than the one recorded is
#      reported LEFT ALONE and never signalled. Bounded, not eliminated: what is
#      spawned and orphaned inside one poll interval was never recorded. Union, like
#      the rest — it can only ever add a candidate.
#
# SCOPING — what this must never kill:
#   · another repo's run, or another driver's tree (scope by worktree root / run-id
#     prefix; every candidate is checked against the live registry),
#   · a REGISTERED live run (its driver pid + every descendant is protected),
#   · a live driver that merely lost its run file (it still holds its repo's
#     driver.lock — that is a bookkeeping bug, not an orphan; `chief ps` reports it),
#   · this process, its ancestors, or any process belonging to another user,
#   · a developer's own `claude`/engine processes running anywhere else on the box.
# The protected set is computed BEFORE and AGAIN AFTER the candidate scan, and a pid
# must be absent from both to be reaped — otherwise a live run that spawns a fresh
# agent turn mid-scan could be mistaken for an orphan.
#
# Usable two ways:
#   ·  sourced by engine/driver.sh (the startup sweep, scoped to that repo), and
#   ·  run directly — `chief reap [-n] [--grace N]` — which is the path that does
#      NOT require starting a new run on the repo that stranded the orphan.
#
# Bash 3.2 compatible (no arrays, no process substitution, no GNU-only ps flags).
set -uo pipefail

_REAP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# chief_scan_descendants lives in lib.sh; driver.sh has already sourced it when this
# file is sourced from there, so only pay for it when running standalone.
if ! command -v chief_scan_descendants >/dev/null 2>&1; then
  # shellcheck source=engine/lib.sh
  . "$_REAP_DIR/lib.sh"
fi

if ! command -v chief_prefix >/dev/null 2>&1; then
  # shellcheck source=engine/paths.sh
  . "$_REAP_DIR/paths.sh"
fi

# The DISK half of the same idea. This file collects orphaned PROCESSES; sweep.sh
# knows how to collect the bytes they left behind, and cannot decide on its own
# whether a run is still behind a worktree — that is this file's question. driver.sh
# has already sourced it when reap.sh is sourced from there.
if ! command -v chief_sweep_candidate >/dev/null 2>&1; then
  # shellcheck source=engine/sweep.sh
  . "$_REAP_DIR/sweep.sh"
fi

# KEY 4, the descendant ledger (engine/ledger.sh). Sourced unconditionally — this
# file is the only consumer, and the driver reaches the recording half through here.
# It calls chief_ns_token and chief_runs_dir, both defined BELOW: function bodies
# resolve at call time, and nothing here runs at source time.
# shellcheck source=engine/ledger.sh
. "$_REAP_DIR/ledger.sh"

CHIEF_PREFIX_DEFAULT="$(chief_prefix)"
CHIEF_WT_ROOT_ALL="$(chief_worktree_root)"             # every repo's worktrees live here
CHIEF_RUN_MARKER="--chief-run="                        # the argv spawn marker

# ── primitives ───────────────────────────────────────────────────────────────

chief_reap_canon() {   # $1 = dir -> its canonical path ('' when it doesn't exist)
  [ -d "${1:-}" ] || return 0
  ( cd "$1" 2>/dev/null && pwd -P ) 2>/dev/null
}

# Liveness that is NOT fooled by a zombie. `kill -0` succeeds on a zombie, so a
# reaped-but-unwaited child would look alive forever and every escalation below it
# would spin out its full grace period for nothing.
chief_pid_alive() {    # $1 = pid
  case "${1:-}" in ''|*[!0-9]*) return 1 ;; esac
  local stat; stat="$(ps -o stat= -p "$1" 2>/dev/null)"
  case "${stat# }" in
    Z*) return 1 ;;
    ?*) return 0 ;;
    # No answer is not "dead": a slim container image may have no ps at all, and reading
    # that as dead would hand a live driver's lock to a second one.
    # /proc answers for a process this user may not signal.
    *)  [ -d "/proc/$1" ] || kill -0 "$1" 2>/dev/null ;;
  esac
}

# ── WHOSE PID NUMBERS ARE THESE? ─────────────────────────────────────────────
#
# Every key below — the <pid>.run registry, driver.lock, the run id's trailing pid —
# is a PID, and a pid means nothing without the namespace it was numbered in. On a
# laptop there is only one and this is invisible. A container has its own, and the
# state prefix may be SHARED with the namespace that wrote it (a bind-mounted
# ~/.chief, a volume mounted into two containers, `docker run -v` against the host's
# prefix). Then pid 42 in the registry is a live driver over there and, here, either
# nothing or somebody else's process entirely — and every pid-keyed decision reads
# backwards:
#
#   · `chief ps` DELETES the run file of a live foreign run ("its pid is dead").
#   · the driver declares a foreign driver.lock stale and STEALS it — two drivers on
#     one repo, which is the single thing that lock exists to prevent.
#   · a foreign run file's pid collides with a local pid and a running driver is
#     mistaken for registered (or a candidate is spared for the wrong reason).
#
# So every record that carries a pid also carries the namespace token it was numbered
# in, and a reader that sees a FOREIGN token declines to interpret the pid at all —
# it neither reaps nor deletes nor steals on the strength of it. Degrading to nothing
# is the whole point: the alternative is acting confidently on a number that means
# something else.
#
# The token, in order:
#   1. $CHIEF_PID_NS               — explicit, for a host that knows better.
#   2. ns:<inode> from /proc/self/ns/pid — Linux, exact, and identical across two
#      containers that genuinely SHARE a namespace (`--pid=host`), which is right.
#   3. proc:<hostname>             — /proc but no ns link (old/restricted kernel).
#      A proxy: containers get their own UTS namespace by default.
#   4. host                        — no /proc at all (macOS/BSD): ONE machine-wide pid
#      space. Deliberately a constant, not the hostname — a laptop's hostname changes
#      with the network, and that must not turn yesterday's records foreign.
CHIEF_NS_TOKEN=""
chief_ns_token() {
  local ns h
  if [ -z "$CHIEF_NS_TOKEN" ]; then
    if [ -n "${CHIEF_PID_NS:-}" ]; then
      CHIEF_NS_TOKEN="${CHIEF_PID_NS}"
    else
      ns="$(readlink /proc/self/ns/pid 2>/dev/null || echo)"
      case "$ns" in
        *'['*']') ns="${ns#*[}"; CHIEF_NS_TOKEN="ns:${ns%]}" ;;
        *) if [ -d /proc/self ]; then h="$(hostname 2>/dev/null || echo)"; CHIEF_NS_TOKEN="proc:${h:-unknown}"
           else CHIEF_NS_TOKEN="host"; fi ;;
      esac
    fi
  fi
  printf '%s' "$CHIEF_NS_TOKEN"
}

# Does $1 name a DIFFERENT pid namespace than this process runs in? An EMPTY token is
# not foreign: it is a record written by an engine older than this field, or by a host
# that could not tell, and treating those as foreign would silently retire the stale
# -lock and stale-run-file cleanup that every ordinary run depends on. Unknown means
# "assume local, behave exactly as before"; only an explicit mismatch changes anything.
chief_ns_foreign() {   # $1 = recorded token
  [ -n "${1:-}" ] || return 1
  [ "$1" = "$(chief_ns_token)" ] && return 1
  return 0
}

# The namespace token recorded in a <pid>.run file ('' for a pre-0.8.14 file).
chief_run_file_ns() {  # $1 = run file
  sed -n 's/^ns=//p' "${1:-}" 2>/dev/null | head -1
}

# The namespace token recorded alongside a driver.lock's pid ('' when absent).
chief_lock_ns() {      # $1 = lock dir
  cat "${1:-}/ns" 2>/dev/null | head -1
}

chief_pid_cmd() {      # $1 = pid -> its command line, trimmed for a report line
  ps -o command= -p "$1" 2>/dev/null | head -1 | cut -c1-88
}

chief_pid_tag() {      # $1 = pid -> the run id from its argv marker ('' if unmarked)
  ps -o command= -p "$1" 2>/dev/null | head -1 | tr ' ' '\n' \
    | sed -n "s/^${CHIEF_RUN_MARKER}//p" | head -1
}

# Every process of THIS user whose cwd is DIR or below it, as "<pid> <cwd>" lines.
# /proc first (Linux, exact and cheap), `lsof -d cwd` second (macOS, ~0.2s for the
# whole process table). With neither, the cwd marker degrades to nothing and the
# argv marker still carries the sweep — never a false positive.
chief_pids_cwd_under() {   # $1 = dir
  local dir d p n
  dir="$(chief_reap_canon "${1:-}")"
  [ -n "$dir" ] || return 0
  if [ -d /proc/self ] && [ -e /proc/self/cwd ]; then
    for d in /proc/[0-9]*; do
      [ -e "$d/cwd" ] || continue
      p="${d#/proc/}"
      n="$(readlink "$d/cwd" 2>/dev/null)" || continue
      [ -n "$n" ] || continue
      case "$n" in "$dir"|"$dir"/*) printf '%s %s\n' "$p" "$n" ;; esac
    done
    return 0
  fi
  command -v lsof >/dev/null 2>&1 || return 0
  lsof -u "$(id -u)" -a -d cwd -F pn 2>/dev/null | awk -v dir="$dir" '
    /^p/ { p = substr($0, 2); next }
    /^n/ { n = substr($0, 2); if (n == dir || index(n, dir "/") == 1) print p, n }'
}

# Can this host show us ANOTHER process's environment at all? PROBED, not assumed,
# because the two ways it can be answered differ in kind:
#   · Linux: /proc/<pid>/environ, readable for this user's own processes, exact.
#   · macOS: nothing. `ps -E` is accepted and simply prints no environment (SIP),
#     for another process AND for this one — which is what the probe below detects.
# Echoes the mechanism to use — "proc" | "ps" | "" when unavailable. Cached per
# shell; the internal "-" is "probed and unavailable", distinct from "not yet
# probed", and is stripped on the way out.
CHIEF_ENV_KEY_MODE=""
chief_env_key_mode() {
  local plain full kv
  if [ -z "$CHIEF_ENV_KEY_MODE" ]; then
    CHIEF_ENV_KEY_MODE="-"
    kv=""
    if [ -r /proc/self/environ ]; then
      IFS= read -r -d '' kv 2>/dev/null < /proc/self/environ || true
    fi
    if [ -n "$kv" ]; then
      CHIEF_ENV_KEY_MODE="proc"
    else
      # `-E` appends the environment to the command column where it works at all.
      # Compare against the same read without it: identical output means it added
      # nothing, and an env-keyed sweep here would find nothing however many
      # orphans there are.
      plain="$(ps -o command= -p "$$" 2>/dev/null | head -1)"
      full="$(ps -E -o command= -p "$$" 2>/dev/null | head -1)"
      [ -n "$full" ] && [ "$full" != "$plain" ] && CHIEF_ENV_KEY_MODE="ps"
    fi
  fi
  printf '%s' "${CHIEF_ENV_KEY_MODE#-}"
  return 0
}

# Every process of THIS user whose ENVIRONMENT carries a CHIEF_RUN_ID with the given
# prefix, as "<pid> <runid>" lines. The prefix is the run-id scope key 2 uses
# (`<repo>-<cksum>-`), so this sweep is scoped to one repo's runs exactly as the argv
# sweep is. Silent — and empty — where chief_env_key_mode reports no mechanism.
#
# OUR OWN run id is never emitted. A host-wide sweep (`chief reap`, prefix '') would
# otherwise match every process of the run this very sweep is running inside — and
# inheritance means that is the whole tree, not just the engine frames key 2 sees. If
# we carry the id, that run is live by construction; the registry check below is the
# wrong place to learn it, because a sweep run with a hermetic $CHIEF_RUNS (the test
# suite does exactly this) cannot see the real run's file.
chief_pids_env_marked() {  # $1 = run id prefix ('' = any chief run)
  local want="${1:-}" self="${CHIEF_RUN_ID:-}" d p v kv
  case "$(chief_env_key_mode)" in
    proc)
      for d in /proc/[0-9]*; do
        [ -r "$d/environ" ] || continue      # another user's, or already gone
        p="${d#/proc/}"; v=""
        while IFS= read -r -d '' kv; do
          case "$kv" in CHIEF_RUN_ID=*) v="${kv#CHIEF_RUN_ID=}"; break ;; esac
        # stderr FIRST: redirections apply left to right, and a process that exits
        # between the test above and this open is the shell's own error to print.
        done 2>/dev/null < "$d/environ"
        [ -n "$v" ] || continue
        [ -n "$self" ] && [ "$v" = "$self" ] && continue
        case "$v" in "$want"*) printf '%s %s\n' "$p" "$v" ;; esac
      done
      ;;
    ps)
      ps -E -o pid=,command= -U "$(id -u)" 2>/dev/null | awk -v want="$want" -v self="$self" '
        { for (i = 2; i <= NF; i++) if (index($i, "CHIEF_RUN_ID=") == 1) {
            v = substr($i, 14)
            if (v != self && (want == "" || index(v, want) == 1)) print $1, v
            break } }'
      ;;
  esac
  return 0
}

chief_pids_tagged() {  # $1 = argv substring -> pids of THIS user carrying it
  local p
  [ -n "${1:-}" ] || return 0
  # `--` is load-bearing: the marker STARTS with `--`, and without the separator
  # pgrep parses the pattern as its own option and matches nothing (silently).
  for p in $(pgrep -u "$(id -u)" -f -- "$1" 2>/dev/null); do
    [ "$p" = "$$" ] && continue
    printf '%s\n' "$p"
  done
  return 0
}

chief_ancestors() {    # $1 = pid -> that pid and every ancestor of it, up to init
  local p="${1:-}" n=0
  while [ -n "$p" ] && [ "$n" -lt 64 ]; do
    case "$p" in ''|*[!0-9]*) break ;; esac
    [ "$p" -le 1 ] && break
    printf '%s\n' "$p"
    p="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    n=$(( n + 1 ))
  done
  return 0
}

# A repo's state dir, as its .chief/config declares it (default .chief/state) — the
# same cheap config read driver.sh uses for CHIEF_TASKS_DIR.
chief_state_rel() {    # $1 = repo root
  local v
  v="$(sed -n 's/^[[:space:]]*CHIEF_STATE_DIR=\([^ #]*\).*/\1/p' "$1/.chief/config" 2>/dev/null | tail -1)"
  v="$(printf '%s' "$v" | tr -d "\"'")"
  printf '%s' "${v:-.chief/state}"
}

# ── the protected set ────────────────────────────────────────────────────────

CHIEF_PROTECTED=" "
chief_protected_reset() { CHIEF_PROTECTED=" "; }

_chief_protect() {     # $1 = pid — add it to the protected set
  case "${1:-}" in ''|*[!0-9]*) return 0 ;; esac
  case "$CHIEF_PROTECTED" in *" $1 "*) return 0 ;; esac
  CHIEF_PROTECTED="$CHIEF_PROTECTED$1 "
}

_chief_protect_tree() {   # $1 = pid — protect it AND everything below it, if alive
  local pid="${1:-}" p
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  chief_pid_alive "$pid" || return 0
  _chief_protect "$pid"
  chief_scan_descendants "$pid"
  for p in $CHIEF_DESCENDANTS; do _chief_protect "$p"; done
  return 0
}

# Accumulates (never resets) so it can be called twice around the candidate scan.
chief_protected_pids() {
  local runs f pid repos repo lockpid p
  for p in $(chief_ancestors "$$"); do _chief_protect "$p"; done
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  # Deliberately NOT namespace-filtered, unlike every other registry read. A foreign
  # run file's pid can only ever ADD to the protected set, and this set only ever
  # SPARES: the worst a numeric coincidence buys is one orphan surviving a sweep. The
  # namespace checks exist to stop confident destruction, so on the one path where
  # ambiguity is safe, ambiguity wins.
  for f in "$runs"/*.run; do
    [ -e "$f" ] || continue
    pid="$(sed -n 's/^pid=//p' "$f" 2>/dev/null | head -1)"
    _chief_protect_tree "$pid"
  done
  # A driver holding its repo's driver.lock is RUNNING, whatever the registry says.
  # Losing the run file is a bookkeeping failure; killing it blind would turn that
  # into lost work.
  repos="${CHIEF_REPOS:-$CHIEF_PREFIX_DEFAULT/repos}"
  if [ -f "$repos" ]; then
    while IFS= read -r repo; do
      [ -n "$repo" ] || continue
      lockpid="$(cat "$repo/$(chief_state_rel "$repo")/driver.lock/pid" 2>/dev/null || echo)"
      _chief_protect_tree "$lockpid"
    done < "$repos"
  fi
  return 0
}

# ── the inherited marker's blast radius ──────────────────────────────────────
#
# Keys 1 and 2 are EARNED: a cwd inside chief's own directory, or an argv the engine
# stamped on itself. Key 3 is INHERITED, and inheritance is indiscriminate — every
# descendant carries $CHIEF_RUN_ID through chdir, exec and argv, forever, including a
# terminal an operator opened out of an agent's environment. That reach is the whole
# point of the key and also the whole risk of it, so key 3 — and ONLY key 3 — passes
# three gates before a pid becomes a candidate:
#
#   a. the id must NAME A RUN. `<repo>-<cksum>-<epoch>-<pid>`: an id whose cksum,
#      epoch or driver-pid field is missing or non-numeric is not something this
#      engine minted, so it is not evidence of anything.
#   b. the run it names must be DEAD. A marker on a live run's process is stale
#      bookkeeping at worst, never a licence to kill.
#   c. the carrier must not be somebody's SHELL.
#
# All three only ever REMOVE an env-keyed candidate — none of them can subtract from
# what the cwd or argv key found, so 75's coverage cannot regress.

# The two fields that make an id name a RUN rather than just a string: which driver
# minted it, and when. (`chief_run_id_cksum`, which names the repo, is defined with
# the registry helpers below.)
chief_run_id_pid()   { local k="${1:-}"; printf '%s' "${k##*-}"; }
chief_run_id_epoch() { local k="${1:-}"; k="${k%-*}"; printf '%s' "${k##*-}"; }

# Gate (a). A CHIEF_RUN_ID an operator exported by hand, or a value some other tool
# happens to use, must not be a licence to kill — it has to parse as one of ours.
chief_run_id_wellformed() {   # $1 = run id
  local id="${1:-}" f
  case "$id" in *-*-*-*) ;; *) return 1 ;; esac      # <repo>-<cksum>-<epoch>-<pid>
  for f in "$(chief_run_id_cksum "$id")" "$(chief_run_id_epoch "$id")" "$(chief_run_id_pid "$id")"; do
    case "$f" in ''|*[!0-9]*) return 1 ;; esac
  done
  [ "$(chief_run_id_pid "$id")" -gt 1 ] || return 1
  return 0
}

# ── CAN THIS SWEEP EVEN SEE THE REGISTRY THE RUN BELONGS TO? ─────────────────
#
# "No run file for this marker" is the entire evidence for "orphan", and an ABSENCE
# is only evidence when you are looking in the right place. Point a sweep at a
# $CHIEF_RUNS that is not the one a run registered into — a hermetic test's temp
# prefix, a container's, a second install's — and every perfectly healthy run on the
# host reads as orphaned. That is not hypothetical: `test/reapscope.sh` and
# `test/reapenv.sh` invoked a host-wide `chief reap` out of a temp prefix and it
# killed three live runs in three sibling repos (2026-08-17). Only the run the sweep
# was executing inside survived, because $CHIEF_RUN_ID excluded it by construction.
#
# So a run-marked process may only be reaped when THIS install can ACCOUNT for the
# run its marker names. Three independent reads, any one of which is enough:
#
#   1. a run file in our $CHIEF_RUNS claims the id — we are looking at its registry,
#      so what that registry says (or does not say) about it is meaningful;
#   2. the id's cksum names a repo in our known-repos registry ($CHIEF_REPOS) — the
#      same lookup chief_find_unregistered_drivers already scopes itself with;
#   3. the id's cksum names a worktree dir under OUR worktree root. The driver
#      mkdir's $WT_ROOT for itself before it does anything else, so this holds for
#      every run this prefix has ever started — including one whose repo fell out of
#      the known-repos registry, which must not turn a real orphan unreapable.
#
# None of the three: the run belongs to somebody else's prefix, our registry was
# never going to know about it, and its absence there says NOTHING. Report it and
# leave it alone. The asymmetry decides it — an orphan that survives this sweep is
# reaped by the next one, and a live run that does not survive cannot be un-killed.
#
# This applies to the argv key and the inherited key alike, on purpose. The cwd key
# needs no such check: it only ever matches inside $CHIEF_WT_ROOT_ALL, which IS this
# prefix, so a cwd match is resolvable by construction. And applying it to argv is
# what makes macOS and Linux agree — under SIP the environment key is inert, so argv
# is the FALLBACK there, and a fallback must never be more aggressive than the
# primary it stands in for.

# (1) Does a run file in THIS registry claim the id? Matched on the runid= field, the
# same way chief_run_id_live reads it.
chief_run_id_registered() {   # $1 = run id
  local id="${1:-}" runs f
  [ -n "$id" ] || return 1
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  for f in "$runs"/*.run; do
    [ -e "$f" ] || continue
    [ "$(sed -n 's/^runid=//p' "$f" 2>/dev/null | head -1)" = "$id" ] && return 0
  done
  return 1
}

# The three reads, cheapest first. (3) is inline because it is one glob: the per-repo
# worktree dir is `<basename>-<cksum of the repo's absolute path>` and the run id
# carries the same cksum, so it answers without needing the repo path itself.
chief_run_id_resolvable() {   # $1 = run id -> 0 when this install can account for it
  local id="${1:-}" ck d
  [ -n "$id" ] || return 1
  chief_run_id_registered "$id"        && return 0     # (1) our registry claims it
  [ -n "$(chief_repo_for_run "$id")" ] && return 0     # (2) its repo is one of ours
  ck="$(chief_run_id_cksum "$id")"                     # (3) its worktrees are ours
  case "$ck" in ''|*[!0-9]*) return 1 ;; esac
  for d in "$CHIEF_WT_ROOT_ALL"/*-"$ck"; do
    [ -d "$d" ] && return 0
  done
  return 1
}

# Gate (b). Both answers compare the WHOLE id, epoch included — that is what tells two
# runs of the same repo apart, and what makes pid reuse unable to fake a live run: a
# recycled pid would have to be wearing the same marker to pass.
chief_run_id_live() {         # $1 = run id -> 0 when the run it names is still running
  local id="${1:-}" pid runs f rp
  pid="$(chief_run_id_pid "$id")"
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  for f in "$runs"/*.run; do                # registered: a run file claiming this id
    [ -e "$f" ] || continue
    [ "$(sed -n 's/^runid=//p' "$f" 2>/dev/null | head -1)" = "$id" ] || continue
    # Written in another PID namespace: its pid is not a question this process can
    # answer, so it is not evidence either way. Fall through to the argv check, which
    # reads THIS namespace's process table and is always answerable.
    chief_ns_foreign "$(chief_run_file_ns "$f")" && continue
    rp="$(sed -n 's/^pid=//p' "$f" 2>/dev/null | head -1)"
    chief_pid_alive "$rp" && return 0
  done
  # Unregistered but alive — the run file is a bookkeeping artefact, the process table
  # is the fact. This is the same "lost its run file" case the protected set spares.
  chief_pid_alive "$pid" && [ "$(chief_pid_tag "$pid")" = "$id" ] && return 0
  return 1
}

# Gate (c). Does this pid look like a person's own interactive shell? Inheritance
# reaches one the moment somebody opens a terminal out of an agent's environment, and
# reaping it takes their session and — through the descendant walk — their editor.
#
# The test is on SHAPE, not on a tty (a driver started under nohup has none either):
# a shell invoked with no SCRIPT OPERAND — `-zsh`, `bash`, `bash --norc -i` — is a
# shell somebody is typing into. Every shell the engine runs carries an operand and
# cannot be spelled without one: driver.sh and agent.sh are `bash <path> --chief-run=…`
# and a tool step is `bash -c <command>`. So the gate costs the sweep nothing real.
#
# Deliberately one-way and deliberately generous. It narrows what INHERITANCE alone
# may claim, not what chief's own directory may: a terminal opened INSIDE the worktree
# is still key 1's, exactly as it was before this key existed.
chief_is_interactive_shell() {   # $1 = pid
  local pid="${1:-}" cmd
  case "$pid" in ''|*[!0-9]*) return 1 ;; esac
  cmd="$(ps -o command= -p "$pid" 2>/dev/null | head -1)"
  [ -n "$cmd" ] || return 1
  # A subshell so `set -f` (a command line may contain a glob) stays local.
  ( set -f
    # shellcheck disable=SC2086
    set -- $cmd
    b="${1#-}"; b="${b##*/}"                # a login shell wears a leading '-'
    case "$b" in sh|bash|zsh|ksh|ksh93|dash|ash|fish|csh|tcsh) ;; *) exit 1 ;; esac
    shift
    while [ "$#" -gt 0 ]; do
      case "$1" in -*) ;; *) exit 1 ;; esac  # an operand — a script, not a prompt
      shift
    done
    exit 0 )
}

# ── identification ───────────────────────────────────────────────────────────

# "<repo> · <tasklist>" for a path inside the worktree root, so a reap can name the
# run it belonged to instead of printing a bare pid.
chief_run_label() {    # $1 = a path under .../worktrees/
  local p="${1:-}" rel repo task
  case "$p" in
    */worktrees/*) rel="${p#*/worktrees/}" ;;
    *) printf '%s' "$p"; return 0 ;;
  esac
  repo="${rel%%/*}"; repo="${repo%-*}"          # <repo>-<cksum> -> <repo>
  task=""
  case "$rel" in */*) task="${rel#*/}"; task="${task%%/*}" ;; esac
  if [ -n "$task" ]; then printf '%s · %s' "${repo:-?}" "$task"; else printf '%s' "${repo:-?}"; fi
}

# ── ATTRIBUTION: whose work was that, and how did the sweep decide it was dead ─
#
# A reap is irreversible, so the lines that precede it have to answer the only two
# questions an operator has when they find work missing: WHOSE run was that, and on
# what evidence was it called dead. A key tag ("[argv] chief engine process") answers
# neither — it names what MATCHED, not what was matched. The incident this file
# documents is exactly that gap: a sweep destroyed live runs in three sibling repos
# and named neither the repos nor the runs, so the loss was found by its absence.
#
# Two facts per pid, printed before any signal is sent:
#   chief_reap_origin    — repo · tasklist · run id, as well as this install can name them
#   chief_reap_evidence  — WHICH of the three resolvable reads accounted for the run,
#                          and that its driver pid is gone. An orphan line and a
#                          "left alone" line must not be mistakable for one another.

# The repo is named from the first of these that answers: the known-repos registry
# (an absolute path), a worktree dir carrying the run id's cksum, the worktree path
# that matched this pid, else the cksum — which is at least stable across reports.
chief_reap_origin() {    # $1 = run id  [$2 = a path under the worktree root]
  local rid="${1:-}" hint="${2:-}" rel wt="" task="" repo ck d b
  case "$hint" in
    */worktrees/*) rel="${hint#*/worktrees/}"; wt="${rel%%/*}"
                   case "$rel" in */*) task="${rel#*/}"; task="${task%%/*}" ;; esac ;;
  esac
  repo="$(chief_repo_for_run "$rid")"
  ck="$(chief_run_id_cksum "$rid")"
  case "$ck" in ''|*[!0-9]*) ck="" ;; esac
  if [ -z "$repo" ] && [ -n "$ck" ]; then
    for d in "$CHIEF_WT_ROOT_ALL"/*-"$ck"; do
      [ -d "$d" ] || continue
      b="${d##*/}"; repo="${b%-*} (by worktree)"; break
    done
  fi
  [ -n "$repo" ] || [ -z "$wt" ] || repo="${wt%-*} (by worktree)"
  [ -n "$repo" ] || repo="unknown${ck:+ (repo cksum $ck)}"
  printf 'repo %s' "$repo"
  [ -n "$task" ] && printf ' · tasklist %s' "$task"
  printf ' · run %s' "${rid:-unknown (no --chief-run= marker on argv)}"
}

# US-1 guarantees an unresolvable run is never reaped, so every orphan line can say
# which read accounted for it — and therefore that the registry it is being judged
# against is the one it belongs to.
chief_reap_evidence() {  # $1 = run id ('' when the pid was matched without one)
  local rid="${1:-}" dp
  if [ -z "$rid" ]; then
    printf 'no run marker to resolve; matched by its cwd inside %s, which is this install'"'"'s own worktree root' \
      "$CHIEF_WT_ROOT_ALL"
    return 0
  fi
  dp="$(chief_run_id_pid "$rid")"
  if chief_run_id_registered "$rid"; then
    printf 'a run file in %s claims this run, and its driver (pid %s) is gone' \
      "$(chief_runs_dir)" "$dp"
  elif [ -n "$(chief_repo_for_run "$rid")" ]; then
    printf 'no run file in %s; its repo IS in %s, and its driver (pid %s) is gone' \
      "$(chief_runs_dir)" "$(chief_repos_dir)" "$dp"
  else
    printf 'no run file in %s; its worktrees ARE under %s, and its driver (pid %s) is gone' \
      "$(chief_runs_dir)" "$CHIEF_WT_ROOT_ALL" "$dp"
  fi
}

# ── THE OTHER ORPHAN: A VIEW THAT OUTLIVED ITS TERMINAL ──────────────────────
#
# Everything above hunts agent WORK. A `chief monitor` watcher is not work — it
# re-renders the registry on a refresh interval and spends no quota — but it LOOPS,
# and until engine/monitor.sh grew a stop condition nothing could end that loop but
# Ctrl-C. Close the window instead and the watcher was re-parented to init and kept
# rendering into a terminal that no longer existed. Measured on this host 2026-08-19:
# NINE of them, every one PPID 1, from three abandoned views, the oldest 11.5 hours
# old — and `chief reap` run against those nine printed "no orphaned chief processes".
#
# It could not have done otherwise. A viewer carries no `--chief-run=` marker and no
# inherited $CHIEF_RUN_ID, its cwd is wherever the operator happened to be standing,
# and no run was ever behind it — so all three keys above miss it BY CONSTRUCTION,
# and its absence from the registry is not a bug in the registry. A cleanup command
# that reports clean while nine orphans run is worse than no cleanup command, because
# it answers the question the operator actually asked.
#
# So a viewer is found on its OWN key — chief's own `engine/monitor.sh watch` argv —
# and reported as its OWN KIND. That separation is not cosmetic: ending a viewer
# costs a redraw, ending an agent tree costs a run's worth of work, and one
# undifferentiated list makes the free case and the expensive case look alike.
#
# HOST-WIDE, and `--scope` cannot narrow it: a viewer belongs to no run and carries
# no run id, so there is no repo to scope it to. That is also why it needs none of
# the registry reasoning above — orphan-hood here is read from the process table
# alone (is anyone still its parent), never from a run file, so a sweep pointed at
# the wrong prefix cannot get this half wrong in either direction.

# The argv of a LOOPING view. `once` (chief ps) is deliberately not here: it renders
# and returns, so it cannot be an orphan and was never the defect.
CHIEF_VIEW_MARKER="engine/monitor.sh watch"

chief_pid1_comm() { ps -o comm= -p 1 2>/dev/null | head -1 | tr -d ' '; }

# Is PID 1 on this host an init — i.e. does "PPID 1" MEAN re-parented?
#
# On a laptop, always, and this question is invisible. In a container PID 1 is
# frequently the entrypoint itself, and if that entrypoint is a shell then a viewer
# started from it has PPID 1 from birth, with its parent alive and someone reading.
# monitor.sh makes the same distinction from the INSIDE, where it is easy — it
# records its PPID at startup and skips the check when init was already its parent.
# From the outside, after the fact, all we have is what PID 1 IS. An unrecognised
# PID 1 therefore DECLINES rather than guesses: the cost of guessing wrong is killing
# a view somebody is watching, and the cost of declining is one line of report.
chief_pid1_is_init() {
  local c
  c="$(chief_pid1_comm)"; c="${c##*/}"
  case "$c" in
    launchd|init|systemd|tini|docker-init|dumb-init|catatonit|s6-svscan|runsvdir) return 0 ;;
    *) return 1 ;;
  esac
}

CHIEF_VIEWERS=""            # every live chief viewer of this user — orphaned or not
CHIEF_VIEWER_ORPHANS=""     # the subset with no live parent: free to reap
CHIEF_VIEWER_INFO=""        # "<pid>\t<ppid>\t<uptime>\t<command>" per orphan
CHIEF_VIEWER_DECLINED=0     # PPID-1 viewers left alone because PID 1 is not an init
_chief_view=" "

# Sets all four. Also the reason _chief_cand_add can tell a view from a run's tree:
# CHIEF_VIEWERS is every viewer, not just the orphaned ones, so a watcher with a
# LIVE parent is excluded from agent-work candidacy rather than reaped as if it were
# work — which is what would happen to a `chief monitor` started from inside a
# worktree, on the cwd key, with nobody the wiser.
chief_find_orphan_viewers() {
  local p cmd pp up pids="" info=""
  CHIEF_VIEWERS=""; CHIEF_VIEWER_ORPHANS=""; CHIEF_VIEWER_INFO=""
  CHIEF_VIEWER_DECLINED=0; _chief_view=" "
  for p in $(chief_pids_tagged "$CHIEF_VIEW_MARKER"); do
    case "$p" in ''|*[!0-9]*) continue ;; esac
    [ "$p" -le 1 ] && continue
    case "$_chief_view" in *" $p "*) continue ;; esac
    cmd="$(ps -o command= -p "$p" 2>/dev/null | head -1)"
    case "$cmd" in                              # pgrep matched loosely; this is exact
      *"$CHIEF_VIEW_MARKER"|*"$CHIEF_VIEW_MARKER "*) ;;
      *) continue ;;
    esac
    chief_pid_alive "$p" || continue
    _chief_view="$_chief_view$p "
    CHIEF_VIEWERS="$CHIEF_VIEWERS $p"
    pp="$(ps -o ppid= -p "$p" 2>/dev/null | tr -d ' ')"
    case "$pp" in ''|*[!0-9]*) continue ;; esac
    [ "$pp" -le 1 ] || continue                 # a live parent asked for this view
    if ! chief_pid1_is_init; then               # here PID 1 may BE that parent
      CHIEF_VIEWER_DECLINED=$(( CHIEF_VIEWER_DECLINED + 1 ))
      continue
    fi
    up="$(ps -o etime= -p "$p" 2>/dev/null | tr -d ' ')"
    pids="$pids $p"
    info="$info$p	$pp	${up:--}	$(chief_pid_cmd "$p")
"
  done
  CHIEF_VIEWERS="${CHIEF_VIEWERS# }"
  # shellcheck disable=SC2086
  set -- $pids
  CHIEF_VIEWER_ORPHANS="$*"
  CHIEF_VIEWER_INFO="$info"
  return 0
}

CHIEF_ORPHANS=""        # space-separated pids to reap
CHIEF_ORPHAN_INFO=""    # one "<pid><TAB><why><TAB><run id><TAB><path>" line per pid
CHIEF_UNRESOLVED=""     # space-separated pids DELIBERATELY LEFT ALONE (not reaped)
CHIEF_UNRESOLVED_INFO="" # one "<pid><TAB><run id>" line per pid, for the report

_chief_cand=" "
_chief_unres=" "
# $3/$4 are the ATTRIBUTION, carried from the key that matched rather than guessed
# at report time: the run id the pid was judged under, and the worktree path that
# found it (either may be empty — a cwd match need not carry a marker).
_chief_cand_add() {     # $1 = pid, $2 = why, [$3 = run id], [$4 = path] — no filtering yet
  local p="${1:-}"
  case "$p" in ''|*[!0-9]*) return 0 ;; esac
  [ "$p" = "$$" ] && return 0
  [ "$p" -le 1 ] && return 0
  # A VIEW is never agent work, whichever key found it. It reaches here on the cwd
  # key (a `chief monitor` started from inside a worktree) or as a [tree] descendant
  # of something that did, and reaping it under that reason would both mis-name it
  # and kill a watcher whose terminal is still open. The orphaned ones are reaped
  # below as their own kind; the live ones are not reaped at all.
  case "$_chief_view" in *" $p "*) return 0 ;; esac
  case "$_chief_cand" in *" $p "*) return 0 ;; esac
  _chief_cand="$_chief_cand$p "
  # '-' for an absent field, never an empty one: TAB is IFS whitespace, so a `read`
  # split on it COLLAPSES a run of tabs and every later field shifts left.
  CHIEF_ORPHAN_INFO="$CHIEF_ORPHAN_INFO$p	$2	${3:--}	${4:--}
"
}

# A process wearing a run marker this install cannot resolve. NOT a candidate — this
# records it so the sweep can SAY it declined, which is the difference between a clean
# sweep and a blind one an operator has no way to notice.
_chief_unresolved_add() {   # $1 = pid, $2 = run id (may be empty)
  local p="${1:-}"
  case "$p" in ''|*[!0-9]*) return 0 ;; esac
  [ "$p" = "$$" ] && return 0
  [ "$p" -le 1 ] && return 0
  case "$_chief_unres" in *" $p "*) return 0 ;; esac
  _chief_unres="$_chief_unres$p "
  CHIEF_UNRESOLVED_INFO="$CHIEF_UNRESOLVED_INFO$p	${2:-<no run id on argv>}
"
}

# ── KEY 4: WHAT A LIVE RUN RECORDED ABOUT ITS OWN TREE ───────────────────────
#
# engine/ledger.sh writes it; this reads it. The reasoning for the key is there —
# here is what the SWEEP is allowed to conclude from it:
#
#   · the ledger lives in OUR registry, so resolvability (the check keys 2 and 3
#     need) holds by construction: it was written by a run that registered here,
#     exactly as a cwd inside our own worktree root is ours by construction;
#   · a FOREIGN pid namespace's numbers are not ours to interpret, so a ledger
#     stamped with one is declined outright rather than read optimistically;
#   · a LIVE run's ledger names live work, never orphans — its tree is protected
#     instead, the same treatment key 3 gives a live run's marker;
#   · a live pid whose start time DIFFERS from the recorded one is a recycled
#     number, not a survivor. Left alone, reported, never signalled.
#
# A ledger with nothing alive left in it is deleted: it can no longer be evidence of
# anything, and pruning it is the same registry bookkeeping monitor.sh already does
# for a run file whose pid is gone. That is also the only thing this function writes.
CHIEF_LEDGER_MATCH_INFO=""   # "<pid><TAB><run id><TAB><recorded epoch>" per MATCH
CHIEF_LEDGER_REUSE_INFO=""   # "<pid><TAB><run id><TAB><recorded start><TAB><start now>"

chief_ledger_scan() {   # $1 = run id prefix ('' = every run in this registry)
  local want="${1:-}" runs f rid rec pid st cmd now live
  CHIEF_LEDGER_MATCH_INFO=""; CHIEF_LEDGER_REUSE_INFO=""
  chief_ledger_available || return 0
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  for f in "$runs"/*.ledger; do
    [ -e "$f" ] || continue
    rid="$(chief_ledger_field "$f" runid)"
    case "$rid" in "$want"*) ;; *) continue ;; esac
    [ -n "${CHIEF_RUN_ID:-}" ] && [ "$rid" = "$CHIEF_RUN_ID" ] && continue
    chief_ns_foreign "$(chief_ledger_field "$f" ns)" && continue
    if chief_run_id_live "$rid"; then
      _chief_protect_tree "$(chief_run_id_pid "$rid")"
      continue
    fi
    rec="$(chief_ledger_field "$f" recorded)"
    live=""
    while IFS=$'\t' read -r pid st cmd; do
      case "$pid" in ''|*[!0-9]*) continue ;; esac       # a header line, or a stray
      [ -n "$st" ] || continue
      chief_pid_alive "$pid" || continue
      live=1
      now="$(chief_ledger_starttime "$pid")"
      if [ "$now" != "$st" ]; then                       # a recycled number, not a survivor
        CHIEF_LEDGER_REUSE_INFO="$CHIEF_LEDGER_REUSE_INFO$pid	$rid	$st	${now:-unreadable}
"
        continue
      fi
      CHIEF_LEDGER_MATCH_INFO="$CHIEF_LEDGER_MATCH_INFO$pid	$rid	${rec:-?}
"
      _chief_cand_add "$pid" "[ledger] recorded in run $rid's tree · start time matched" "$rid" ""
    done < "$f"
    [ -n "$live" ] || rm -f "$f" 2>/dev/null || true
  done
  return 0
}

# The evidence line for a pid this key found: WHEN the run recorded it, and that the
# number is still the same process. Empty for every pid the ledger did not match, so
# a caller can tell the two kinds of finding apart rather than guessing from the tag.
chief_ledger_evidence() {   # $1 = pid
  local pid="${1:-}" rid rec when
  [ -n "$pid" ] || return 0
  IFS=$'\t' read -r rid rec <<EOF
$(printf '%s\n' "$CHIEF_LEDGER_MATCH_INFO" | awk -F'\t' -v q="$pid" '$1==q {print $2 "\t" $3; exit}')
EOF
  [ -n "${rid:-}" ] || return 0
  # WHEN it was recorded, in a form a person can compare against an incident report.
  # BSD `date -r` and GNU `date -d @` in that order, degrading to the raw epoch rather
  # than to nothing — the recorded time is the operator's only handle on how stale a
  # finding is, and a missing one must not read as "just now".
  case "${rec:-}" in
    ''|*[!0-9]*) when="at an unrecorded time" ;;
    *) when="at $(date -r "$rec" '+%Y-%m-%d %H:%M:%S' 2>/dev/null \
                  || date -d "@$rec" '+%Y-%m-%d %H:%M:%S' 2>/dev/null \
                  || printf 'epoch %s' "$rec")" ;;
  esac
  printf 'run %s recorded this pid in its own process tree %s, and its start time still matches, so it is the same process; that run'"'"'s driver (pid %s) is gone' \
    "$rid" "$when" "$(chief_run_id_pid "$rid")"
}

# The pid-reuse half of "left alone", kept apart from the unresolvable-run half
# because the two mean opposite things to an operator: unresolvable says the sweep is
# pointed at the wrong prefix, this says the sweep is pointed at the right one and
# correctly declined a number that has been handed to somebody else since.
chief_report_ledger_reuse() {
  local pid rid was now
  [ -n "$CHIEF_LEDGER_REUSE_INFO" ] || return 0
  echo "  ↷ left alone — ledger entries whose pid is alive but is NOT the process that was" \
       "recorded (the number was reused). A reaped pid here would be somebody else's work:" >&2
  printf '%s\n' "$CHIEF_LEDGER_REUSE_INFO" | while IFS=$'\t' read -r pid rid was now; do
    [ -n "$pid" ] || continue
    # Matched by an EARNED key anyway (its cwd is in our worktree root, or it is a
    # descendant of something that was): it is not being left alone at all.
    case " $CHIEF_ORPHANS " in *" $pid "*) continue ;; esac
    printf '       · pid %-7s PID REUSED · LEFT ALONE · run %s\n' "$pid" "$rid" >&2
    printf '         ↳ recorded as starting %s; the live pid %s started %s\n' "$was" "$pid" "$now" >&2
    printf '         %s\n' "$(chief_pid_cmd "$pid")" >&2
  done
  return 0
}

# ── A HOST-WIDE SWEEP OUT OF A FOREIGN REGISTRY IS AN INCIDENT ────────────────
#
# The two halves of this sweep have different reach, and that asymmetry is the whole
# defect. Process discovery is HOST-WIDE by construction — `pgrep -u <uid> -f
# --chief-run=` is every chief process this user owns, on the whole box, whichever
# prefix asked. The registry those processes are judged against is NOT: it is
# whatever $CHIEF_RUNS the caller happens to be pointed at. Point the second
# somewhere private and the first still sees everything, so a sweep ends up ruling on
# runs its registry was never going to know about.
#
# The check above (chief_run_id_resolvable) makes that non-FATAL — an unresolvable
# run is reported and left alone rather than killed. This is the structural half: the
# combination is refused BEFORE any of it runs, so it cannot be reintroduced by a
# caller that believes a temp $CHIEF_PREFIX makes it hermetic. It does not. It makes
# it hermetic in STATE and host-wide in PROCESSES, which is exactly the shape that
# killed three live runs on 2026-08-17 — from `test/reapscope.sh` and
# `test/reapenv.sh`, whose hermetic prefixes read as a promise they could not keep.
#
# A SCOPED sweep is always allowed, from any registry. `--chief-run=<repo>-<cksum>-`
# cannot match a run the caller did not mint, so the reach of the two halves agrees
# again and there is nothing to refuse. That is what the test suite uses, and it is
# also the driver's own startup call.

# This host's registry, resolved as an unconfigured chief on this box would resolve
# it — i.e. ignoring the overrides that are the very thing being tested for.
chief_reap_default_runs() { ( unset CHIEF_RUNS CHIEF_PREFIX; chief_runs_dir ) ; }

# The guard itself. Refuses (1, with a diagnosis on stderr) only the one combination:
# an EMPTY run-id prefix — "every chief run on the host" — read against a registry
# that is not this host's.
chief_reap_scope_guard() {   # $1 = argv marker
  local marker="${1:-}" now def cnow cdef
  [ -n "$marker" ] || return 0                            # cwd-only: bounded by our own prefix
  [ -z "${marker#"$CHIEF_RUN_MARKER"}" ] || return 0       # scoped to a run-id prefix
  now="$(chief_runs_dir)"; def="$(chief_reap_default_runs)"
  [ "${now%/}" = "${def%/}" ] && return 0                 # our own registry: nothing to refuse
  cnow="$(chief_reap_canon "$now")"; cdef="$(chief_reap_canon "$def")"
  [ -n "$cnow" ] && [ "$cnow" = "$cdef" ] && return 0      # the same dir by another name
  {
    echo "chief reap: REFUSING a host-wide sweep from a registry that is not this host's."
    echo "  Process discovery would cover every --chief-run= process this user owns,"
    echo "  but the registry they would be judged against is"
    echo "      $(chief_runs_dir)"
    echo "  and this host's own is"
    echo "      $(chief_reap_default_runs)"
    echo "  A run that registered in the second is invisible in the first, and its"
    echo "  absence there is not evidence it is dead. Either scope the sweep to the"
    echo "  runs you mean (chief reap --scope <repo>-<cksum>-), or unset \$CHIEF_PREFIX"
    echo "  / \$CHIEF_RUNS and sweep the registry those runs actually wrote to."
  } >&2
  return 1
}

# chief_find_orphans SCOPE_DIR [MARKER] — sets CHIEF_ORPHANS + CHIEF_ORPHAN_INFO.
#   SCOPE_DIR  a worktree root: one repo's ($WT_ROOT) or the host's (all repos).
#   MARKER     the argv marker to match, e.g. "--chief-run=chief-1234-" for one
#              repo's runs, or "--chief-run=" for every chief run on the host.
chief_find_orphans() {
  local scope="${1:-}" marker="${2:-}" line pid rest p q tag keep="" info="" spared="" sinfo=""
  local prid="" phint=""
  CHIEF_ORPHANS=""; CHIEF_ORPHAN_INFO=""; _chief_cand=" "
  CHIEF_UNRESOLVED=""; CHIEF_UNRESOLVED_INFO=""; _chief_unres=" "

  # Before anything is even LOOKED at: a host-wide argv scan judged against somebody
  # else's registry is refused outright, not softened.
  chief_reap_scope_guard "$marker" || return 2

  # Views FIRST, and not only to report them: the result is what keeps a live
  # `chief monitor` out of the agent-work candidate list below (see _chief_cand_add).
  # Registry-independent and unscoped — see "the other orphan" above.
  chief_find_orphan_viewers

  chief_protected_pids                     # snapshot 1 — before the scan

  if [ -n "$scope" ]; then
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      pid="${line%% *}"; rest="${line#* }"
      _chief_cand_add "$pid" "[cwd]  working in $(chief_run_label "$rest")" \
                             "$(chief_pid_tag "$pid")" "$rest"
    done <<EOF
$(chief_pids_cwd_under "$scope")
EOF
  fi
  if [ -n "$marker" ]; then
    for p in $(chief_pids_tagged "$marker"); do
      tag="$(chief_pid_tag "$p")"
      # The registry we are about to consult has to be the one this run belongs to.
      # When it is not, the run file we will fail to find proves nothing — see "can
      # this sweep even see the registry the run belongs to".
      if ! chief_run_id_resolvable "$tag"; then
        _chief_unresolved_add "$p" "$tag"
        continue
      fi
      _chief_cand_add "$p" "[argv] chief engine process · run $tag" "$tag" ""
    done
    # Key 3 — the same run id, inherited through the environment. Reaches the process
    # that escaped BOTH of the others: chdir'd out of the worktree AND wearing a
    # boring argv (a server in a temp dir, a bare `yes`). A union with the two above:
    # _chief_cand_add keeps the first reason recorded, so a process the cwd or argv
    # key already found is unaffected.
    #
    # The three gates are here and nowhere else — see "the inherited marker's blast
    # radius". A `continue` here removes nothing: a pid the cwd or argv key already
    # recorded keeps its candidacy and its reason.
    while IFS= read -r line; do
      [ -n "$line" ] || continue
      pid="${line%% *}"; rest="${line#* }"
      chief_run_id_wellformed "$rest" || continue      # (a) names no run chief minted
      if chief_run_id_live "$rest"; then               # (b) a stale marker cannot kill
        _chief_protect_tree "$(chief_run_id_pid "$rest")"
        continue
      fi
      if ! chief_run_id_resolvable "$rest"; then        # a registry we cannot read
        _chief_unresolved_add "$pid" "$rest"
        continue
      fi
      chief_is_interactive_shell "$pid" && continue    # (c) somebody's terminal
      _chief_cand_add "$pid" "[env]  inherited run marker · run $rest" "$rest" ""
    done <<EOF
$(chief_pids_env_marked "${marker#"$CHIEF_RUN_MARKER"}")
EOF
    # Key 4 — what a live run RECORDED about its own tree, before that tree lost its
    # driver and every edge back to chief with it. Scoped by the same run-id prefix
    # the two keys above use, and a union with all three: _chief_cand_add keeps the
    # first reason recorded, so a pid the cwd, argv or env key already found is
    # unaffected. Runs BEFORE the descendant walk below, so a child spawned since the
    # last snapshot is still collected as [tree].
    chief_ledger_scan "${marker#"$CHIEF_RUN_MARKER"}"
  fi
  # Whatever the agent spawned that then wandered off the worktree (a build in a
  # temp dir, a server in /). Parentage is the only relation that reaches those.
  for p in $_chief_cand; do
    chief_scan_descendants "$p"
    # A child is being reaped for its PARENT's reasons, so it is reported under the
    # parent's run and repo — a bare "child of pid N" would name work nobody can place.
    IFS=$'\t' read -r prid phint <<EOF
$(printf '%s\n' "$CHIEF_ORPHAN_INFO" | awk -F'\t' -v q="$p" '$1==q {print $3 "\t" $4; exit}')
EOF
    for q in $CHIEF_DESCENDANTS; do
      _chief_cand_add "$q" "[tree] child of pid $p" "$prid" "$phint"
    done
  done

  chief_protected_pids                     # snapshot 2 — after the scan

  # A candidate must be unprotected in BOTH snapshots and still alive to be reaped.
  for p in $_chief_cand; do
    case "$CHIEF_PROTECTED" in *" $p "*) continue ;; esac
    chief_pid_alive "$p" || continue
    keep="$keep $p"
    info="$info$(printf '%s\n' "$CHIEF_ORPHAN_INFO" | awk -F'\t' -v q="$p" '$1==q {print; exit}')
"
  done
  # shellcheck disable=SC2086
  set -- $keep
  CHIEF_ORPHANS="$*"
  CHIEF_ORPHAN_INFO="$info"

  # The declined list, minus anything that ended up a candidate on an EARNED key
  # anyway (a cwd match inside our own worktree root, or a descendant of one) — those
  # are resolvable by construction and are not being left alone at all.
  for p in $_chief_unres; do
    case " $CHIEF_ORPHANS " in *" $p "*) continue ;; esac
    chief_pid_alive "$p" || continue
    spared="$spared $p"
    sinfo="$sinfo$(printf '%s\n' "$CHIEF_UNRESOLVED_INFO" | awk -F'\t' -v q="$p" '$1==q {print; exit}')
"
  done
  # shellcheck disable=SC2086
  set -- $spared
  CHIEF_UNRESOLVED="$*"
  CHIEF_UNRESOLVED_INFO="$sinfo"
  return 0
}

# ── the reap itself ──────────────────────────────────────────────────────────

# Escalating, bounded and LOUD: a silent `kill -9` sweep is indistinguishable from
# a crash to whoever is watching, so every pid is named with what it was and why it
# was reaped before a signal is sent.  Returns 1 if anything outlived KILL.
chief_reap_pids() {    # $1 = pids  $2 = label  [$3 = grace seconds]
  local pids="${1:-}" label="${2:-orphaned chief processes}" grace="${3:-${CHIEF_REAP_GRACE:-5}}"
  local p left waited=0
  [ -n "$pids" ] || return 0
  case "$grace" in ''|*[!0-9]*) grace=5 ;; esac
  echo "  ⏹ reaping $label (TERM):$pids" >&2
  for p in $pids; do kill -TERM "$p" 2>/dev/null || true; done
  while :; do
    left=""
    for p in $pids; do chief_pid_alive "$p" && left="$left $p"; done
    [ -n "$left" ] || { echo "  ⏹ reaped $label — every process exited on TERM" >&2; return 0; }
    [ "$waited" -ge "$grace" ] && break
    sleep 1; waited=$(( waited + 1 ))
  done
  echo "  ⏹ hard-killing survivors after the ${grace}s grace (KILL):$left" >&2
  for p in $left; do kill -9 "$p" 2>/dev/null || true; done
  sleep 1
  left=""
  for p in $pids; do chief_pid_alive "$p" && left="$left $p"; done
  if [ -n "$left" ]; then
    echo "  !! these survived TERM and KILL:$left — reap by hand (kill -9$left)" >&2
    return 1
  fi
  echo "  ⏹ reaped $label — every process is gone" >&2
  return 0
}

# The shared report: what was found, WHICH KEY matched it, WHOSE run it is, and on
# what evidence it was called dead — printed in full BEFORE any signal is sent. The
# key tag is not decoration: [env] is the one match that rests on inheritance alone
# rather than on chief's own directory or its own argv, so an operator reading a dry
# run can tell at a glance which findings to look twice at. The two lines under it
# are what make a reap accountable — see "whose work was that" above.
chief_report_orphans() {   # $1 = headline
  local pid why rid hint ev
  echo "$1" >&2
  echo "       keys: [cwd] cwd inside a chief worktree · [argv] --chief-run= marker" \
       "· [env] inherited \$CHIEF_RUN_ID · [ledger] recorded in its run's tree while that run was live" \
       "· [tree] descendant of a match" >&2
  printf '%s\n' "$CHIEF_ORPHAN_INFO" | while IFS=$'\t' read -r pid why rid hint; do
    [ -n "$pid" ] || continue
    [ "$rid" = "-" ] && rid=""
    [ "$hint" = "-" ] && hint=""
    printf '       · pid %-7s %s\n' "$pid" "$why" >&2
    printf '         ↳ %s\n' "$(chief_reap_origin "$rid" "$hint")" >&2
    # A [ledger] finding rests on a RECORD, not on a read of the process — so it
    # cites the record. Keyed off the reason the candidate was added rather than off
    # "is this pid in the ledger", or a pid the cwd key found and the ledger also
    # happens to hold would be reported under evidence its tag does not name.
    case "$why" in
      '"'"'[ledger]'"'"'*) ev="$(chief_ledger_evidence "$pid")" ;;
      *)          ev="" ;;
    esac
    printf '         ↳ ORPHAN — %s\n' "${ev:-$(chief_reap_evidence "$rid")}" >&2
    printf '         %s\n' "$(chief_pid_cmd "$pid")" >&2
  done
  return 0
}

# The VIEW report, kept separate from the one above on purpose. What an operator
# needs from these two lists is different: an agent-work line is a decision (that is
# a run's worth of work, and here is the evidence it is dead), a viewer line is
# housekeeping (nothing is lost). Merging them would make the expensive case read
# like the free one.
chief_report_viewers() {   # $1 = headline
  local pid ppid up cmd
  echo "$1" >&2
  echo "       key: [view] chief's own \"$CHIEF_VIEW_MARKER\" argv, re-parented to PID 1" >&2
  printf '%s\n' "$CHIEF_VIEWER_INFO" | while IFS=$'\t' read -r pid ppid up cmd; do
    [ -n "$pid" ] || continue
    printf '       · pid %-7s [view] chief monitor watcher · ppid %s · up %s\n' \
      "$pid" "${ppid:-?}" "${up:--}" >&2
    printf '         ↳ ORPHAN VIEW — the terminal that asked for it is gone, so it renders\n' >&2
    printf '           nowhere; it holds no run, no worktree and no quota. Nothing is lost by ending it\n' >&2
    printf '         %s\n' "$cmd" >&2
  done
  return 0
}

# The other half of the report: what the sweep found, recognised as chief work, and
# DECLINED to touch. An operator has to be able to tell a clean sweep ("nothing here")
# from a blind one ("plenty here, none of it mine to judge") — the second means the
# sweep is pointed at the wrong prefix, which is the failure this exists to stop.
chief_report_unresolved() {
  local pid rid
  [ -n "$CHIEF_UNRESOLVED" ] || return 0
  echo "  ↷ left alone — chief processes whose run this install cannot resolve." \
       "Their run files are not in ${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}, and that" \
       "is evidence the sweep is looking elsewhere, NOT that the run is dead:" >&2
  printf '%s\n' "$CHIEF_UNRESOLVED_INFO" | while IFS=$'\t' read -r pid rid; do
    [ -n "$pid" ] || continue
    printf '       · pid %-7s unresolvable · LEFT ALONE · run %s\n' "$pid" "$rid" >&2
    printf '         ↳ no run file in %s, no repo in %s, no worktree under %s —\n' \
      "$(chief_runs_dir)" "$(chief_repos_dir)" "$CHIEF_WT_ROOT_ALL" >&2
    printf '           this install cannot account for that run, which is not the same as it being dead\n' >&2
    printf '         %s\n' "$(chief_pid_cmd "$pid")" >&2
  done
  return 0
}

# chief_reap_orphans SCOPE MARKER LABEL [GRACE] — find, report, reap. The one call
# driver.sh makes at startup; also the body of `chief reap`.
chief_reap_orphans() {
  local scope="${1:-}" marker="${2:-}" label="${3:-a previous run}" grace="${4:-${CHIEF_REAP_GRACE:-5}}"
  chief_find_orphans "$scope" "$marker"
  chief_report_unresolved
  chief_report_ledger_reuse
  [ -n "$CHIEF_ORPHANS" ] || return 0
  chief_report_orphans "  ⚠ orphaned chief processes from $label — still running with no live registered run. About to reap each of these:"
  chief_reap_pids "$CHIEF_ORPHANS" "$label" "$grace"
}

# ── the registry's INVERSE: live drivers that no run file knows about ────────
#
# monitor.sh has always pruned a run file whose pid is dead. The opposite failure —
# a LIVE driver with NO run file — had no check at all, and it is the one that
# actually hurt: `chief ps` reported "no active runs" while an agent was mid-turn,
# spending quota nothing was watching. It happens whenever the record is removed
# before the tree is (the teardown inversion US-1 fixed), whenever a run file is
# deleted by hand, and whenever the registry dir is lost under a driver.
#
# The same two markers that find an orphan identify a driver, plus one more fact:
# the run id ENDS in the pid of the driver that minted it. That is what separates
# the driver from the processes sharing its marker — its own `run_worker` subshells
# are forks, so they carry the driver's argv verbatim, and every `agent.sh` frame is
# stamped with the same id. Only one marked process has a pid equal to the id's last
# field, and that one IS the driver.

chief_driver_pids() {   # [MARKER] -> "<pid> <runid>" per LIVE driver of this user
  local marker="${1:-$CHIEF_RUN_MARKER}" p tag
  for p in $(chief_pids_tagged "$marker"); do
    tag="$(chief_pid_tag "$p")"
    [ -n "$tag" ] || continue
    [ "${tag##*-}" = "$p" ] || continue      # a worker subshell / agent frame, not the driver
    chief_pid_alive "$p" || continue
    printf '%s %s\n' "$p" "$tag"
  done
  return 0
}

# <repo>-<cksum>-<epoch>-<pid>: the cksum is of the repo's ABSOLUTE path — the same
# key $WT_ROOT is built from — so a known repo path that hashes to it IS that repo.
chief_run_id_cksum() { # $1 = run id -> the repo-path checksum ('' if malformed)
  local k="${1:-}"
  k="${k%-*}"                                # strip <pid>
  k="${k%-*}"                                # strip <epoch>
  printf '%s' "${k##*-}"
}

# Resolve a run id back to the repo it is driving, through THIS prefix's known-repos
# registry (bin/chief appends to it on every init/run). Going through the registry is
# also what keeps the report scoped to this install: a driver belonging to another
# $CHIEF_PREFIX — a hermetic test's, or a test's view of the developer's own real run
# — hashes to a repo this registry has never heard of, and is left alone.
chief_repo_for_run() { # $1 = run id -> repo root ('' when not a repo of this prefix)
  local want line repos
  want="$(chief_run_id_cksum "${1:-}")"
  case "$want" in ''|*[!0-9]*) return 0 ;; esac
  repos="${CHIEF_REPOS:-$CHIEF_PREFIX_DEFAULT/repos}"
  [ -f "$repos" ] || return 0
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if [ "$(printf '%s' "$line" | cksum | cut -d' ' -f1)" = "$want" ]; then
      printf '%s' "$line"; return 0
    fi
  done < "$repos"
  return 0
}

# The run file naming this pid, if the registry has one. Matched on the pid= FIELD
# rather than the filename, so a registry entry copied/renamed still counts as
# registration — under-reporting a live driver is the bug being fixed here.
chief_run_file_for_pid() { # $1 = pid -> the <pid>.run path ('' when unregistered)
  local pid="${1:-}" runs f
  case "$pid" in ''|*[!0-9]*) return 0 ;; esac
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  for f in "$runs"/*.run; do
    [ -e "$f" ] || continue
    # A foreign namespace's pid 42 is not our pid 42. Counting it as registration
    # would hide a genuinely unregistered local driver behind a numeric coincidence.
    chief_ns_foreign "$(chief_run_file_ns "$f")" && continue
    [ "$(sed -n 's/^pid=//p' "$f" 2>/dev/null | head -1)" = "$pid" ] && { printf '%s' "$f"; return 0; }
  done
  return 0
}

# What a driver is actually working on, straight from its repo's scheduler state —
# the answer to "what do I lose if I kill this pid", which is the whole reason an
# operator needs more than a bare "something is wrong".
chief_driver_inflight() {  # $1 = repo root -> "<name> <state>" pairs, space-joined
  local repo="${1:-}" sd f n st out=""
  [ -n "$repo" ] || return 0
  sd="$repo/$(chief_state_rel "$repo")/parallel"
  for f in "$sd"/*.state; do
    [ -e "$f" ] || continue
    n="$(basename "$f" .state)"
    st="$(head -1 "$f" 2>/dev/null)"
    out="$out $n ${st:-unknown}"
  done
  printf '%s' "${out# }"
}

# How this repo's driver.lock relates to a pid — the single-driver invariant as the
# FILESYSTEM sees it, next to what the process table says.
chief_driver_lock_state() { # $1 = repo root  $2 = pid -> held|stale|other|foreign|missing
  local repo="${1:-}" pid="${2:-}" lock lp
  [ -n "$repo" ] || { printf 'missing'; return 0; }
  lock="$repo/$(chief_state_rel "$repo")/driver.lock"
  lp="$(cat "$lock/pid" 2>/dev/null || echo)"
  if   [ -z "$lp" ];        then printf 'missing'
  elif chief_ns_foreign "$(chief_lock_ns "$lock")"; then
    # Taken in another PID namespace (a container sharing this repo). "stale" would be
    # a guess, and the one that ends with two drivers on one repo.
    printf 'foreign:%s' "$lp"
  elif [ "$lp" = "$pid" ];  then printf 'held'
  elif chief_pid_alive "$lp"; then printf 'other:%s' "$lp"
  else printf 'stale:%s' "$lp"; fi
  return 0
}

# chief_find_unregistered_drivers [MARKER] — every LIVE driver with no run file.
#   CHIEF_UNREG       space-separated pids
#   CHIEF_UNREG_INFO  one TAB-separated record per pid:
#                     pid \t runid \t repo \t lockstate \t "<name> <state> …"
CHIEF_UNREG=""
CHIEF_UNREG_INFO=""
chief_find_unregistered_drivers() {
  local marker="${1:-$CHIEF_RUN_MARKER}" pid tag repo lock work pids=""
  CHIEF_UNREG=""; CHIEF_UNREG_INFO=""
  while read -r pid tag; do
    [ -n "$pid" ] || continue
    [ -n "$(chief_run_file_for_pid "$pid")" ] && continue      # registered — nothing to report
    repo="$(chief_repo_for_run "$tag")"
    [ -n "$repo" ] || continue                                 # not a repo of this prefix
    lock="$(chief_driver_lock_state "$repo" "$pid")"
    work="$(chief_driver_inflight "$repo")"
    pids="$pids $pid"
    CHIEF_UNREG_INFO="$CHIEF_UNREG_INFO$pid	$tag	$repo	$lock	$work
"
  done <<EOF
$(chief_driver_pids "$marker")
EOF
  # shellcheck disable=SC2086
  set -- $pids
  CHIEF_UNREG="$*"
  return 0
}

# ── the DISK PASS: artifacts of runs that already ended ──────────────────────
#
# US-1 (engine/sweep.sh) closed the future: a worktree chief removes takes its build
# directories with it. This is the DEBT already on the fleet — two empty worktrees
# plus a 1.4 GB one were found sitting behind finished runs in a single repo, and
# nothing was ever going to come back for them, because the only code path that
# sweeps is a run on that same tasklist.
#
# The whole design question is "may I delete this", and the answer is the SAME
# liveness rule the process reaper above applies, not a second one invented here:
#   · something is running with its cwd inside the worktree (key 1 of the process
#     sweep — the driver puts every agent there), or
#   · a live run exists for that worktree's REPO. Not for the tasklist: with `-p N`
#     one driver moves between tasklists, and a worktree it is not standing in right
#     now is one it will be standing in shortly.
# Repo, not tasklist, is also all the run id can tell us — `<repo>-<cksum>-<epoch>-<pid>`
# carries the repo's path cksum, which is exactly the key `<repo>-<cksum>/` in the
# worktree root is built from.
#
# Liveness alone is not enough, which is why sweep.sh's disk pass demands an AGE
# floor too: a run whose registry entry is a moment from being written reads as dead
# for that moment. See chief_sweep_disk.

# Every repo cksum with a live run behind it, as " ck ck ck " for a substring test.
# Computed ONCE per reap — the registry scan and the process-table scan are the
# expensive halves, and the answer does not change per worktree.
chief_reap_live_cksums() {
  local runs f rid ck pid out=" "
  runs="${CHIEF_RUNS:-$CHIEF_PREFIX_DEFAULT/runs}"
  for f in "$runs"/*.run; do
    [ -e "$f" ] || continue
    rid="$(sed -n 's/^runid=//p' "$f" 2>/dev/null | head -1)"
    [ -n "$rid" ] || continue
    chief_run_id_live "$rid" || continue
    ck="$(chief_run_id_cksum "$rid")"
    case "$ck" in ''|*[!0-9]*) continue ;; esac
    case "$out" in *" $ck "*) ;; *) out="$out$ck " ;; esac
  done
  # A live driver that lost — or has not yet written — its run file still carries the
  # marker on argv. This is the same "unregistered but alive" case the protected set
  # spares, and here it is the difference between a bookkeeping gap and a deleted build.
  for pid in $(chief_pids_tagged "$CHIEF_RUN_MARKER"); do
    chief_pid_alive "$pid" || continue
    rid="$(chief_pid_tag "$pid")"
    ck="$(chief_run_id_cksum "$rid")"
    case "$ck" in ''|*[!0-9]*) continue ;; esac
    case "$out" in *" $ck "*) ;; *) out="$out$ck " ;; esac
  done
  printf '%s' "$out"
}

CHIEF_REAP_LIVE_CKSUMS=" "
chief_reap_wt_live() {   # $1 = worktree path -> 0 when a run is still behind it
  local wt="${1:-}" ck
  [ -n "$wt" ] || return 0                       # unanswerable reads as live
  [ -n "$(chief_pids_cwd_under "$wt")" ] && return 0
  ck="${wt%/*}"; ck="${ck##*/}"; ck="${ck##*-}"   # <repo>-<cksum>/<tasklist> -> <cksum>
  case "$ck" in ''|*[!0-9]*) return 0 ;; esac     # not a name chief made: leave it alone
  case "$CHIEF_REAP_LIVE_CKSUMS" in *" $ck "*) return 0 ;; esac
  return 1
}

chief_reap_disk() {      # $1 = dry (0|1)  $2 = min idle seconds  $3 = scope prefix
  local dry="${1:-0}" age="${2:-}" scope="${3:-}" d=""
  [ "$dry" = 1 ] && d="-n"
  # The SAME refusal the process half is bound by, and for a sharper reason: a
  # host-wide pass judged against a registry that is not this host's reads every
  # healthy run as dead, and here that ends in an rm -rf rather than a report.
  chief_reap_scope_guard "$CHIEF_RUN_MARKER$scope" || return 2
  CHIEF_REAP_LIVE_CKSUMS="$(chief_reap_live_cksums)"
  chief_sweep_disk "$CHIEF_WT_ROOT_ALL" "${age:-${CHIEF_SWEEP_MIN_AGE:-3600}}" \
                   "$d" chief_reap_wt_live "$scope"
}

# ── CLI: `chief reap` ────────────────────────────────────────────────────────

chief_reap_usage() {
  cat <<EOF
chief reap [-n|--dry-run] [--grace N] [--scope RUN-ID-PREFIX]
           [--no-disk | --disk-only] [--disk-age SECONDS]

Sweep the host for ORPHANED chief work: driver/agent/tool processes still running
with no live, registered run behind them (a run killed with SIGKILL, a terminal
closed on an older engine, a crash) — and then the BYTES those runs left behind.

It also sweeps the OTHER kind of orphan: an abandoned \`chief monitor\` VIEW, a
watcher that outlived the terminal that asked for it and kept re-rendering into a
window that is gone. Views are found on their own key (chief's own \`monitor.sh
watch\` argv, re-parented to PID 1) and REPORTED SEPARATELY from agent work, because
ending a view costs a redraw and ending an agent tree costs a run's worth of work.
They belong to no run, so --scope does not narrow them and the registry is never
consulted for them; a watcher whose parent is still alive is never touched, by
either half. "no orphaned chief processes of any kind" therefore means both.

Every process is NAMED BEFORE IT IS SIGNALLED, with or without -n: the repo, the
tasklist, the run id it belongs to and the evidence that the run is dead. Processes
whose run this install cannot resolve are listed separately as LEFT ALONE — a block
there means the sweep is pointed at the wrong prefix, not that the host is dirty.
Then it stops what is left: TERM, then KILL after a grace period.

  -n, --dry-run   report what WOULD be reaped; signal nothing
      --grace N   seconds between TERM and KILL (default ${CHIEF_REAP_GRACE:-5})
  -s, --scope P   only consider runs whose id starts with P (e.g. "myrepo-1234-").
                  Without it the sweep is HOST-WIDE: every repo on this box, not
                  just the one you are standing in.

THE DISK PASS. After the processes, build directories (target/ · node_modules/ ·
.venv/ · build/) are reclaimed from worktrees under \$CHIEF_WT_ROOT_ALL with NO live
run behind them — the same liveness rule, so a running build is never collected out
from under itself, plus an idle-time floor so a run BETWEEN iterations is safe too.
Only inside the worktree: a shared CARGO_TARGET_DIR or a symlink out is refused with
the reason printed, never followed. With -n it reports bytes-by-path and deletes
nothing, exactly as the process half does.

      --no-disk       processes only
      --disk-only     bytes only; signal nothing
      --disk-age S    seconds a worktree must have been idle to be collectable
                      (default ${CHIEF_SWEEP_MIN_AGE:-3600}). CHIEF_SWEEP=0 turns the pass off.

Never touches a registered live run, a driver holding its repo's driver.lock,
a monitor view whose parent is still alive, another user's processes, or anything
outside $CHIEF_WT_ROOT_ALL.

A host-wide sweep is REFUSED when \$CHIEF_RUNS is not this host's own registry:
process discovery is host-wide either way, so judging other prefixes' runs against
a private registry can only read healthy runs as orphans. Scope it, or point
\$CHIEF_RUNS at the registry those runs wrote to.
EOF
}

chief_reap_main() {
  local dry=0 grace="${CHIEF_REAP_GRACE:-5}" scope="" n where rc=0
  local disk=1 procs=1 age="${CHIEF_SWEEP_MIN_AGE:-3600}"
  while [ "$#" -gt 0 ]; do
    case "$1" in
      -n|--dry-run) dry=1; shift ;;
      --grace)      grace="${2:-5}"; shift 2 ;;
      --grace=*)    grace="${1#*=}"; shift ;;
      -s|--scope)   scope="${2:-}"; shift 2 ;;
      --scope=*)    scope="${1#*=}"; shift ;;
      --no-disk)    disk=0; shift ;;
      --disk-only)  procs=0; shift ;;
      --disk-age)   age="${2:-}"; shift 2 ;;
      --disk-age=*) age="${1#*=}"; shift ;;
      -h|--help)    chief_reap_usage; return 0 ;;
      *)            echo "chief reap: unknown argument '$1' (see 'chief reap --help')" >&2; return 2 ;;
    esac
  done
  case "$age" in ''|*[!0-9]*) echo "chief reap: --disk-age wants whole seconds, got '$age'" >&2; return 2 ;; esac

  if [ "$procs" = 1 ]; then
    where="worktrees: $CHIEF_WT_ROOT_ALL"
    [ -n "$scope" ] && where="$where; runs matching '$scope'"
    where="$where; monitor views: host-wide"
    # The scope guard's refusal is fatal for the disk pass too: it means this sweep is
    # judging other prefixes' runs against a registry that never heard of them, and
    # that misreading deletes builds here rather than merely reporting them.
    chief_find_orphans "$CHIEF_WT_ROOT_ALL" "$CHIEF_RUN_MARKER$scope" || return $?
    chief_report_unresolved
    chief_report_ledger_reuse
    # The viewer half of "left alone": PPID 1 that this host cannot read as
    # re-parenting, so the view may be one somebody is watching.
    [ "${CHIEF_VIEWER_DECLINED:-0}" -gt 0 ] \
      && echo "  ↷ left alone — ${CHIEF_VIEWER_DECLINED} monitor view(s) whose parent is PID 1, which on" \
              "this host is '$(chief_pid1_comm)' rather than a system init. PID 1 can be the" \
              "parent that ASKED for the view (a container entrypoint shell), and from outside" \
              "the process that is indistinguishable from re-parenting — so they were not touched:" >&2
    if [ -z "$CHIEF_ORPHANS" ] && [ -z "$CHIEF_VIEWER_ORPHANS" ]; then
      # "of any kind" is load-bearing. This line used to be true of agent work only,
      # while nine abandoned views ran behind it — see "the other orphan" above.
      echo "chief reap: no orphaned chief processes of any kind — no agent work, no abandoned monitor views ($where)"
      # An empty env read is not evidence of an empty host — say which keys actually
      # ran IN ITS PLACE. Naming only cwd + argv here would be misleading on exactly
      # the host where it matters: the 2026-09-11 field escape (an unattended engine
      # left over from a dead run, 199% CPU, ignoring TERM) wore neither of them, and
      # what covers it is key 4. If key 4 is dark too, that is the case an operator
      # must not read as a clean host, so it is stated outright.
      if [ -z "$(chief_env_key_mode)" ]; then
        if chief_ledger_available; then
          echo "  (this platform will not show another process's environment, so the" \
            "inherited-\$CHIEF_RUN_ID key was inactive — cwd + argv + the descendant" \
            "ledger, key 4, recorded by each live run, carried this sweep)"
        else
          echo "  (this platform will not show another process's environment AND reports" \
            "no process start times, so the inherited-\$CHIEF_RUN_ID key AND the" \
            "descendant-ledger key were BOTH inactive — only cwd + argv carried this" \
            "sweep, and a descendant that left its worktree with a boring argv would not" \
            "have been found by any key)"
        fi
      fi
    fi
    if [ -n "$CHIEF_ORPHANS" ]; then
      # shellcheck disable=SC2086
      set -- $CHIEF_ORPHANS; n="$#"
      if [ "$dry" = 1 ]; then
        chief_report_orphans "chief reap: $n orphaned process(es) — chief work with no live, registered run. WOULD reap each of these:"
        echo "  (dry run — nothing was signalled; drop -n to reap)" >&2
      else
        chief_report_orphans "chief reap: $n orphaned process(es) — chief work with no live, registered run. About to reap each of these:"
        chief_reap_pids "$CHIEF_ORPHANS" "orphaned chief work" "$grace" || rc=$?
      fi
    fi
    # Reported and reaped SECOND and separately: the expensive list is the one an
    # operator must read, and this one must not dilute it.
    if [ -n "$CHIEF_VIEWER_ORPHANS" ]; then
      # shellcheck disable=SC2086
      set -- $CHIEF_VIEWER_ORPHANS; n="$#"
      if [ "$dry" = 1 ]; then
        chief_report_viewers "chief reap: $n orphaned monitor view(s) — \`chief monitor\` watchers whose terminal is gone. WOULD reap each of these:"
        echo "  (dry run — nothing was signalled; drop -n to reap)" >&2
      else
        chief_report_viewers "chief reap: $n orphaned monitor view(s) — \`chief monitor\` watchers whose terminal is gone. About to reap each of these:"
        chief_reap_pids "$CHIEF_VIEWER_ORPHANS" "orphaned monitor views" "$grace" || rc=$?
      fi
    fi
  fi

  # The disk pass runs LAST and unconditionally: a host with no orphaned processes is
  # exactly the host most likely to be carrying the artifacts of runs that ended
  # cleanly. It also runs AFTER the signalling, so a just-reaped orphan's worktree is
  # no longer holding a live cwd when liveness is asked.
  if [ "$disk" = 1 ] && ! chief_reap_disk "$dry" "$age" "$scope"; then
    [ "$rc" = 0 ] && rc=2
  fi
  return $rc
}

# Run only when executed, not when sourced by driver.sh.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  chief_reap_main "$@"
  exit $?
fi
