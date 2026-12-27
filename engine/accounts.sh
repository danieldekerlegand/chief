#!/usr/bin/env bash
# engine/accounts.sh — which of the accounts listed on this machine a run starts on.
#
# The list is the operator's own file, $CHIEF_PREFIX/accounts.list, and without it nothing here
# does anything. What is known of an account comes from chief's own event logs: a run says which
# env file it is on, and a limit says when chief meant to try again. NO CREDENTIAL IS READ: an
# account's env file is looked at to see that it is there, and only engine/agent.sh opens it.
# docs/reference/account-credentials.md
#
# Needs CHIEF_RUNS, CHIEF_PREFIX and engine/otlp.sh's CHIEF_SIGNALS_JQ.

# account_path FILE — the one way in which the path of that env file is written, to tell whether two are the same. ONLY to
# compare: a run keeps the path that it was given, because what is behind a link may be swapped while it goes on.
account_path() {
  local file="$1" to dir
  while [ -L "$file" ]; do to="$(readlink "$file")"; case "$to" in /*) file="$to" ;; *) file="$(dirname "$file")/$to" ;; esac; done
  dir="$(cd -P "$(dirname "$file")" 2>/dev/null && pwd)" || { printf '%s\n' "$1"; return 0; }
  printf '%s/%s\n' "$dir" "$(basename "$file")"
}

# account_pick PROVIDER [NAME] — with a NAME, the account of that name if it is listed, open or not. It sets ACCOUNT_PICK_LABEL and ACCOUNT_PICK_ENV, both empty when there is
# nothing to choose from, and says on stderr what it chose and why. 2 when the list cannot be used.
account_pick() {
  local list="${CHIEF_ACCOUNTS_FILE:-$CHIEF_PREFIX/accounts.list}" n=0 label provider path real rest="" names="" paths="" log now state
  local logs=()
  ACCOUNT_PICK_LABEL="" ACCOUNT_PICK_ENV=""
  if [ ! -f "$list" ] || [ ! -r "$list" ]; then
    [ -e "$list" ] || [ -L "$list" ] || [ -n "${CHIEF_ACCOUNTS_FILE:-}" ] || return 0
    echo "accounts: cannot read the list $list" >&2; return 2
  fi
  while read -r label provider path || [ -n "$label" ]; do
    n=$((n + 1)); label="${label%$'\r'}" path="${path%"${path##*[![:space:]]}"}" real=-
    case "$label" in ''|'#'*) continue ;; *[!A-Za-z0-9._-]*) echo "accounts: $list:$n: a name has only letters, digits, dots, dashes and underscores" >&2; return 2 ;; esac
    case "$provider" in claude|devin|opencode|amp|codex) ;; *) echo "accounts: $list:$n: want NAME PROVIDER ENV-FILE, and the provider is claude, devin, opencode, amp or codex" >&2; return 2 ;; esac
    [ "$provider" = "$1" ] || continue
    case "$path" in '~/'*) path="$HOME/${path#'~/'}" ;; esac
    case "$path" in
      -) ;;
      /*) [ -f "$path" ] && [ -r "$path" ] || { echo "accounts: $list:$n: no readable credential env file at $path" >&2; return 2; }; real="$(account_path "$path")" ;;
      *) echo "accounts: $list:$n: want the env file's whole path, or - for the login that is there anyway" >&2; return 2 ;;
    esac
    case " $names" in *" $label "*) echo "accounts: $list:$n: $label is there twice for $provider" >&2; return 2 ;; esac
    case $'\n'"$rest" in *$'\t'"$real"$'\n'*) echo "accounts: $list:$n: another line for $provider has the same env file, so it is the same account" >&2; return 2 ;; esac
    names="$names$label "; rest="$rest$label"$'\t'"$path"$'\t'"$real"$'\n'
  done < "$list"
  if [ -n "${2:-}" ]; then
    while IFS=$'\t' read -r label path _; do
      [ "$label" = "$2" ] || continue
      ACCOUNT_PICK_LABEL="$label"; [ "$path" = - ] || ACCOUNT_PICK_ENV="$path"
      echo "accounts: this run is on $label, as you asked" >&2
    done <<EOF
$rest
EOF
    [ -z "$names" ] || [ -n "$ACCOUNT_PICK_LABEL" ] || echo "accounts: $2 is not in the list for $1, so it is only a name and chooses no account" >&2
    return 0
  fi
  [ -n "$names" ] || return 0

  # Chief never waits more than six hours for a limit, so an older log has nothing to say.
  while IFS= read -r log; do if [ -r "$log" ]; then logs+=("$log"); elif [ -n "$log" ]; then echo "accounts: cannot read $log, so a limit that it holds is not known here" >&2; fi; done <<EOF
$(find "$CHIEF_RUNS/" -maxdepth 1 -name '*.events.jsonl' -mmin -365 2>/dev/null)
EOF
  # Each env file that a run in them was on, as it was written there and as it is compared.
  while IFS= read -r path; do [ -z "$path" ] || paths="$paths$path"$'\t'"$(account_path "$path")"$'\n'; done <<EOF
$([ -z "${logs[0]:-}" ] || { LC_ALL=C grep -h '"run.started"' "${logs[@]}" || true; } | jq -Rr 'fromjson? | objects | .run | objects | .account_env | strings' | sort -u)
EOF
  now="$(date +%s)"
  state="$({ [ -z "${logs[0]:-}" ] || LC_ALL=C awk 1 "${logs[@]}"; } | jq -Rnr --arg rest "$rest" --arg paths "$paths" --arg provider "$1" --argjson now "$now" "$CHIEF_SIGNALS_JQ"'
    # A turn is proof that its account was open when it passed a story, or cost something and did not end in what may be a limit.
    def worked($said; $n): $said[$n].event == "agent.turn" and (($n > 0 and $said[$n - 1].event == "story.passed")
      or ($said[$n + 1].event != "tasklist.suspected-limit" and ([$said[$n].usage | objects | .input_tokens, .output_tokens, .total_tokens, .cost_usd | numbers | select(. > 0)] | length > 0)));
    ($rest | split("\n") | map(select(. != "") | split("\t") | {label: .[0], env: .[1], real: .[2]})) as $accounts
    | ($paths | split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: .[1]}) | from_entries) as $real
    | [inputs | select(test("[^ \t\r]"))] as $lines | ($lines | known) as $read
    | [ $read | map(select(.runId | type == "string")) | group_by(.runId)[] | sort_by(.ts) | .[0].ts as $began
        # An account is its env file, whatever name it had. A preset had a key of its own, so it says nothing.
        | ([.[] | select(.event == "run.started") | .run | objects][0]) as $on
        | select($on.provider == $provider and $on.preset == null) | ($on.account_env // "-") as $env
        # As it was written first: what is behind a link may have been swapped since.
        | ([$accounts[] | select(.env == $env) | .real][0] // $real[$env] // $env) as $env
        | map(select(.name != null)) | group_by(.name)[] | . as $said | to_entries[] | .key as $n | .value
        # A turn that worked says that the account was open when its run began, whatever had been before.
        | if worked($said; $n) then {env: $env, open: $began} else empty end,
        (if .event == "tasklist.rate-limit-wait" or .event == "tasklist.rate-limited" then .limit.retry_at?
           elif .refusal == "exhausted" or .refusal == "credential" then 0 else empty end) as $until
        | {env: $env, ts, until: ($until // 0),
           # The same tasklist went on after it, so whatever it was is over, and so is what came before it.
           over: any(range($n + 1; $said | length); worked($said; .))} ] as $hits
    | [ $accounts[] | . as $a | [$hits[] | select(.env == $a.real)] as $mine
        | ([$mine[] | .open // (select(.over) | .ts)] | max // -1) as $since
        # A refusal has no time of its own: it stands for as long as chief would wait for a limit.
        | [$mine[] | select(.ts and .ts > $since) | if .until > 0 then .until else select(.ts > $now - 21600) | infinite end | select(. > $now)] as $shut
        | $a + {until: ($shut | max // 0)} ]
    | (map(select(.until == 0))[0] // min_by(.until)) as $first
    | def why: if . == infinite then "was refused, and nothing says until when" else "is at its usage limit until about \(strflocaltime("%a %H:%M"))" end;
      "\($first.label)\t\($first.env)",
      (($lines | length) - ($read | length) | if . > 0 then "lines of the event logs that could not be read: \(.); a limit that they hold is not known here" else empty end),
      (.[] | select(.until > 0) | "\(.label) \(.until | why)"),
      (if $first.until == 0 then empty else "every account that is listed for \($provider) is shut; " + (if $first.until == infinite then "\($first.label) is tried again, as nothing says which opens first"
        else "\($first.label) is the first to open, so the run starts there and waits" end) end)
  ')" || { echo "accounts: could not read the event logs in $CHIEF_RUNS" >&2; return 2; }
  IFS=$'\t' read -r ACCOUNT_PICK_LABEL ACCOUNT_PICK_ENV <<EOF
$state
EOF
  [ "$ACCOUNT_PICK_ENV" != - ] || ACCOUNT_PICK_ENV=""
  printf '%s\n' "$state" | sed '1d; s/^/accounts: /' >&2
  echo "accounts: this run is on $ACCOUNT_PICK_LABEL" >&2
}
