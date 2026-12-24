#!/usr/bin/env bash
# test/console-credential.sh — the gauntlet runner's Console credential goes to the SDK's
# process and nowhere else. The SDK is a stub, and `security` a fake Keychain.
#
#   PART A  a Keychain key: the SDK gets it, the shell never does, no file holds it, even
#           when the SDK and the agent both repeat it.
#   PART B  a Console sign-in: only its directory is passed.
#   PART C  --check names the source, not the secret, and refuses a shell that carries a key.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "CONSOLE-CREDENTIAL FAIL: $*" >&2; exit 1; }
export PYTHONDONTWRITEBYTECODE=1 STUB="$WORK/stub.json"
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR
SECRET="sk-ant-fixture-0123456789"

mkdir -p "$WORK/bin" "$WORK/shop/cart" "$WORK/sign-in"; echo "{}" > "$WORK/sign-in/.claude.json"
printf '#!/bin/sh\n[ "$3" = console-key ] && echo %s\n' "$SECRET" > "$WORK/bin/security"; chmod +x "$WORK/bin/security"
printf '# Pay by card\n' > "$WORK/brief.md"
echo x > "$WORK/shop/cart/a"
git -C "$WORK/shop" init -q
git -C "$WORK/shop" add . && git -C "$WORK/shop" -c user.name=t -c user.email=t@example.com commit -qm first
runner() { PATH="$WORK/bin:$PATH" PYTHONPATH="$ROOT/apps/console-run/src:$ROOT/apps/console-run/tests/stub" python3 -m gauntlet_runner "$@"; }
run() { local dir="$1"; shift; runner "$WORK/shop" --brief "$WORK/brief.md" --lenses security --run-dir "$dir" "$@"; }

# ── PART A ───────────────────────────────────────────────────────────────────
jq -n --arg log "$WORK/calls" --arg key "$SECRET" '{log: $log, rules: [
  {match: "SYNTHESIZER", answer: ("The key is " + $key)}, {match: "the PLANNER", raises: (("." * 565) + " refused with " + $key)}]}' > "$STUB"
env | sort > "$WORK/before"
if run "$WORK/keychain" --keychain console-key > "$WORK/out" 2>&1; then fail "PART A · the failed call did not fail the run"; fi
env | sort > "$WORK/after"
cmp -s "$WORK/before" "$WORK/after" || fail "PART A · the shell's environment changed"
! env | grep -q '_API_KEY=' || fail "PART A · a key is set in the shell"
[ "$(jq -r .options.env.ANTHROPIC_API_KEY "$WORK/calls" | sort -u)" = "$SECRET" ] || fail "PART A · the SDK did not get the key"
[ "$(jq -r .parent.ANTHROPIC_API_KEY "$WORK/calls" | sort -u)" = null ] || fail "PART A · the runner put the key in its own environment"
for name in run.json cost.jsonl log.txt loop-run.json; do [ -s "$WORK/keychain/$name" ] || fail "PART A · no $name to look in"; done
grep -q 'refused with \[cred' "$WORK/keychain/cost.jsonl" || fail "PART A · the refusal was not recorded, so nothing was tested"
if grep -rl "${SECRET%-*}" "$WORK/keychain" "$WORK/out"; then fail "PART A · the key was written down"; fi

jq -n --arg log "$WORK/calls" '{log: $log, rules: []}' > "$STUB"; rm "$WORK/calls"
runner --run-dir "$WORK/keychain" > "$WORK/out" 2>&1 || fail "PART A · going on without naming the item again: $(cat "$WORK/out")"
[ "$(jq -r .options.env.ANTHROPIC_API_KEY "$WORK/calls" | sort -u)" = "$SECRET" ] || fail "PART A · the run went on with another credential"

# ── PART B ───────────────────────────────────────────────────────────────────
jq -n --arg log "$WORK/calls" '{log: $log, rules: []}' > "$STUB"; rm "$WORK/calls"
( export CLAUDE_CONFIG_DIR="$WORK/sign-in" OTHER_API_KEY=other; run "$WORK/signed" --to map > "$WORK/out" 2>&1 ) || fail "PART B · $(cat "$WORK/out")"
[ "$(jq -c .options.env "$WORK/calls")" = "$(jq -nc --arg dir "$(cd "$WORK/sign-in" && pwd -P)" '{OTHER_API_KEY: "", CLAUDE_CONFIG_DIR: $dir}')" ] || fail "PART B · $(jq -c .options.env "$WORK/calls")"

# ── PART C ───────────────────────────────────────────────────────────────────
said="$(runner --check --keychain console-key 2>&1)" || fail "PART C · $said"
case "$said" in *"$SECRET"*) fail "PART C · --check printed the key" ;; *"Keychain item 'console-key'"*) ;; *) fail "PART C · $said" ;; esac
said="$(CLAUDE_CONFIG_DIR="$WORK/sign-in" runner --check)" || fail "PART C · $said"
case "$said" in *"sign-in in "*sign-in*) ;; *) fail "PART C · $said" ;; esac
for bad in "HOME=$WORK/nobody" "ANTHROPIC_API_KEY=$SECRET"; do
  if said="$( (export "$bad"; runner --check) 2>&1)"; then fail "PART C · accepted $bad"; fi
  case "$said" in *"$SECRET"*|"") fail "PART C · said: $said" ;; esac
done
echo "CONSOLE-CREDENTIAL PASS"
