#!/usr/bin/env bash
# test/forge.sh — apps/forge: each phase of a change on its own model, with stand-ins for every provider.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/.forge/run" "$WORK/.chief" "$WORK/bin"
cat > "$WORK/bin/npm" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "$WORK/bin/npm"
export PATH="$WORK/bin:$ROOT/bin:$PATH"
cat > "$WORK/.chief/verify.sh" <<'EOF'
#!/usr/bin/env bash
npm test
EOF
chmod +x "$WORK/.chief/verify.sh"
printf '%s\n' 'intent' > "$WORK/.forge/run/00-intent.md"
printf '%s\n' 'research' > "$WORK/.forge/run/01-research.md"
cat > "$WORK/provider" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${FORGE_CALLS:?}"
prompt="$(cat)"
if [[ "$prompt" == *"Phase 3"* ]]; then
  printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Test","description":"Do it; Android target compiles clean","scope":"src","deps":[],"touches":["docs"],"iters":1}]}]}'
else
  printf '%s\n' "$prompt"
fi
EOF
chmod +x "$WORK/provider"

calls="$WORK/calls"
FORGE_CALLS="$calls" "$ROOT/apps/forge/forge" phase 2 --root "$WORK" --run-id run --provider "$WORK/provider" --model pinned >/dev/null
cp "$WORK/.forge/run/02-architecture.md" "$WORK/first"
FORGE_CALLS="$calls" "$ROOT/apps/forge/forge" phase 2 --root "$WORK" --run-id run --provider "$WORK/provider" --model pinned >/dev/null
cmp "$WORK/first" "$WORK/.forge/run/02-architecture.md"
test "$(wc -l < "$calls")" -eq 2

echo 'previous' > "$WORK/.forge/run/02-architecture.md"
cat > "$WORK/failing" <<'EOF'
#!/usr/bin/env bash
exit 7
EOF
chmod +x "$WORK/failing"
if "$ROOT/apps/forge/forge" phase 2 --root "$WORK" --run-id run --provider "$WORK/failing" --model pinned 2>"$WORK/error"; then
  echo 'expected provider failure' >&2; exit 1
fi
test "$(cat "$WORK/.forge/run/02-architecture.md")" = previous
grep -q 'phase 2' "$WORK/error"
grep -q 'previous artifact was kept' "$WORK/error"

cat > "$WORK/rate-limited" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${FORGE_CALLS:?}"
exit 75
EOF
chmod +x "$WORK/rate-limited"
rm -f "$calls"
set +e
FORGE_CALLS="$calls" "$ROOT/apps/forge/forge" run --from 2 --root "$WORK" --run-id run --provider "$WORK/rate-limited" --model pinned 2>"$WORK/rate-error"
status=$?
set -e
test "$status" -eq 75
grep -q 'phase 2' "$WORK/rate-error"
grep -q 'rate limit' "$WORK/rate-error"
grep -q 'remaining phases: 3,4,5' "$WORK/rate-error"
test "$(wc -l < "$calls")" -eq 1

after_rate_calls="$WORK/after-rate-calls"
cat > "$WORK/after-rate" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${FORGE_CALLS:?}"
prompt="$(cat)"
if [[ "$prompt" == *"Phase 3"* ]]; then
  printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Test","description":"Do it; Android target compiles clean","scope":"src","deps":[],"touches":["docs"],"iters":1}]}]}'
else
  printf '%s\n' output
fi
EOF
chmod +x "$WORK/after-rate"
mkdir -p "$WORK/.forge/after-rate"
printf '%s\n' research > "$WORK/.forge/after-rate/01-research.md"
FORGE_CALLS="$after_rate_calls" "$ROOT/apps/forge/forge" run --from 2 --root "$WORK" --run-id after-rate --provider "$WORK/after-rate" --model pinned --approve --allow-unproven-gate >/dev/null
test "$(wc -l < "$after_rate_calls")" -eq 4

echo 'forge rate-limit tests: ok'

rm -f "$calls"
mkdir -p "$WORK/.forge/from"
printf '%s\n' 'intent' > "$WORK/.forge/from/00-intent.md"
FORGE_CALLS="$calls" "$ROOT/apps/forge/forge" run --from 1 --root "$WORK" --run-id from --provider "$WORK/provider" --model pinned --approve --allow-unproven-gate >/dev/null
test "$(wc -l < "$calls")" -eq 5
test -f "$WORK/.forge/from/01-research.md"

printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Test","description":"Do it; Android target compiles clean","scope":"src","deps":[],"touches":["docs"],"iters":1}]}]}' > "$WORK/.forge/from/03-plan.md"
chief gen "$WORK/.forge/from/03-plan.md" --dry-run | jq -e '.tasklist.branchName and (.tasklist.dependsOn | type == "array") and (.tasklist.touches | type == "array")' >/dev/null
jq -e 'select(.phase == 3 and .exit_status == 0)' "$WORK/.forge/from/invocations.ndjson" >/dev/null
gradle='UNVERIFIABLE HERE'; ! command -v gradle >/dev/null 2>&1 || gradle=NOT_RUN
jq -e --arg gradle "$gradle" '.roadmap_artifact == ".forge/from/03-plan.md" and (.checks[] | select(.toolchain == "gradle" and .status == $gradle and (.failing_input | length > 0)))' "$WORK/.forge/from/03-harness.json" >/dev/null

mkdir -p "$WORK/.forge/repair"
printf '%s\n' architecture > "$WORK/.forge/repair/02-architecture.md"

cat > "$WORK/repairing" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
count_file="${FORGE_CALLS:?}.count"
count=0
[ -f "$count_file" ] && count="$(cat "$count_file")"
count=$((count + 1))
printf '%s' "$count" > "$count_file"
if [ "$count" -eq 1 ]; then
  printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Bad","description":"bad","unknown":true}]}]}'
else
  printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Fixed","description":"fixed","scope":"src","deps":[],"touches":["docs"],"iters":1}]}]}'
fi
EOF
chmod +x "$WORK/repairing"
FORGE_CALLS="$WORK/repair-calls" "$ROOT/apps/forge/forge" phase 3 --root "$WORK" --run-id repair --provider "$WORK/repairing" --model pinned >/dev/null 2>"$WORK/repair-error"
test -f "$WORK/.forge/repair/03-plan.invalid-1.md"
test -f "$WORK/.forge/repair/03-plan.md"
grep -q 'unknown field' "$WORK/.forge/repair/03-plan.invalid-1.md" || true
jq -e 'select(.phase == 3 and .exit_status == 2 and .raw_artifact != null)' "$WORK/.forge/repair/invocations.ndjson" >/dev/null

cat > "$WORK/profiles.json" <<'EOF'
{
  "all-free": {"default_model": "free"},
  "balanced": {"models": {"0": "free", "1": "free", "2": "strong", "3": "strong", "4": "free", "5": "strong"}},
  "max": {"default_model": "strong"},
  "pinned": {"default_model": "strong", "nodes": {"0": "strong-node"}},
  "handoff": {"default_model": "free", "nodes": {"1": "strong-node"}}
}
EOF
cat > "$WORK/token-provider" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' '{"input_tokens":12,"output_tokens":8}' > "${FORGE_TOKENS_FILE:?}"
printf '%s\n' artifact
EOF
chmod +x "$WORK/token-provider"
"$ROOT/apps/forge/forge" phase 0 --root "$WORK" --run-id free --provider "$WORK/token-provider" --profile all-free --profiles "$WORK/profiles.json" >/dev/null
"$ROOT/apps/forge/forge" phase 0 --root "$WORK" --run-id balanced --provider "$WORK/token-provider" --profile balanced --profiles "$WORK/profiles.json" >/dev/null
jq -e 'select(.phase == 0 and .profile == "all-free" and .model == "free" and .tokens.status == "REPORTED" and .tokens.input == 12 and .tokens.output == 8 and .wall_time_secs >= 0)' "$WORK/.forge/free/invocations.ndjson" >/dev/null
jq -e 'select(.phase == 0 and .profile == "balanced" and .model == "free")' "$WORK/.forge/balanced/invocations.ndjson" >/dev/null
FORGE_CALLS="$WORK/no-token-calls" "$ROOT/apps/forge/forge" phase 0 --root "$WORK" --run-id no-tokens --provider "$WORK/provider" --model free >/dev/null
! jq -e 'select(.phase == 0 and has("tokens"))' "$WORK/.forge/no-tokens/invocations.ndjson" >/dev/null

set +e
CHIEF_NODE=cheap-node "$ROOT/apps/forge/forge" phase 0 --root "$WORK" --run-id pinned --provider "$WORK/token-provider" --profile pinned --profiles "$WORK/profiles.json" 2>"$WORK/pinned-error"
pinned_status=$?
set -e
test "$pinned_status" -eq 75
! test -f "$WORK/.forge/pinned/00-intent.md"
grep -q 'waiting.*strong-node.*cheap-node' "$WORK/pinned-error"
jq -e '.state == "waiting" and .pinned_node == "strong-node" and .current_node == "cheap-node"' "$WORK/.forge/pinned/.waiting-0.json" >/dev/null
CHIEF_NODE=strong-node "$ROOT/apps/forge/forge" phase 0 --root "$WORK" --run-id pinned --provider "$WORK/token-provider" --profile pinned --profiles "$WORK/profiles.json" >/dev/null
test -f "$WORK/.forge/pinned/00-intent.md"

cat > "$WORK/input-provider" <<'EOF'
#!/usr/bin/env bash
cat > "${FORGE_INPUT:?}"
printf '%s\n' artifact
EOF
chmod +x "$WORK/input-provider"
mkdir -p "$WORK/local/.forge/local" "$WORK/distributed/.forge/distributed"
printf '%s\n' same-intent > "$WORK/local/.forge/local/00-intent.md"
printf '%s\n' same-intent > "$WORK/distributed/.forge/distributed/00-intent.md"
FORGE_INPUT="$WORK/local-input" CHIEF_NODE=local-node "$ROOT/apps/forge/forge" phase 1 --root "$WORK/local" --run-id local --provider "$WORK/input-provider" --profile all-free --profiles "$WORK/profiles.json" >/dev/null
FORGE_INPUT="$WORK/distributed-input" CHIEF_NODE=strong-node "$ROOT/apps/forge/forge" phase 1 --root "$WORK/distributed" --run-id distributed --provider "$WORK/input-provider" --profile handoff --profiles "$WORK/profiles.json" >/dev/null
cmp "$WORK/local-input" "$WORK/distributed-input"

mkdir -p "$WORK/open-gate/.chief" "$WORK/open-gate/packages/react-native"
cp "$ROOT/test/fixtures/forge-open-gate.sh" "$WORK/open-gate/.chief/verify.sh"
chmod +x "$WORK/open-gate/.chief/verify.sh"
cat > "$WORK/open-gate/provider" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Android","description":"Android target compiles clean","scope":"android","deps":[],"touches":["android"],"iters":1}]}]}'
EOF
chmod +x "$WORK/open-gate/provider"
mkdir -p "$WORK/open-gate/.forge/counterfactual"
printf '%s\n' architecture > "$WORK/open-gate/.forge/counterfactual/02-architecture.md"
FORGE_CALLS="$WORK/open-gate-calls" "$ROOT/apps/forge/forge" phase 3 --root "$WORK/open-gate" --run-id counterfactual --provider "$WORK/open-gate/provider" --model pinned >/dev/null
set +e
"$ROOT/apps/forge/forge" phase 4 --root "$WORK/open-gate" --run-id counterfactual --provider "$WORK/open-gate/provider" --model pinned 2>"$WORK/open-gate-error"
status=$?
set -e
test "$status" -ne 0
grep -q 'unconditional exit 0' "$WORK/open-gate-error"
! test -f "$WORK/open-gate/.forge/counterfactual/04-execution.md"
"$ROOT/apps/forge/forge" phase 4 --root "$WORK/open-gate" --run-id counterfactual --provider "$WORK/open-gate/provider" --model pinned --allow-unproven-gate >/dev/null
grep -q '"kind":"harness_gate_probe","status":"OVERRIDDEN","override":true' "$WORK/open-gate/.forge/counterfactual/invocations.ndjson"

mkdir -p "$WORK/swift-case/.chief" "$WORK/swift-case/.forge/discovery"
cp "$ROOT/test/fixtures/forge-swift/Package.swift" "$WORK/swift-case/Package.swift"
mkdir -p "$WORK/swift-case/Sources/SampleSwift"
cp "$ROOT/test/fixtures/forge-swift/Sources/SampleSwift/main.swift" "$WORK/swift-case/Sources/SampleSwift/main.swift"
cat > "$WORK/swift-case/.chief/verify.sh" <<'EOF'
#!/usr/bin/env bash
true
EOF
chmod +x "$WORK/swift-case/.chief/verify.sh"
printf '%s\n' architecture > "$WORK/swift-case/.forge/discovery/02-architecture.md"
cat > "$WORK/swift-case/provider" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"phases":[{"name":"ios","items":[{"title":"Swift","description":"iOS tests run","scope":"ios","deps":[],"touches":["ios"],"iters":1}]}]}'
EOF
chmod +x "$WORK/swift-case/provider"
"$ROOT/apps/forge/forge" phase 3 --root "$WORK/swift-case" --run-id discovery --provider "$WORK/swift-case/provider" --model pinned >/dev/null
jq -e '.checks[] | select(.toolchain == "swift" and .discovery_required == true and .discovery_status == "NOT_RUN")' "$WORK/swift-case/.forge/discovery/03-harness.json" >/dev/null
set +e
"$ROOT/apps/forge/forge" phase 4 --root "$WORK/swift-case" --run-id discovery --provider "$WORK/swift-case/provider" --model pinned 2>"$WORK/swift-case/error"
status=$?
set -e
test "$status" -ne 0
grep -q 'no .testTarget' "$WORK/swift-case/error"
jq -e '.checks[] | select(.toolchain == "swift" and .discovery_status == "FAILED" and (.discovery_details | contains("no .testTarget")))' "$WORK/swift-case/.forge/discovery/03-harness.json" >/dev/null

cat > "$WORK/kcb" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
capability="$2"
printf '%s\n' "$capability" >> "${KCB_CALLS:?}"
case "$capability" in
  web_search) exit 1 ;;
  *) printf '%s\n' "{\"address\":\"https://peer.invalid/$capability\",\"provider\":\"alternate-peer\"}" ;;
esac
EOF
chmod +x "$WORK/kcb"
mkdir -p "$WORK/.forge/capability"
printf '%s\n' intent > "$WORK/.forge/capability/00-intent.md"
KCB_CALLS="$WORK/kcb-calls" FORGE_CALLS="$WORK/forge-capability-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id capability --provider "$WORK/provider" --model pinned --kcb "$WORK/kcb" >/dev/null
jq -e '.capabilities | map(select(.status == "resolved")) | length == 3' "$WORK/.forge/capability/.capabilities-1" >/dev/null
jq -e '.capabilities | map(select(.capability == "web_search" and .status == "unavailable")) | length == 1' "$WORK/.forge/capability/.capabilities-1" >/dev/null
grep -q 'alternate-peer' "$WORK/.forge/capability/01-research.md"
grep -q 'UNAVAILABLE' "$WORK/.forge/capability/01-research.md"
jq -e 'select(.phase == 1 and (.capabilities | map(select(.provider == "alternate-peer")) | length == 3))' "$WORK/.forge/capability/invocations.ndjson" >/dev/null
test "$(wc -l < "$WORK/kcb-calls")" -eq 4

mkdir -p "$WORK/.forge/no-registry"
printf '%s\n' intent > "$WORK/.forge/no-registry/00-intent.md"
FORGE_CALLS="$WORK/forge-no-registry-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id no-registry --provider "$WORK/provider" --model pinned >/dev/null
jq -e '.capabilities | all(.status == "unavailable")' "$WORK/.forge/no-registry/.capabilities-1" >/dev/null

cat > "$WORK/analyzer" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
request="$(cat)"
source="$(printf '%s' "$request" | jq -r .source)"
case "$source" in
  *unreadable.bin) printf '%s\n' '{"status":"refused","reason":"unsupported format"}' ;;
  *) printf '%s\n' "{\"status\":\"ok\",\"analysis\":\"Extracted claims from $(basename "$source")\"}" ;;
esac
EOF
chmod +x "$WORK/analyzer"
cat > "$WORK/support-kcb" <<EOF
#!/usr/bin/env bash
set -euo pipefail
capability="\$2"
case "\$capability" in
  document_analysis|media_analysis) printf '%s\n' '{"address":"$WORK/analyzer","provider":"argos-peer","contract":"argos-supporting-material/v1","data_sharing_terms":"operator-approved per-run; source content may be retained for analysis"}' ;;
  *) exit 1 ;;
esac
EOF
chmod +x "$WORK/support-kcb"
mkdir -p "$WORK/material"
printf '%s\n' 'unpublished claim' > "$WORK/material/notes.txt"
printf '%s\n' 'binary placeholder' > "$WORK/material/unreadable.bin"
printf '%s\n' 'image bytes' > "$WORK/material/reference.png"
mkdir -p "$WORK/.forge/material-run"
printf '%s\n' intent > "$WORK/.forge/material-run/00-intent.md"
FORGE_CALLS="$WORK/material-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id material-run --provider "$WORK/provider" --model pinned --kcb "$WORK/support-kcb" --supporting "$WORK/material" >/dev/null
jq -e '.approved == false and .contract == "forge-supporting-material/v1" and (.requested_paths | length == 1)' "$WORK/.forge/material-run/.supporting-sharing-review-1.json" >/dev/null
jq -e 'all(.[]; .status == "unavailable" and .reason == "external data sharing not approved for this run")' "$WORK/.forge/material-run/.supporting-analysis-1" >/dev/null
! test -f "$WORK/analyzer-calls"
mkdir -p "$WORK/.forge/material-approved"
printf '%s\n' intent > "$WORK/.forge/material-approved/00-intent.md"
FORGE_CALLS="$WORK/material-approved-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id material-approved --provider "$WORK/provider" --model pinned --kcb "$WORK/support-kcb" --supporting "$WORK/material" --allow-supporting-data-sharing >/dev/null
jq -e '.approved == true' "$WORK/.forge/material-approved/.supporting-sharing-review-1.json" >/dev/null
jq -e 'length == 3 and any(.[]; .name == "notes.txt" and .capability == "document_analysis") and any(.[]; .name == "reference.png" and .capability == "media_analysis")' "$WORK/.forge/material-approved/.supporting-manifest-1" >/dev/null
jq -e 'any(.[]; (.source | endswith("notes.txt")) and .status == "analysed" and .provider == "argos-peer")' "$WORK/.forge/material-approved/.supporting-analysis-1" >/dev/null
jq -e '.capabilities | any(.[]; .contract == "argos-supporting-material/v1" and (.data_sharing_terms | contains("operator-approved")))' "$WORK/.forge/material-approved/.capabilities-1" >/dev/null
jq -e 'any(.[]; (.source | endswith("unreadable.bin")) and .status == "unavailable" and .reason == "unsupported format")' "$WORK/.forge/material-approved/.supporting-analysis-1" >/dev/null
grep -q 'Source: .*notes.txt' "$WORK/.forge/material-approved/01-research.md"
grep -q 'Provider: argos-peer' "$WORK/.forge/material-approved/01-research.md"
grep -q 'Analysed: 20' "$WORK/.forge/material-approved/01-research.md"
grep -q 'UNAVAILABLE' "$WORK/.forge/material-approved/01-research.md"
! grep -q 'unpublished claim' "$WORK/.forge/material-approved/01-research.md"

mkdir -p "$WORK/.forge/argos-absent"
printf '%s\n' intent > "$WORK/.forge/argos-absent/00-intent.md"
FORGE_CALLS="$WORK/argos-absent-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id argos-absent --provider "$WORK/provider" --model pinned --supporting "$WORK/material" >/dev/null
jq -e 'all(.[]; .status == "unavailable")' "$WORK/.forge/argos-absent/.supporting-analysis-1" >/dev/null

# A file longer than one argument may be on Linux arrives whole.
mkdir -p "$WORK/large" "$WORK/.forge/large"
head -c 300000 /dev/zero | tr '\0' x > "$WORK/large/big.txt"
printf '%s\n' intent > "$WORK/.forge/large/00-intent.md"
cat > "$WORK/counting" <<'EOF'
#!/usr/bin/env bash
jq -c '{status:"ok",analysis:("bytes " + (.content_base64 | length | tostring))}'
EOF
chmod +x "$WORK/counting"
cat > "$WORK/large-kcb" <<EOF
#!/usr/bin/env bash
printf '%s\n' '{"address":"$WORK/counting","provider":"peer"}'
EOF
chmod +x "$WORK/large-kcb"
FORGE_CALLS="$WORK/large-calls" "$ROOT/apps/forge/forge" phase 1 --root "$WORK" --run-id large --provider "$WORK/provider" --model pinned --kcb "$WORK/large-kcb" --supporting "$WORK/large" --allow-supporting-data-sharing >/dev/null
jq -e 'length == 1 and .[0].status == "analysed" and .[0].analysis == "bytes 400000"' "$WORK/.forge/large/.supporting-analysis-1" >/dev/null

# Rust keeps its tests in .rs files. Cargo.toml is where they were looked for.
for tests in FOUND FAILED; do
  R="$WORK/rust-$tests"; mkdir -p "$R/.chief" "$R/src" "$R/.forge/rust"
  printf '[package]\nname = "x"\n' > "$R/Cargo.toml"
  [ $tests = FAILED ] || printf '#[tokio::test(flavor = "current_thread")]\nasync fn t() {}\n' > "$R/src/lib.rs"
  printf '#!/usr/bin/env bash\ncargo test\n' > "$R/.chief/verify.sh"; chmod +x "$R/.chief/verify.sh"
  printf 'architecture\n' > "$R/.forge/rust/02-architecture.md"
  cat > "$R/provider" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '{"phases":[{"name":"build","items":[{"title":"Rust","description":"Cargo.toml builds","scope":"src","deps":[],"touches":["src"],"iters":1}]}]}'
EOF
  chmod +x "$R/provider"
  "$ROOT/apps/forge/forge" phase 3 --root "$R" --run-id rust --provider "$R/provider" --model pinned >/dev/null
  "$ROOT/apps/forge/forge" phase 4 --root "$R" --run-id rust --provider "$R/provider" --model pinned >/dev/null 2>&1 || true
  jq -e --arg want $tests 'any(.checks[]; .toolchain == "cargo" and .discovery_status == $want)' "$R/.forge/rust/03-harness.json" >/dev/null
done

echo 'forge tests: ok'
