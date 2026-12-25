#!/usr/bin/env bash
# test/console-observed.sh — Chief sees a gauntlet run through the portfolio collector's
# `loopRuns` setting and nothing else: a paused run, then the same run finished.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "CONSOLE-OBSERVED FAIL: $*" >&2; exit 1; }
export PYTHONDONTWRITEBYTECODE=1 STUB="$WORK/stub.json" CLAUDE_CONFIG_DIR="$WORK/sign-in"
unset ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN

mkdir -p "$WORK/home" "$WORK/sign-in" "$WORK/space/shop/cart"; echo "{}" > "$WORK/sign-in/.claude.json"
printf '# Pay by card\n' > "$WORK/brief.md"
echo x > "$WORK/space/shop/cart/a"
git -C "$WORK/space/shop" init -q
git -C "$WORK/space/shop" add . && git -C "$WORK/space/shop" -c user.name=t -c user.email=t@example.com commit -qm first
run() { PYTHONPATH="$ROOT/apps/console-run/src:$ROOT/apps/console-run/tests/stub" python3 -m gauntlet_runner "$@" > "$WORK/out" 2>&1; }
# seen — the run as the snapshot has it, on one line.
seen() {
  jq -n --arg root "$WORK/space" '{workspace: {name: "fixture", root: $root}, projects: [], private: {root: $root, loopRuns: "shop/.chief/gauntlet-runner/*/loop-run.json"}}' > "$WORK/portfolio.json"
  HOME="$WORK/home" python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" > "$WORK/collected" 2>&1 || fail "$(cat "$WORK/collected")"
  jq -r '[(.loopRuns | length), (.loopRuns[0] | .project, .title, .status, .lanes[0].status, (.lanes[0].stages[] | select(.id == "gauntlet") | .status))] | join(" / ")' "$WORK/snapshot.json"
}

jq -n --arg log "$WORK/calls" '{log: $log, rules: [{match: "CRITIC", error: "Your credit balance is too low", times: 1}]}' > "$STUB"
if run "$WORK/space/shop" --brief "$WORK/brief.md" --lenses security; then fail "a run without credit did not stop"; fi
got="$(seen)"; [ "$got" = "1 / shop / Pay by card / paused / paused / paused" ] || fail "paused: $got"
jq -e '.loopRuns[0].runtime.pauseReasons[0] | startswith("API credit exhausted ")' "$WORK/snapshot.json" >/dev/null || fail "the reason did not arrive"

jq -n --arg log "$WORK/calls" '{log: $log, rules: []}' > "$STUB"
run --run-dir "$(ls -d "$WORK/space/shop/.chief/gauntlet-runner"/*/)" || fail "$(cat "$WORK/out")"
got="$(seen)"; [ "$got" = "1 / shop / Pay by card / complete / complete / passed" ] || fail "finished: $got"
[ -z "$(git -C "$WORK/space/shop" status --porcelain)" ] || fail "the run shows up in the repository's own status"
echo "CONSOLE-OBSERVED PASS"
