#!/usr/bin/env bash
# test/python-suites.sh — the gate for everything that is not the shell engine: the
# collectors, chiefd, the contracts they validate against, and the two web apps.
#
# CLAUDE.md's gate table listed these commands and nothing ran them: `.chief/verify.sh`
# returned "OK (allowing merge)" over a branch that broke every adapter, and CI never
# started Python at all.
#
#   PART A  every tracked `test_*.py` directory, DISCOVERED from git rather than listed,
#           so a suite added next month is in the gate the day it is committed. A suite
#           that runs ZERO tests (none collected, or all skipped) fails, and so does a
#           test file named so that unittest would never collect it.
#   PART B  every tracked app script parses as the module it is, every app test passes, and
#           the invented demo workspace meets the snapshot contract.
#   PART C  the example configuration collects end to end into a valid snapshot, from a
#           $HOME of this test's own holding one repo, which has to come out the far end:
#           a snapshot of nothing is also valid JSON.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
cd "$ROOT"
fail() { echo "PYTHON-SUITES FAIL: $*" >&2; exit 1; }
command -v python3 >/dev/null || fail "python3 required"
export PYTHONDONTWRITEBYTECODE=1

# run_suite DIR — run one suite from $PWD; non-zero when it is red OR collected nothing.
run_suite() {
  local log="$WORK/suite.log" n skipped
  python3 -m unittest discover -s "$1" >"$log" 2>&1 || { cat "$log" >&2; return 1; }
  n="$(sed -n 's/^Ran \([0-9]*\) test.*/\1/p' "$log")"
  skipped="$(sed -n 's/^OK.*skipped=\([0-9]*\).*/\1/p' "$log")"
  n=$(( ${n:-0} - ${skipped:-0} ))
  [ "$n" -gt 0 ] || { echo "  $1 ran no tests" >&2; return 1; }
  echo "  ok   $1 ($n tests)"
}

# ── PART A · the suites ──────────────────────────────────────────────────────
# The control first: a directory with nothing to run, one red test, and one that is all skipped, are refused.
mkdir -p "$WORK/none" "$WORK/red" "$WORK/skipped"
printf 'import unittest\nclass T(unittest.TestCase):\n    def test_red(self): self.fail("control")\n' > "$WORK/red/test_red.py"
printf 'import unittest\n@unittest.skip("control")\nclass T(unittest.TestCase):\n    def test_x(self): pass\n' > "$WORK/skipped/test_skipped.py"
run_suite "$WORK/skipped" 2>/dev/null && fail "PART A · an ALL-SKIPPED suite was accepted"
run_suite "$WORK/none" 2>/dev/null && fail "PART A · an EMPTY suite was accepted"
run_suite "$WORK/red" 2>/dev/null && fail "PART A · a RED suite was accepted"

stray="$(git ls-files '*_test.py' '*_tests.py' 'tests.py' '*/tests.py')"
[ -z "$stray" ] || fail "PART A · unittest collects only test_*.py, so this never runs: $stray"
suites="$(git ls-files 'test_*.py' '*/test_*.py' | sed -e 's#^[^/]*$#./&#' -e 's#/[^/]*$##' | sort -u)"
[ -n "$suites" ] || fail "PART A · no Python suites found — the discovery is broken, not the tree"
for d in $suites; do run_suite "$d" || fail "PART A · $d"; done

# A module no test imports still has to parse.
python3 - <<'PY' || fail "PART A · a tracked Python file does not parse"
import ast, subprocess
for name in subprocess.run(["git", "ls-files", "-z", "*.py"], check=True, capture_output=True, text=True).stdout.split("\0"):
    if name:
        ast.parse(open(name, encoding="utf-8").read(), name)
PY

# ── PART B · the app scripts ─────────────────────────────────────────────────
if command -v node >/dev/null 2>&1; then
  scripts="$(git ls-files 'apps/*.js' 'apps/*.mjs')"
  [ -n "$scripts" ] || fail "PART B · no app scripts found — the discovery is broken, not the tree"
  for f in $scripts; do node --input-type=module --check < "$f" || fail "PART B · $f does not parse"; echo "  ok   $f parses"; done
  for f in $(git ls-files 'apps/*.test.mjs'); do
    node "$f" >"$WORK/app.log" 2>&1 || { cat "$WORK/app.log" >&2; fail "PART B · $f is red"; }
    grep -Eq '^(# |ℹ )pass [1-9]' "$WORK/app.log" || fail "PART B · $f ran no tests"
    echo "  ok   $f"
  done
  node apps/portfolio/demo/demo.mjs "$WORK/demo" >/dev/null || fail "PART B · the demo workspace is not generated"
  python3 - "$WORK/demo/snapshot.json" <<'PY' || fail "PART B · the demo workspace breaks the snapshot contract"
import json, sys
from pathlib import Path
from collectors.gauntlet.validate_observation import validate_schema
schema = Path("packages/contracts/portfolio.schema.json").resolve()
issues = validate_schema(json.load(open(sys.argv[1], encoding="utf-8")), json.loads(schema.read_text()), schema_path=schema)
sys.exit("\n".join(map(str, issues[:20])) or None)
PY
  echo "  ok   the demo workspace meets the contract"
else
  echo "  skip PART B — node not installed (CI enforces it)"
fi

# ── PART C · the example configuration, collected ────────────────────────────
repo="$WORK/home/Development/fixture-repo"
mkdir -p "$repo"
git -C "$repo" init -q
printf '| Status | Milestone |\n|---|---|\n| ✅ | Fixture milestone |\n' > "$repo/ROADMAP.md"
HOME="$WORK/home" python3 collectors/portfolio/collect.py \
  --config collectors/portfolio/portfolio.example.json --output "$WORK/snapshot.json" >/dev/null \
  || fail "PART C · the example configuration does not collect"
python3 - "$WORK/snapshot.json" <<'PY' || fail "PART C · the snapshot lost the one repo it was given"
import json, sys
snapshot = json.load(open(sys.argv[1], encoding="utf-8"))
assert snapshot["schemaVersion"] == "chief.portfolio/v1", snapshot["schemaVersion"]
assert [p["name"] for p in snapshot["projects"]] == ["fixture-repo"], snapshot["projects"]
assert [r["title"] for r in snapshot["roadmap"]] == ["Fixture milestone"], snapshot["roadmap"]
PY
echo "  ok   the example configuration collects its fixture repo"

echo "PYTHON-SUITES PASS — every discovered suite is green, the apps parse, the example collects"
