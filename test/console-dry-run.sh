#!/usr/bin/env bash
# test/console-dry-run.sh — the gauntlet runner (apps/console-run) rehearses a run and calls
# nothing, and stays an opt-in package that `chief` and install.sh know nothing about.
#
#   PART A  every phase is printed with its prompt, options and cap, with NO SDK to import.
#   PART B  a template with a placeholder nothing fills stops the run, by name.
#   PART C  no `chief` subcommand, and nothing of it is installed.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "CONSOLE-DRY-RUN FAIL: $*" >&2; exit 1; }
export PYTHONDONTWRITEBYTECODE=1

# A copy, because PART B breaks a template.
mkdir -p "$WORK/chief/apps" "$WORK/chief/docs" "$WORK/chief/templates" "$WORK/shop/cart" "$WORK/poison/claude_agent_sdk"
cp -R "$ROOT/apps/console-run" "$WORK/chief/apps/"; cp -R "$ROOT/docs/reference" "$WORK/chief/docs/"; cp -R "$ROOT/templates/console" "$WORK/chief/templates/"
echo 'raise SystemExit("the SDK was imported")' > "$WORK/poison/claude_agent_sdk/__init__.py"
printf '# Pay by card\n' > "$WORK/brief.md"
echo x > "$WORK/shop/cart/a"
git -C "$WORK/shop" init -q
git -C "$WORK/shop" add . && git -C "$WORK/shop" -c user.name=t -c user.email=t@example.com commit -qm first
rehearse() {
  PYTHONPATH="$WORK/chief/apps/console-run/src:$WORK/poison" python3 -m gauntlet_runner "$WORK/shop" \
    --brief "$WORK/brief.md" --mode plan+execute --tasklist 12 --phase-budget map=3 --dry-run "$@"
}

# ── PART A ───────────────────────────────────────────────────────────────────
rehearse > "$WORK/out" 2>&1 || fail "PART A · $(tail -3 "$WORK/out")"
for phase in map/cart synthesize plan critic/security-r1 revise-r1 final build/12/r1 build-critic/12/r1; do
  grep -q "^=== $phase · at most \\$" "$WORK/out" || fail "PART A · $phase was not printed"
done
grep -q '^=== map/cart · at most \$3 ===$' "$WORK/out" || fail "PART A · --phase-budget did not reach the map phase"
for option in model allowed_tools permission_mode max_turns cwd add_dirs max_budget_usd; do
  [ "$(grep -c "^  \"$option\": " "$WORK/out")" = "$(grep -c '^=== ' "$WORK/out")" ] || fail "PART A · a phase does not print $option"
done
grep -q '{{' "$WORK/out" && fail "PART A · a placeholder was printed unfilled"
[ -z "$(git -C "$WORK/shop" status --porcelain --ignored)" ] || fail "PART A · a rehearsal wrote into the repository"

# ── PART B ───────────────────────────────────────────────────────────────────
echo 'Mind the {{WEATHER}}.' >> "$WORK/chief/templates/console/final.md"
if rehearse > "$WORK/out" 2>&1; then fail "PART B · an unfilled placeholder was accepted"; fi
grep -q 'final.md.*{{WEATHER}}' "$WORK/out" || fail "PART B · the placeholder is not named: $(cat "$WORK/out")"

# ── PART C ───────────────────────────────────────────────────────────────────
grep -nE 'console-run|gauntlet-runner|gauntlet_runner' "$ROOT/bin/chief" "$ROOT/install.sh" && fail "PART C · chief knows the package"
# Asked for a word that is no command, `chief` says so. These must be such words.
for word in console gauntlet gauntlet-runner console-run; do
  if "$ROOT/bin/chief" "$word" > "$WORK/out" 2>&1; then fail "PART C · \`chief $word\` is a command"; fi
done
echo "CONSOLE-DRY-RUN PASS"
