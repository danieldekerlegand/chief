#!/usr/bin/env bash
# test/track-sync.sh — `chief track link` and `chief track sync`: items, GitHub issues and a Projects board.
#
# Two sides hold the same thing and both may change, so what matters is what is NOT taken over: an unlabelled
# issue is nobody's business, nothing on GitHub makes an item done, and a rehearsal sends nothing. The `gh` here
# keeps issues and a board in a file and refuses any call GitHub does not have.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; . "$ROOT/test/lib.sh"
command -v node >/dev/null || { echo "track-sync: SKIPPED — needs node"; exit 0; }
WORK="$(mktemp -d)"; trap 'rm -rf "$WORK"' EXIT
fail() { echo "TRACK-SYNC FAIL: $*" >&2; [ ! -f "$WORK/said" ] || sed 's/^/  | /' "$WORK/said" >&2; exit 1; }
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t GH_REPO=o/r DB="$WORK/db.json"
unset GITHUB_ACTIONS GH_HOST

mkdir -p "$WORK/bin"; cat > "$WORK/bin/gh" <<'JS'
#!/usr/bin/env node
const fs = require('fs'), a = process.argv.slice(2), db = JSON.parse(fs.readFileSync(process.env.DB));
const method = a[a.indexOf('--method') + 1], body = a.includes('--input') ? JSON.parse(fs.readFileSync(0)) : null, url = new URL('http://x/' + a[3]);
const path = `${method} ${url.pathname.slice(1)}`, q = url.searchParams, refuse = (text) => { console.error(`gh: ${text}`); process.exit(1); };
if (a[0] !== 'api' || a[2] !== 'github.com') refuse('not a call to github.com');
if (method !== 'GET') db.sent.push({ path, body });
const done = (x) => { fs.writeFileSync(process.env.DB, JSON.stringify(db)); console.log(a.includes('--jq') ? x.map((y) => JSON.stringify(y)).join('\n') : JSON.stringify(x)); process.exit(); };
if (db.refuse && path.includes(db.refuse)) refuse('Forbidden (HTTP 403)');
const issue = (n) => db.issues.find((i) => i.number === Number(n)) ?? refuse('Not Found (HTTP 404)');
let m;
if (path === 'GET repos/o/r/issues') { const all = db.issues.filter((i) => i.labels.some((l) => l.name === q.get('labels')) && (q.get('state') === 'all' || i.state === 'open')), n = Number(q.get('per_page')); done(all.slice((q.get('page') - 1) * n, q.get('page') * n)); }
if (path === 'POST repos/o/r/issues') { const i = { number: 1000 + db.issues.length, state: 'open', ...body, labels: body.labels.map((name) => ({ name })) }; db.issues.push(i); done(i); }
if ((m = path.match(/^(GET|PATCH) repos\/o\/r\/issues\/(\d+)$/))) done(Object.assign(issue(m[2]), body));
const home = `orgs/${db.org}/projectsV2/7`;
if (path === `GET ${home}/fields`) done([{ id: 1, name: 'Title', data_type: 'title' }, { id: 5, name: 'Status', data_type: 'single_select', options: db.columns.map((c) => ({ id: `o-${c}`, name: { raw: c, html: c } })) }]);
if (path === `GET ${home}/items`) { if (q.get('fields') !== '5') refuse('the Status was not asked for'); done(db.cards.map((c) => ({ id: c.id, content_type: 'Issue', content: { html_url: `https://github.com/${c.repo ?? 'o/r'}/issues/${c.number}` }, fields: [{ id: 5, name: 'Status', value: c.column && { id: `o-${c.column}`, name: { raw: c.column } } }] }))); }
if (path === `POST ${home}/items`) { if (body.type !== 'Issue' || body.owner !== 'o' || body.repo !== 'r') refuse('Validation Failed (HTTP 422)'); const c = { id: 50 + db.cards.length, number: issue(body.number).number }; db.cards.push(c); done({ id: c.id, content_type: 'Issue' }); }
if ((m = path.match(/^PATCH orgs\/acme\/projectsV2\/7\/items\/(\d+)$/))) { const c = db.cards.find((x) => x.id === Number(m[1])), [f] = body.fields; if (f.id !== 5 || !db.columns.includes(f.value.slice(2))) refuse('Validation Failed (HTTP 422)'); c.column = f.value.slice(2); done({ id: c.id }); }
refuse(`Not Found (HTTP 404): ${path}`);
JS
chmod +x "$WORK/bin/gh"
echo '{"issues": [], "cards": [], "columns": ["Todo", "In Progress", "Done"], "org": "acme", "sent": []}' > "$DB"
REPO="$WORK/repo"; mkdir -p "$REPO"; cd "$REPO"; git init -q -b main; printf '# R\n' > README.md
track() { PATH="$WORK/bin:$PATH" "$ROOT/bin/chief" track "$@" > "$WORK/said" 2>&1; }
said() { grep -qF -- "$1" "$WORK/said"; }
db() { jq -r "$1" "$DB"; }
change() { jq "$1" "$DB" > "$DB.new" && mv "$DB.new" "$DB"; }
state() { jq -r "$1" .github/roadmap/roadmap.json; }
at() { state ".items[] | select(.id == \"$1\") | $2"; }
quiet_sync() { change '.sent = []'; track sync || fail "$1"; [ "$(db '.sent | length')" = 0 ] && git diff --quiet || fail "$1: a second sync still had something to do: $(db .sent)"; }
save() { git add -A; git commit -qm s; }
track init || fail "init"; track add one --wave 1 --title "First @sam" --note 'by @sam, see #3 <!-- /chief track item --> `<!-- /chief track item -->`'; track add two --wave 1 --title Two; track add three --wave 1 --title Three; save

# ── A · link ────────────────────────────────────────────────────────────────
track link one --dry-run && [ "$(db '.sent | length')" = 0 ] && git diff --quiet || fail "A · a rehearsal sent or wrote something"
track link one && said 'one is https://github.com/o/r/issues/1000' && [ "$(at one .extensions.github.issue)" = 1000 ] || fail "A · a new issue"
Z="$(printf '\342\200\213')"; db '.issues[0].body' | head -1 | grep -qxF '<!-- chief track item one -->' && db '.issues[0].body' | grep -qF "by @${Z}sam, see #${Z}3" || fail "A · its text: $(db '.issues[0].body')"
[ "$(db '.issues[0].body' | grep -c '<!-- /chief track item')" = 1 ] || fail "A · a note ended the part that sync rewrites"
track link one && said already && [ "$(db '.issues | length')" = 1 ] || fail "A · linked twice"
git checkout -q .; track link one && [ "$(at one .extensions.github.issue)" = 1000 ] && [ "$(db '.issues | length')" = 1 ] || fail "A · the state was lost, and a second issue made"
change '.issues += [{number: 5, state: "open", title: "Old", body: "mine", labels: []}, {number: 6, state: "open", title: "PR", labels: [{name: "roadmap"}], pull_request: {}}]'
track link two --issue 6 && fail "A · a pull request was taken for an issue"; track link two --issue 77 && fail "A · an issue that is not there"
track link two --issue 1000 && fail "A · two items on one issue"; track link nobody && fail "A · an unknown item"
track link two --issue 5 && [ "$(at two .extensions.github.issue)" = 5 ] || fail "A · an issue that exists"
save; quiet_sync "A · nothing changed"
echo "  ok   A — an item gets one issue, however often it is asked for, and a refused link changes nothing"

# ── B · in: a labelled issue is an item ─────────────────────────────────────
change '.issues += [range(100; 205) | {number: ., state: "closed", title: "old", body: null, labels: [{name: "roadmap"}]}]
  | .issues += [{number: 300, state: "open", title: " Crash\non start ", body: null, labels: [{name: "roadmap"}, {name: "Bug"}]}, {number: 301, state: "open", title: "Not ours", labels: [{name: "bug"}]},
                {number: 302, state: "open", title: "Of another tracker", body: "<!-- chief track item app/x -->", labels: [{name: "roadmap"}]}]'
track sync --dry-run && said '#300 is new here' && git diff --quiet || fail "B · a rehearsal"
track sync && [ "$(state '[.items[-1] | .id, .status, .category, .title, .source, .extensions.github.issue] | join("|")')" = 'issue-300|todo|fix|Crash on start|https://github.com/o/r/issues/300|300' ] || fail "B · a new item: $(state '.items[-1]')"
[ "$(state '.items | length')" = 4 ] || fail "B · took in what is not labelled, closed, a pull request, or another tracker's"
save; quiet_sync "B · taken in"; track --check || fail "B · the section is stale"
echo "  ok   B — a labelled open issue becomes an item once, and no other does"

# ── C · out: the issue follows ──────────────────────────────────────────────
change '(.issues[] | select(.number == 1000)).body |= (gsub("\n"; "\r\n") + "\r\n\r\nA person wrote this.")'; quiet_sync "C · line ends of a browser"
track round one --score 9; track set one done; track set two done; change '.sent = []'; track sync || fail "C · done"
db '.issues[] | select(.number == 1000) | "\(.state) \(.state_reason) \(.body)"' > "$WORK/one"
grep -q '^closed completed' "$WORK/one" && grep -q '^\*\*done\*\* · rounds 9' "$WORK/one" && grep -q '^A person wrote this' "$WORK/one" || fail "C · the issue of a done item: $(cat "$WORK/one")"
[ "$(db '.issues[] | select(.number == 5) | "\(.state) \(.body)"')" = 'closed mine' ] || fail "C · an issue that a person wrote was rewritten"
[ "$(db '[.sent[].path] | unique | length')" = 2 ] || fail "C · it wrote to other issues: $(db .sent)"
change '(.issues[] | select(.number == 300)).state = "closed"'; save; track sync && said 'issue-300: #300 is closed, and it is todo here' && [ "$(at issue-300 .status)" = todo ] && [ "$(db '.issues[] | select(.number == 300).state')" = closed ] || fail "C · a closed issue decided over an item"
change '(.issues[] | select(.number == 300)).state = "open"'
echo "  ok   C — the issue says what the item is, keeps what people wrote, and does not decide what is done"

# ── D · the board ───────────────────────────────────────────────────────────
jq '.extensions.github = {board: "acme/7"}' .github/roadmap/roadmap.json > "$WORK/s" && cp "$WORK/s" .github/roadmap/roadmap.json; track; save
col() { db ".cards[] | select(.number == $1 and .repo == null) | .column"; }
change '.cards = [{id: 49, number: 300, repo: "o/other", column: "Done"}]'; track sync --dry-run && [ "$(db '.cards | length')" = 1 ] || fail "D · a rehearsal"
track sync && [ "$(col 1000) $(col 5) $(col 300)" = 'Done Done Todo' ] || fail "D · the cards: $(db .cards)"
save; quiet_sync "D · all in place"
change '(.cards[] | select(.number == 300 and .repo == null)).column = "In Progress"'; track sync --dry-run && [ "$(at issue-300 .status)" = todo ] || fail "D · a rehearsal took a move"
track sync && said 'moved to In Progress, so it is in-progress (was todo)' && [ "$(at issue-300 .status)" = in-progress ] || fail "D · a person's move"
save; quiet_sync "D · the move is taken"
track set issue-300 review; save; quiet_sync "D · no column of its own"
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Done"'; track sync && said 'chief track set issue-300 done' && [ "$(at issue-300 .status) $(col 300)" = 'review Done' ] || fail "D · a board made an item done, or was overruled in silence"
track set issue-300 todo; change '.columns += ["Backlog"] | (.cards[] | select(.number == 300 and .repo == null)).column = "In Progress"'; track sync; save
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Backlog"'; track sync && said 'is in Backlog, and it stays todo here' && [ "$(col 300)" = Backlog ] || fail "D · a column that is no status"
track set issue-300 blocked; track sync && said 'the tracker decides' && [ "$(at issue-300 .status) $(col 300)" = 'blocked In Progress' ] || fail "D · both sides changed"
change '.columns += ["Blocked"]'; track sync && [ "$(col 300)" = Blocked ] || fail "D · a column of its own"
echo "  ok   D — cards follow the items, a person's move is taken, and done stays the operator's"

# ── E · refusals ────────────────────────────────────────────────────────────
save; change '.refuse = "/projectsV2/"'; track set three review; track link three; track sync && fail "E · a refused board passed"
said 'the board acme/7 was left out: gh: Forbidden' && [ "$(at three .status)" = review ] || fail "E · the reason"
change '.refuse = "PATCH repos"'; track set three done; track sync && fail "E · a refused edit passed"; said 'Forbidden' && [ "$(col 1111)" = Done ] || fail "E · one refusal stopped the rest: $(db .cards)"
change 'del(.refuse) | .issues |= map(select(.number != 5))'; track sync && fail "E · an issue that is gone passed"; said 'two: #5: gh: Not Found' || fail "E · an issue that is gone"
change '.refuse = "GET repos/o/r/issues"'; cp .github/roadmap/roadmap.json "$WORK/s"; track sync && fail "E · nothing could be read, and it passed"; cmp -s "$WORK/s" .github/roadmap/roadmap.json || fail "E · a sync that read nothing wrote the state"; change 'del(.refuse)'
for bad in '{"board": "acme"}' '{"label": "a,b"}' '{"wave": 9}'; do jq --argjson g "$bad" '.extensions.github = $g' "$WORK/s" > .github/roadmap/roadmap.json; track sync && fail "E · accepted: $bad"; said extensions.github || fail "E · which setting: $bad"; done
cp "$WORK/s" .github/roadmap/roadmap.json; track sync x && fail "E · an argument it does not take"
# A loop reports while GitHub is asked: what it wrote stays.
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Todo"'; printf '#!/bin/sh\n[ -e "%s/once" ] || { touch "%s/once"; PATH="%s/bin:$PATH" "%s/bin/chief" track loop lane --status active >/dev/null; }\nexec "%s/bin/gh" "$@"\n' "$WORK" "$WORK" "$WORK" "$ROOT" "$WORK" > "$WORK/slow"; mkdir -p "$WORK/late"; mv "$WORK/slow" "$WORK/late/gh"; chmod +x "$WORK/late/gh"
PATH="$WORK/late:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1 || true; [ "$(state '.loops[0].id') $(at issue-300 .status)" = 'lane todo' ] || fail "E · a report made meanwhile was lost: $(state .loops)"
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Blocked"'; rm "$WORK/once"; sed -i.bak 's/loop lane --status active/set issue-300 review/' "$WORK/late/gh"
PATH="$WORK/late:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1 || true; [ "$(at issue-300 .status)" = review ] || fail "E · a status set meanwhile was overruled"
change '(.cards[] | select(.number == 1000)).column = "In Progress"'; track sync || true; [ "$(at one '"\(.status) \(.doneAt)"')" = 'in-progress null' ] || fail "E · an item taken back from done keeps its day"
echo "  ok   E — a refusal is said and stops nothing else, and nobody's report is lost"
echo "TRACK-SYNC PASS — items, issues and a board agree both ways, and only the operator makes an item done"
