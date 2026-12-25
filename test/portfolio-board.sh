#!/usr/bin/env bash
# test/portfolio-board.sh — the cross-repo board, from repositories to page: collect three
# fixture repositories, render, and check that what the page says is what the states hold.
#
#   PART A  counts, open loops with their age, decisions owed, an unreadable tracker named
#   PART B  text from a repository is data: it cannot add a column, a tag or a file of its
#           choosing to the page
#   PART D  a loop source that cannot be read is named, never shown as nothing running
#   PART C  a directory holding somebody else's page is refused untouched
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; . "$ROOT/test/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fail() { echo "PORTFOLIO-BOARD FAIL: $*" >&2; exit 1; }
for tool in node python3 jq; do command -v "$tool" >/dev/null 2>&1 || { echo "PORTFOLIO-BOARD SKIP — $tool not installed"; exit 0; }; done

DEV="$WORK/dev"; OUT="$WORK/board"; PAGE="$OUT/README.md"
repo() { mkdir -p "$DEV/$1/.github/roadmap/shots"; git -C "$DEV/$1" init -q; cat > "$DEV/$1/.github/roadmap/roadmap.json"; }
printf 'secret' > "$WORK/outside.jpg"
repo alpha < "$ROOT/packages/contracts/fixtures/readme-tracker.json"
repo beta <<'JSON'
{"schemaVersion": "chief.readme-tracker/v1", "project": "beta", "waves": [{"id": 1, "theme": "One"}],
 "items": [
  {"id": "x", "wave": 1, "title": "Pipe | <b>tag</b>", "status": "decision",
   "shots": [{"at": "2026-12-01T00:00:00Z", "before": "../../outside.jpg", "after": ".github/roadmap/shots/after.jpg"}]},
  {"id": "y", "wave": 1, "title": "Shipped", "status": "done", "doneAt": "2026-12-02"}],
 "loops": [
  {"id": "old", "status": "active", "summary": "still says active", "updatedAt": "2020-01-01T00:00:00Z"},
  {"id": "over", "status": "complete", "title": "Finished lane", "updatedAt": "2026-12-01T00:00:00Z"}]}
JSON
printf 'after' > "$DEV/beta/.github/roadmap/shots/after.jpg"
ln -s "$WORK/outside.jpg" "$DEV/beta/.github/roadmap/shots/link.jpg"
repo gamma <<< '{"schemaVersion": "chief.readme-tracker/v9"}'
printf '{"workspace": {"name": "Fixture", "root": "%s"}}' "$DEV" > "$WORK/portfolio.json"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null || fail "collect"
render() { node "$ROOT/scripts/portfolio-board.mjs" --snapshot "$WORK/snapshot.json" --out "$1"; }
has() { grep -qF -- "$1" "$PAGE" || { cat "$PAGE" >&2; fail "$2 — no '$1' on the page"; }; }

render "$OUT" >/dev/null || fail "render"
has '**2 of 5 items done across 2 repositories**' "PART A · totals"
has '| **beta** | <img src="board-assets/beta.svg" width="320" alt="1 of 2 done"> | 1 / 2 | 0 | 1 | 0 | not recorded |' "PART A · the repository row"
[ -s "$OUT/board-assets/beta.svg" ] || fail "PART A · the bar the row names was not written"
grep -F 'still says active' "$PAGE" | grep -qE '▶ active .*[0-9]+d ago' || fail "PART A · a loop that stopped reporting does not show its age"
grep -qF 'Finished lane' "$PAGE" && fail "PART A · a finished loop is listed as open"
grep -F '| **gamma** | *not read:* invalid:' "$PAGE" | grep -q '| ? | ? |' || fail "PART A · an unreadable tracker is not shown as unknown"
echo "  ok   PART A — totals, repository rows, stale and finished loops, an unreadable tracker"

has '**beta** `x` Pipe \| &lt;b&gt;tag&lt;/b&gt;' "PART B · a title with markup"
has '*image not found*' "PART B · an image outside its repository"
! grep -rqF secret "$OUT" || fail "PART B · a file from outside the repository was copied onto the board"
[ "$(cat "$OUT"/board-assets/shot-beta-*-after.jpg)" = after ] || fail "PART B · the tracked image was not copied"
jq '.trackers[1].state.items[0].shots[0].before = ".github/roadmap/shots/link.jpg"' "$WORK/snapshot.json" > "$WORK/s" && mv "$WORK/s" "$WORK/snapshot.json"
render "$OUT" >/dev/null || fail "PART B · a second render"
! grep -rqF secret "$OUT" || fail "PART B · a symlink carried an outside file onto the board"
printf 'KEY=secret' > "$DEV/beta/.env"; ln -sf "$DEV/beta/.env" "$DEV/beta/.github/roadmap/shots/link.jpg"
render "$OUT" >/dev/null || fail "PART B · a third render"
! grep -rqF secret "$OUT" || fail "PART B · an image name pointing at another kind of file was copied"
echo "  ok   PART B — markup is escaped, and only images inside the repository are copied"

# A loop source that cannot be read is named: nothing seen is not nothing running.
mkdir -p "$WORK/none" "$WORK/site/pier"; printf '{"runs": [{"id' > "$WORK/site/pier/state.json"
printf '{"workspace": {"root": "%s"}, "trackers": [{"root": "%s"}, {"root": "%s"}]}' "$WORK/none" "$WORK/site" "$WORK/unmounted" > "$WORK/portfolio.json"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null || fail "PART D · collect"
render "$OUT" >/dev/null || fail "PART D · render"
has 'No loop is open in the sources that could be read.' "PART D · unread sources"
has "\`$WORK/site\`: degraded" "PART D · a half-written page"
has "\`$WORK/unmounted\`: missing" "PART D · a site that is not there"
mkdir -p "$WORK/private/runs"; printf '{"runs": [{"id": "cut' > "$WORK/private/runs/a.json"
printf '{"updated": "2020-01-01", "runs": [{"id": "r1", "title": "Going", "status": "running", "round": "3 | <b>x"}, {"id": "r2", "title": "Gone", "status": "archived"}, {"title": "Nameless"}]}' > "$WORK/private/runs/b.json"
printf '{"workspace": {"root": "%s"}, "private": {"root": "%s", "runs": "runs/*.json", "loopRuns": ["moved/loop-run.json"]}}' "$WORK/none" "$WORK/private" > "$WORK/portfolio.json"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null || fail "PART D · collect run files"
jq --arg at "$(node -p 'new Date(Date.now() - 5 * 3600000).toISOString()')" '(.runs[] | select(.id == "r1")).updated = $at' "$WORK/snapshot.json" > "$WORK/b" && cp "$WORK/b" "$WORK/snapshot.json"
render "$OUT" >/dev/null || fail "PART D · render run files"
has 'a.json: unreadable' "PART D · a run file cut short"
has 'moved/loop-run.json: no such file' "PART D · a manifest that moved"
! grep -qF '<b>x' "$PAGE" || fail "PART D · a round added markup"
has 'run 2 has no id' "PART D · a run with no id"
grep -F 'Going' "$PAGE" | grep -F '▶ active' | grep -qF '| 5h ago |' || fail "PART D · a running run does not read as active, with its age"
! grep -qF 'Gone' "$PAGE" || fail "PART D · an archived run is listed as open"
printf '{"workspace": {"root": "%s"}}' "$WORK/unmounted" > "$WORK/portfolio.json"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null || fail "PART D · collect without a workspace"
render "$OUT" >/dev/null || fail "PART D · render without a workspace"
has 'The workspace folder could not be read' "PART D · a workspace that is not there"
! grep -qF 'No loop is open in any tracked repository' "$PAGE" && ! grep -qF '0 of 0' "$PAGE" || fail "PART D · a workspace that is not there looks quiet"
# Two sites may each have a page of one name, and two shots one second: neither hides the other.
rm -rf "$WORK/site"; mkdir -p "$WORK/site/pier" "$WORK/site2/pier"
printf '{"runs": [{"id": "r", "title": "finished", "status": "done"}]}' > "$WORK/site/pier/state.json"
printf '{"title": "Second pier", "status": "running"}' > "$WORK/site2/pier/state.json"
printf '{"workspace": {"root": "%s"}, "trackers": [{"root": "%s"}, {"root": "%s"}]}' "$DEV" "$WORK/site" "$WORK/site2" > "$WORK/portfolio.json"
jq '.items[0].shots = [{"at": "2026-12-01", "after": ".github/roadmap/shots/after.jpg"}, {"at": "2026-12-01", "after": ".github/roadmap/shots/b.jpg"}]' \
  "$DEV/beta/.github/roadmap/roadmap.json" > "$WORK/b" && cp "$WORK/b" "$DEV/beta/.github/roadmap/roadmap.json"
printf 'other' > "$DEV/beta/.github/roadmap/shots/b.jpg"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null || fail "PART D · collect two sites"
render "$OUT" >/dev/null || fail "PART D · render two sites"
has 'Second pier' "PART D · a page of the same name on another site"
[ "$(cat "$OUT"/board-assets/shot-beta-* | tr -d '\n' | wc -c | tr -d ' ')" = 10 ] || fail "PART D · one shot replaced another"
# What a manifest asks, a live run of chief's own, and a repository without a tracker are on the page too.
mkdir -p "$DEV/plain" "$WORK/runs" "$WORK/private/manifests"; git -C "$DEV/plain" init -q
jq '.operatorDecisions = [(.operatorDecisions[0] | .title = "Feet or metres" | .question = "Which?"), (.operatorDecisions[0] | .id = "d-shut" | .status = "withdrawn" | .resolvedAt = "2026-10-22T00:00:00Z")]' "$ROOT/packages/contracts/fixtures/insimul-current-lanes.json" > "$WORK/private/manifests/m.json"
printf 'runid=live\nrepo=/w/orchard\nnames=12-prune 13-graft\nprovider=claude\n' > "$WORK/runs/$$.run"; printf 'runid=dead\nrepo=/w/crashed\n' > "$WORK/runs/4194399.run"
config() { printf '{"workspace": {"root": "%s"}, "private": {"root": "%s", "runs": "%s", "loopRuns": "manifests/*.json"}, "observers": {"chiefRuns": "%s"}}' "$DEV" "$WORK/private" "$1" "$2" > "$WORK/portfolio.json"
  python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null && render "$OUT" >/dev/null || fail "PART D · $1"; }
config "runs/*.json" "$WORK/runs"
has '`B7-clothing-ruling` Feet or metres: Which?' "PART D · a decision a manifest waits on"
! grep -qF 'd-shut' "$PAGE" || fail "PART D · a decision that was made is still asked"
has '| orchard | chief run | ▶ active | 12-prune · 13-graft |' "PART D · a live chief run"
! grep -qF 'crashed' "$PAGE" || fail "PART D · a run whose process is gone is listed as open"
has '**No tracker:** plain.' "PART D · a repository without a tracker"
# Files that only an observer reads: a page's row once, its newest report, and none of a site that is read already.
O="$WORK/observed/trackers"; mkdir -p "$O/quay" "$O/all" "$O/.git/x" "$WORK/site2/dock"
row() { printf '{"runs": [{"id": "%s", "title": "%s", "status": "%s", "updatedAt": "%s"}]}' "$@"; }
row quay "Quay wall" "awaiting decision" 2026-12-02T00:00:00Z > "$O/quay/state.json"; row quay "Quay wall" running 2026-12-01T00:00:00Z > "$O/all/state.json"
row hid "Not to be read" running 2026-12-02T00:00:00Z > "$O/.git/x/state.json"; row dock "Dock gates" running 2026-12-02T00:00:00Z > "$WORK/site2/dock/state.json"
event() { printf '{"v":1,"runId":"%s","repo":"/w/orchard","event":"tasklist.%s","name":"%s","state":"%s","ts":%s,"detail":"%s"}\n' "$@"; }
{ event live launched 12-prune running 1796000000 ''; event live awaiting-approval 12-prune awaiting-approval 1796000100 'zone core'; event live awaiting-decision 13-graft awaiting-decision 1796000100 ''; event live awaiting-decision 14-root awaiting-decision 1796000100 ''; } > "$WORK/runs/live.events.jsonl"
event later merged 13-graft 'done' 1796000200 '' > "$WORK/runs/later.events.jsonl"
printf 'runid=boxed\nrepo=/w/boxed\nns=ns:1\n' > "$WORK/runs/4194398.run"
config "runs/*.json" "$WORK/runs"
jq --arg o "$WORK/observed/trackers" --arg s "$WORK/site2" '.trackers = [{root: $s, project: "docks"}, {kind: "bare"}] | .observers.trackerRoots = [$o, $s, "/no/such/root"]' "$WORK/portfolio.json" > "$WORK/j" && cp "$WORK/j" "$WORK/portfolio.json"
python3 "$ROOT/collectors/portfolio/collect.py" --config "$WORK/portfolio.json" --output "$WORK/snapshot.json" >/dev/null && render "$OUT" >/dev/null || fail "PART D · observed trackers"
has '| observed | Quay wall | ⛔ blocked |' "PART D · a tracker only an observer reads"
[ "$(grep -c 'Quay wall' "$PAGE")" = 1 ] && [ "$(grep -c '| Dock gates |' "$PAGE")" = 1 ] || fail "PART D · one loop is listed twice"
! grep -qF 'Not to be read' "$PAGE" || fail "PART D · a Git folder was read"
has 'tracker root not found: /no/such/root' "PART D · an observed root that is gone"
has 'names no root' "PART D · a tracker entry without a root"
has '- **orchard** `12-prune` chief run awaiting approval, ' "PART D · a tasklist parked for the operator"; has ': zone core' "PART D · why it is parked"
has '`14-root` chief run awaiting decision' "PART D · a tasklist that waits for a decision"
! grep -q '`13-graft` chief run' "$PAGE" || fail "PART D · a tasklist that a later run merged still waits"
[ ! -r /proc/self/ns/pid ] || has '| boxed | chief run | ? unknown: “in another container”' "PART D · a run in another container"
config "elsewhere/*.json" "$WORK/no-runs"
has 'elsewhere/*.json: no such file or folder' "PART D · a folder of run files that moved"
has 'Chief runs directory not found' "PART D · chief's own runs that are not where they were"
echo "  ok   PART D — a source that could not be read is named, not shown as quiet"

mkdir -p "$WORK/theirs/board-assets"; echo '# Mine' > "$WORK/theirs/README.md"; echo keep > "$WORK/theirs/board-assets/f"
render "$WORK/theirs" >/dev/null 2>&1 && fail "PART C · wrote over a page it did not generate"
[ "$(cat "$WORK/theirs/README.md" "$WORK/theirs/board-assets/f")" = "$(printf '# Mine\nkeep')" ] || fail "PART C · the refused directory was changed"
echo "  ok   PART C — somebody else's page is refused untouched"

echo "PORTFOLIO-BOARD PASS — one page from every repository's tracker, unknowns shown as unknown"
