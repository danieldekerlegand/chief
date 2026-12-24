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
const path = `${method} ${url.pathname.slice(1).replace('repos/o/renamed', 'repos/o/r')}`, q = url.searchParams, refuse = (text) => { console.error(`gh: ${text}`); process.exit(1); };
if (a[0] !== 'api' || a[2] !== 'github.com') refuse('not a call to github.com');
if (method !== 'GET') db.sent.push({ path, body });
const done = (x) => { fs.writeFileSync(process.env.DB, JSON.stringify(db)); console.log(a.includes('--jq') ? x.map((y) => JSON.stringify(y)).join('\n') : JSON.stringify(x)); process.exit(); };
if (db.limit && method !== 'GET') { fs.writeFileSync(process.env.DB, JSON.stringify(db)); refuse('You have exceeded a secondary rate limit (HTTP 403)'); }
if (db.refuse && path.includes(db.refuse)) refuse('Forbidden (HTTP 403)');
// GitHub answers to an old name of a repository, always with the new one.
const name = db.name ?? 'o/r'; for (const i of db.issues) i.html_url = `https://github.com/${i.now ?? `${name}/${i.pull_request ? 'pull' : 'issues'}/${i.number}`}`;
// One that was transferred is answered with what it became.
const issue = (n) => { const i = db.issues.find((x) => x.number === Number(n)) ?? refuse('Not Found (HTTP 404)'); return i.now ? { ...i, number: Number(i.now.split('/').pop()) } : i; };
let m;
if (path === 'GET repos/o/up') done({ full_name: 'o/up' });
if (path === 'GET repos/o/r') done({ full_name: name, default_branch: 'main' });
if (path === 'GET repos/o/r/commits/main') done({ sha: db.head ?? require('child_process').execSync('git rev-parse HEAD').toString().trim() });
if (path === 'GET repos/o/r/commits/lane/a') done({ sha: db.head });
if ((m = path.match(/^GET repos\/o\/r\/collaborators\/(\w+)\/permission$/))) { if (m[1] === 'stranger') done({ permission: 'read' }); done({ permission: 'write' }); }
if (path === 'GET repos/o/r/issues') { const all = db.issues.filter((i) => i.labels.some((l) => l.name === q.get('labels')) && (q.get('state') === 'all' || i.state === 'open')), n = Number(q.get('per_page')); done(all.slice((q.get('page') - 1) * n, q.get('page') * n)); }
if (path === 'POST repos/o/r/issues') { const i = { number: 1000 + db.issues.length, state: 'open', user: { type: 'User', login: 'me' }, ...body, labels: db.nolabels ? [] : body.labels.map((name) => ({ name })) }; const shown = { ...i, labels: i.labels.map((l) => ({ name: l.name.toUpperCase() })) }; db.issues.push(i); done(shown); }
if ((m = path.match(/^(GET|PATCH) repos\/o\/r\/issues\/(\d+)$/))) done(Object.assign(issue(m[2]), body));
const home = `${db.owner ?? 'orgs'}/acme/projectsV2/7`;
if (path === `GET ${home}/fields`) done([{ id: 1, name: 'Title', data_type: 'title' }, { id: 5, name: 'Status', data_type: 'single_select', options: db.columns.map((c) => ({ id: `o-${c}`, name: { raw: c, html: c } })) }]);
if (path === `GET ${home}/items`) { if (q.get('fields') !== '5') refuse('the Status was not asked for'); done(db.cards.slice(0, a.includes('--paginate') ? undefined : 2).map((c) => ({ id: c.id, content_type: 'Issue', archived_at: c.archived ?? null, content: { html_url: `https://github.com/${c.repo ?? name}/issues/${c.number}` }, fields: [{ id: 5, name: 'Status', value: c.column && { id: `o-${c.column}`, name: { raw: c.column } } }] }))); }
if (path === `POST ${home}/items`) { if (body.type !== 'Issue' || body.owner !== 'o' || `o/${body.repo}` !== name) refuse('Validation Failed (HTTP 422)'); const c = { id: 50 + db.cards.length, number: issue(body.number).number }; db.cards.push(c); done({ id: c.id, content_type: 'Issue' }); }
if ((m = path.match(/^PATCH \w+\/acme\/projectsV2\/7\/items\/(\d+)$/))) { const c = db.cards.find((x) => x.id === Number(m[1])), [f] = body.fields; if (f.id !== 5 || !db.columns.includes(f.value.slice(2))) refuse('Validation Failed (HTTP 422)'); c.column = f.value.slice(2); done({ id: c.id }); }
refuse(`Not Found (HTTP 404): ${path}`);
JS
chmod +x "$WORK/bin/gh"
echo '{"issues": [], "cards": [], "columns": ["Todo", "In Progress", "Done"], "sent": []}' > "$DB"
REPO="$WORK/repo"; mkdir -p "$REPO"; cd "$REPO"; git init -q -b main; printf '# R\n' > README.md
track() { PATH="$WORK/bin:$PATH" "$ROOT/bin/chief" track "$@" > "$WORK/said" 2>&1; }
said() { grep -qF -- "$1" "$WORK/said"; }
db() { jq -r "$1" "$DB"; }
change() { jq "$1" "$DB" > "$DB.new" && mv "$DB.new" "$DB"; }
state() { jq -r "$1" .github/roadmap/roadmap.json; }
at() { state ".items[] | select(.id == \"$1\") | $2"; }
quiet_sync() { change '.sent = []'; track sync || fail "$1"; [ "$(db '.sent | length')" = 0 ] && git diff --quiet || fail "$1: a second sync still had something to do: $(db .sent)"; }
save() { git add -A; git commit -q --allow-empty -m s; }
track init || fail "init"; track link x && fail "an unknown item"; track add x --wave 1 --title X; track link x && fail "nothing committed"; said 'commit and push first' || fail "nothing committed: the reason"; rm -rf .github scripts; printf '# R\n' > README.md; track init; track add one --wave 1 --title "First @sam" --note 'by @sam, see #3 <!-- /chief track item --> `<!-- /chief track item -->`'; track add two --wave 1 --title Two; track add three --wave 1 --title Three; save

# ── A · link ────────────────────────────────────────────────────────────────
track link one --dry-run && [ "$(db '.sent | length')" = 0 ] && git diff --quiet || fail "A · a rehearsal sent or wrote something"
track link one && said 'one is https://github.com/o/r/issues/1000' && ! said 'did not let you' && [ "$(at one .extensions.github.issue)" = https://github.com/o/r/issues/1000 ] || fail "A · a new issue"
Z="$(printf '\342\200\213')"; db '.issues[0].body' | head -1 | grep -qxF '<!-- chief track item one -->' && db '.issues[0].body' | grep -qF "by @${Z}sam, see #${Z}3" || fail "A · its text: $(db '.issues[0].body')"
[ "$(db '.issues[0].body' | grep -c '<!-- /chief track item')" = 1 ] || fail "A · a note ended the part that sync rewrites"
track link one && said already && [ "$(db '.issues | length')" = 1 ] || fail "A · linked twice"
git checkout -q .; track link one && [ "$(at one .extensions.github.issue)" = https://github.com/o/r/issues/1000 ] && [ "$(db '.issues | length')" = 1 ] || fail "A · the state was lost, and a second issue made"
# Two at once, and somebody who may not label.
touch .git/roadmap-tracker.lock; track link three & sleep 1.5; [ "$(db '.issues | length')" = 1 ] || fail "A · it asks GitHub while another writes, so two at once open two issues"
rm .git/roadmap-tracker.lock; wait; [ "$(db '.issues | length')" = 2 ] || fail "A · it never went on"
change '.nolabels = true'; track link two && said 'did not let you label #1002' || fail "A · a label that was dropped"; change '.issues |= .[:1] | del(.nolabels)'; git checkout -q .; track link one
change '.issues += [{number: 5, state: "open", title: "Old", body: "mine", labels: []}, {number: 6, state: "open", title: "PR", labels: [{name: "roadmap"}], pull_request: {}}]'
track link two --issue 6 && fail "A · a pull request was taken for an issue"; track link two --issue 77 && fail "A · an issue that is not there"
track link two --issue 1000 && fail "A · two items on one issue"; track link nobody && fail "A · an unknown item"
track link two --issue 5 && [ "$(at two .extensions.github.issue)" = https://github.com/o/r/issues/5 ] || fail "A · an issue that exists"
save; quiet_sync "A · nothing changed"
# GitHub takes 256 characters in a title; a fence in a note stays inside its own part.
track add long --wave 1 --title "$(printf 'x%.0s' $(seq 300))" --note '~~~ not a fence'; track link long --dry-run; track link long && [ "$(db '.issues[-1].title | length')" = 251 ] && db '.issues[-1].body' | grep -q '^\*\*todo\*\*<br>~~~ not' || fail "A · a long title, or a fence: $(db '.issues[-1]')"
change '.issues |= .[:-1]'; git checkout -q .
echo "  ok   A — an item gets one issue, however often it is asked for, and a refused link changes nothing"

# ── B · in: a labelled issue is an item ─────────────────────────────────────
change '.issues += [range(100; 205) | {number: ., state: "closed", title: "old", body: null, labels: [{name: "roadmap"}]}]
  | .issues += [{number: 300, state: "open", title: " Crash\non ![start](x) ", body: null, labels: [{name: "roadmap"}, {name: "Bug"}]}, {number: 301, state: "open", title: "Not ours", labels: [{name: "bug"}]},
                {number: 304, state: "open", title: "A copy", body: "<!-- chief track item one -->", user: {login: "writer"}, labels: [{name: "roadmap"}]}, {number: 302, state: "open", title: "Of another tracker", body: "<!-- chief track item app/x -->", user: {login: "writer"}, labels: [{name: "roadmap"}]}]'
track sync --dry-run && said '#300 is new here' && git diff --quiet || fail "B · a rehearsal"
track sync && [ "$(state '[.items[-1] | .id, .status, .category, .title, .source, .extensions.github.issue] | join("|")')" = 'issue-300|todo|fix|Crash on ![start] (x)|https://github.com/o/r/issues/300|https://github.com/o/r/issues/300' ] || fail "B · a new item: $(state '.items[-1]')"
[ "$(state '.items | length')" = 4 ] || fail "B · took in what is not labelled, closed, a pull request, or another tracker's"
save; quiet_sync "B · taken in"
# Anyone can write the line that marks an item's issue. Only somebody who may write here means it.
change '.issues += [{number: 303, state: "open", title: "Mine now", body: "<!-- chief track item three -->", user: {login: "stranger"}, labels: [{name: "roadmap"}]}]'
change '.refuse = "collaborators"'; sed -i.bak "s/refuse('Forbidden (HTTP 403)')/refuse('Bad gateway (HTTP 502)')/" "$WORK/bin/gh"; track sync && fail "B · an unanswered question passed for a no"; git diff --quiet && said 'cannot tell whether' || fail "B · the reason"; mv "$WORK/bin/gh.bak" "$WORK/bin/gh"; change 'del(.refuse)'
track sync && said '#302 is left out' && said '#304 is left out: one has another issue' && [ "$(at three .extensions)" = null ] && [ "$(at issue-303 .title)" = 'Mine now' ] || fail "B · a stranger took over an item"
track link three --issue 303 && fail "B · an issue that is another item's"
change '.issues |= map(select(.number != 303))'; git checkout -q .; track --check || fail "B · the section is stale"
echo "  ok   B — a labelled open issue becomes an item once, and no other does"

# ── C · out: the issue follows ──────────────────────────────────────────────
change '(.issues[] | select(.number == 1000)).body |= (gsub("\n"; "\r\n") + "\r\n\r\nA person wrote this.")'; quiet_sync "C · line ends of a browser"
change '(.issues[] | select(.number == 1000)).body |= "Above.\n\n" + .'
track round one --score 9; track set one done; track set two done; change '.sent = []'; track sync || fail "C · done"
db '.issues[] | select(.number == 1000) | "\(.state) \(.state_reason) \(.body)"' > "$WORK/one"
grep -q '^closed completed' "$WORK/one" && grep -q '^\*\*done\*\* · rounds 9' "$WORK/one" && grep -q '^closed completed Above\.' "$WORK/one" && grep -q '^A person wrote this' "$WORK/one" || fail "C · the issue of a done item: $(cat "$WORK/one")"
[ "$(db '.issues[] | select(.number == 5) | "\(.state) \(.body)"')" = 'closed mine' ] || fail "C · an issue that a person wrote was rewritten"
[ "$(db '[.sent[].path] | unique | length')" = 2 ] || fail "C · it wrote to other issues: $(db .sent)"
change '(.issues[] | select(.number == 300)).state = "closed"'; save; track sync && said 'issue-300: #300 is closed, and it is todo here' && [ "$(at issue-300 .status)" = todo ] && [ "$(db '.issues[] | select(.number == 300).state')" = closed ] || fail "C · a closed issue decided over an item"
change '(.issues[] | select(.number == 300)).state = "open"'
save; quiet_sync "C · done"; change '(.issues[] | select(.number == 1000)).state = "open"'; track sync && said '#1000 was opened again' && [ "$(db '.issues[] | select(.number == 1000).state')" = open ] || fail "C · a person opened it again, and was overruled"
track set one review; track sync; track set one done; track sync && [ "$(db '.issues[] | select(.number == 1000).state')" = closed ] || fail "C · done a second time"
change '(.issues[] | select(.number == 1000)).body |= sub("<!-- /chief track item -->"; "")'; track sync && said 'is not brought up to date' || fail "C · its end mark is gone"
change '(.issues[] | select(.number == 1000)).body |= "<!-- chief track item one -->\n<!-- /chief track item -->\n\n" + "A person wrote this."'; track sync; save
# Text that somebody adds while a sync runs. And two items that a merge left on one issue.
printf '#!/bin/sh\ncase "$4 $6" in "repos/o/r/collaborators/"*|"repos/o/r/issues/1000 GET") [ -e "%s/wrote" ] || { touch "%s/wrote"; jq '"'"'(.issues[] | select(.number == 1000)).body += " Meanwhile."'"'"' "$DB" > "$DB.w" && mv "$DB.w" "$DB"; } ;; esac\nexec "%s/bin/gh" "$@"\n' "$WORK" "$WORK" "$WORK" > "$WORK/gh-w"; mkdir -p "$WORK/while"; mv "$WORK/gh-w" "$WORK/while/gh"; chmod +x "$WORK/while/gh"
track round one --score 8; PATH="$WORK/while:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1; [ -e "$WORK/wrote" ] && db '.issues[] | select(.number == 1000).body' > "$WORK/one" && grep -q 'Meanwhile\.' "$WORK/one" && grep -q 'rounds 9 → 8' "$WORK/one" || fail "C · text written during a sync was lost: $(cat "$WORK/one")"
save; jq '(.items[] | select(.id == "three")) |= (.extensions = {github: {issue: "https://github.com/o/r/issues/5"}})' .github/roadmap/roadmap.json > "$WORK/s"; cp "$WORK/s" .github/roadmap/roadmap.json; change '.sent = []'
track sync && fail "C · two items on one issue passed"; said '#5 is the issue of two and three' && [ "$(db '.sent | length')" = 0 ] || fail "C · two items on one issue"; git checkout -q .
# In a fork or a copy the items come along, and their numbers are other people's issues.
jq '(.items[] | select(.id == "three")) |= (.status = "done" | .extensions = {github: {issue: "https://github.com/o/up/issues/301"}})' .github/roadmap/roadmap.json > "$WORK/s"; cp "$WORK/s" .github/roadmap/roadmap.json
change '.sent = []'; track sync && fail "C · an upstream issue passed"; said 'three is left as it is, for https://github.com/o/up/issues/301 is not its issue here: sync works on github.com/o/r' && [ "$(db '.sent | length')" = 0 ] || fail "C · it touched another issue: $(db .sent)"
sed -i.bak 's#github.com/o/up/issues/301#ghe.test/o/r/issues/301#' .github/roadmap/roadmap.json; rm .github/roadmap/roadmap.json.bak; track sync && fail "C · an issue on another host passed"; [ "$(db '.sent | length')" = 0 ] || fail "C · the same number on another host"
git checkout -q .; sed -i.bak 's/"id": "one"/"id": "uno"/' .github/roadmap/roadmap.json; rm .github/roadmap/roadmap.json.bak; track sync && said 'its text names another item' || fail "C · a renamed item"; git checkout -q .
# A transferred issue is answered with the one it became, whose number is somebody else's here.
change '.issues += [{number: 2, state: "open", title: "Precious", body: "precious", labels: []}, {number: 400, state: "open", title: "M", body: "", labels: []}]'
track link three --issue 400; change '(.issues[] | select(.number == 400)).now = "o/new/issues/2"'; track set three done; change '.sent = []'
track sync && fail "C · a transferred issue passed"; said 'https://github.com/o/r/issues/400 is not its issue here: it is https://github.com/o/new/issues/2 now' && [ "$(db '.issues[] | select(.number == 2) | "\(.state) \(.body)"')" = 'open precious' ] && [ "$(db '.sent | length')" = 0 ] || fail "C · it touched another issue: $(db .sent)"
track link two --issue 400 && fail "C · tied to a transferred issue"
track link three --issue none && said 'tied to no issue' && [ "$(at three .extensions)" = null ] || fail "C · untied"; track set three todo; change '.issues |= map(select(.number != 2 and .number != 400))'; save
echo "  ok   C — the issue says what the item is, keeps what people wrote, and does not decide what is done"

# ── D · the board ───────────────────────────────────────────────────────────
jq '.extensions.github = {board: "acme/7"}' .github/roadmap/roadmap.json > "$WORK/s" && cp "$WORK/s" .github/roadmap/roadmap.json; track; save
col() { db ".cards[] | select(.number == $1 and .repo == null) | .column"; }
change '.cards = [{id: 49, number: 300, repo: "o/other", column: "Done"}]'; track sync --dry-run && [ "$(db '.cards | length')" = 1 ] || fail "D · a rehearsal"
track sync && [ "$(col 1000) $(col 5) $(col 300)" = 'Done Done Todo' ] || fail "D · the cards: $(db .cards)"
track sync; save; quiet_sync "D · all in place"
change '(.cards[] | select(.number == 300 and .repo == null)).column = "In Progress"'; track sync --dry-run && [ "$(at issue-300 .status)" = todo ] || fail "D · a rehearsal took a move"
track sync && said 'its card is in In Progress, so it is in-progress (was todo)' && [ "$(at issue-300 .status)" = in-progress ] || fail "D · a person's move"
save; quiet_sync "D · the move is taken"
track set issue-300 review; track sync; save; quiet_sync "D · no column of its own"
move() { change "(.cards[] | select(.number == $1 and .repo == null)).column = \"$2\""; }
move 300 Done; track sync && said 'chief track set issue-300 done' && [ "$(at issue-300 .status) $(col 300)" = 'review Done' ] || fail "D · a board made an item done, or was overruled in silence"
move 300 Todo; track sync && said 'track set issue-300 todo' && [ "$(at issue-300 .status)" = review ] || fail "D · a reopened issue's card changed an item"
track set issue-300 todo; track sync; save; change '.columns += ["Later"]'
move 300 Later; track sync && said 'is in Later, and it stays todo here' && [ "$(col 300)" = Later ] || fail "D · a column that is no status"
track set issue-300 blocked; track sync && [ "$(at issue-300 .status) $(col 300)" = 'blocked In Progress' ] || fail "D · out of a column that is no status"
# The same column for both does not hide that the item changed.
save; track set issue-300 decision; move 300 Todo; track sync && said 'the tracker decides' && [ "$(at issue-300 .status) $(col 300)" = 'decision In Progress' ] || fail "D · a moved card beat an item that changed within its column"
change '.columns += ["Blocked"]'; track set issue-300 blocked; track sync && [ "$(col 300)" = Blocked ] || fail "D · a column of its own"
save; track link issue-300 --issue 300 && said already; track link issue-300 --issue none; track link issue-300 --issue 300; move 300 Todo; track sync && said 'the tracker decides' && [ "$(col 300)" = Blocked ] || fail "D · tied anew, it remembered what was agreed before"
# A card that a person placed before its issue was an item.
change '.issues += [{number: 310, state: "open", title: "Placed", labels: [{name: "roadmap"}]}, {number: 311, state: "open", title: "Finished", labels: [{name: "roadmap"}]}, {number: 312, state: "open", title: "Later", labels: [{name: "roadmap"}]}] | .cards += [{id: 92, number: 312, column: "Later"}, {id: 90, number: 310, column: "In Progress"}, {id: 91, number: 311, column: "Done"}]'
track sync && [ "$(at issue-310 .status) $(col 310) $(at issue-311 .status) $(col 311) $(at issue-312 .status) $(col 312)" = 'in-progress In Progress todo Done todo Later' ] || fail "D · a card that was there first: $(cat "$WORK/said")"
save; quiet_sync "D · cards that were left alone"; track set issue-312 review; track sync && [ "$(col 312) $(col 311)" = 'In Progress Done' ] || fail "D · left alone, it no longer followed its item"
change '.issues |= map(select(.number != 311 and .number != 312)) | .cards |= map(select(.number != 311 and .number != 312))'; jq '.items |= map(select(.id != "issue-311" and .id != "issue-312"))' .github/roadmap/roadmap.json > "$WORK/s"; cp "$WORK/s" .github/roadmap/roadmap.json; track; save
# Opened again, an issue takes its card out of Done on many boards. That undoes nothing here either.
move 1000 Todo; track sync && said 'track set one todo' && [ "$(at one .status) $(col 1000)" = 'done Todo' ] || fail "D · a board undid a done item"; save; quiet_sync "D · a board undid a done item"; move 1000 Done; track sync; save
# Archived, or taken off: it stays away until the item changes.
change '(.cards[] | select(.number == 1000)).archived = "2026-01-01" | .sent = []'; track set one review; track sync && said 'its card is archived, and stays so' && ! db '.sent[].path' | grep -q projectsV2 || fail "D · an archived card"
track set one done; track sync; save; change '.cards |= map(select(.number != 310))'; quiet_sync "D · a card that was put away"
track set issue-310 review; track sync && [ "$(col 310)" = 'In Progress' ] || fail "D · a card that was taken off never came back"
change '(.cards[] | select(.number == 1000)).archived = null'; save
# A board that puts new cards into its first column, a moment later.
track add late --wave 1 --title Late --status review; track link late; track sync; L="$(at late '.extensions.github.issue | split("/") | last')"; move "$L" Todo; save
track sync && said 'the board put its new card in Todo' && [ "$(at late .status) $(col "$L")" = 'review In Progress' ] || fail "D · a board's own rule was taken for a person: $(cat "$WORK/said")"
save; quiet_sync "D · a new card"; move "$L" Todo; track sync && [ "$(at late .status)" = todo ] || fail "D · later it is a person"; save
# Another board starts empty, and every item gets a card there.
cp "$DB" "$WORK/db7"; change '.cards = []'; jq '.extensions.github.board = "acme/8"' .github/roadmap/roadmap.json > "$WORK/s"; cp "$WORK/s" .github/roadmap/roadmap.json; sed -i.bak 's#/projectsV2/7`#/projectsV2/8`#' "$WORK/bin/gh"; sed 's#projectsV2..7#projectsV2\\/8#' "$WORK/bin/gh" > "$WORK/gh8"; cp "$WORK/gh8" "$WORK/bin/gh"
track sync && [ "$(db '.cards | length')" = 5 ] || fail "D · another board stayed empty: $(cat "$WORK/said")"; mv "$WORK/bin/gh.bak" "$WORK/bin/gh"; cp "$WORK/db7" "$DB"; git checkout -q .
# Another name for the repository, and a board with GitHub's other set of columns, owned by a person.
change '.name = "o/renamed" | .sent = []'; track sync && ! db '.sent[].path' | grep -q projectsV2 || fail "D · a renamed repository moved cards"
quiet_sync "D · a renamed repository"; change 'del(.name)'; track sync
change '.columns = ["Backlog", "Ready", "In progress", "In review", "Done"] | .owner = "users" | .cards |= map(.column |= ({"Todo": "Backlog", "In Progress": "In progress", "Blocked": "In progress"}[.] // .))'
track sync || fail "D · a person's board"; save; quiet_sync "D · a person's board"
track set issue-310 todo; track sync; track set issue-310 review; track sync; [ "$(col 310)" = 'In review' ] || fail "D · In review is review"; save
move 310 Backlog; track sync && [ "$(at issue-310 .status)" = todo ] || fail "D · Backlog is todo"
track set issue-300 todo; track sync; save; change '.columns = ["Todo", "In Progress", "Done", "Blocked"] | del(.owner) | .cards |= map(.column |= ({"Backlog": "Todo", "In progress": "In Progress", "In review": "In Progress"}[.] // .))'; track sync; save
echo "  ok   D — cards follow the items, a person's move is taken, and done stays the operator's"

# ── E · one branch, and up to date ─────────────────────────────────────────
git checkout -q -b lane/a; track sync --dry-run && fail "E · two branches may sync"; said 'sync runs on main, and this is lane/a' || fail "E · the reason"
track link two --issue 5 --dry-run || fail "E · link works on a branch"
jq '.extensions.github.branch = "lane/a"' .github/roadmap/roadmap.json > "$WORK/s"; cp "$WORK/s" .github/roadmap/roadmap.json; change ".head = \"$(git rev-parse HEAD)\""; track sync --dry-run || fail "E · the branch that was named"
git checkout -q .; git checkout -q main; change '.head = "0123456789012345678901234567890123456789"'; track sync && fail "E · a clone that is behind"; said 'pull first' || fail "E · the reason"; change 'del(.head)'
echo "  ok   E — sync runs on one branch that holds what GitHub has, and link on any"

# ── F · refusals ────────────────────────────────────────────────────────────
save; change '.refuse = "/projectsV2/"'; track set three review; track link three; track sync && fail "F · a refused board passed"
said 'the board acme/7 was left out: gh: Forbidden' && [ "$(at three .status)" = review ] || fail "F · the reason"
change '.refuse = "PATCH repos"'; track set three done; track sync && fail "F · a refused edit passed"; said 'Forbidden' && [ "$(col "$(at three '.extensions.github.issue | split("/") | last')")" = Done ] || fail "F · one refusal stopped the rest: $(db .cards)"
change 'del(.refuse) | .issues |= map(select(.number != 5))'; track sync && fail "F · an issue that is gone passed"; said 'two is left as it is, for https://github.com/o/r/issues/5 is not its issue here: gh: Not Found' || fail "F · an issue that is gone"
change '.refuse = "GET repos/o/r/issues"'; cp .github/roadmap/roadmap.json "$WORK/s"; track sync && fail "F · nothing could be read, and it passed"; cmp -s "$WORK/s" .github/roadmap/roadmap.json || fail "F · a sync that read nothing wrote the state"; change 'del(.refuse)'
cp "$DB" "$WORK/db"; change '.columns = ["Done"]'; track set late todo; track sync && fail "F · a board without a column passed"; said 'the board has no column for todo' || fail "F · no column: the reason"; cp "$WORK/db" "$DB"
for bad in '{"board": "acme"}' '{"label": "a,b"}' '{"wave": 9}'; do jq --argjson g "$bad" '.extensions.github = $g' "$WORK/s" > .github/roadmap/roadmap.json; track sync && fail "F · accepted: $bad"; said extensions.github || fail "F · which setting: $bad"; done
cp "$WORK/s" .github/roadmap/roadmap.json; jq '.items[0].status = "odd"' "$WORK/s" > .github/roadmap/roadmap.json; change '.sent = []'; track sync && fail "F · an unsound state passed"; [ "$(db '.sent | length')" = 0 ] && said 'status must be one of' || fail "F · an unsound state was sent"
cp "$WORK/s" .github/roadmap/roadmap.json; change '.refuse = "GET repos/o/r/issues/5"'; track sync && fail "F · an issue that could not be read"; said 'issues/5 could not be read: gh: Forbidden' || fail "F · a refusal passed for a lost issue"
change '.limit = true | .sent = []'; track set late blocked; track set one review; track sync && fail "F · a limit passed"; said 'run it again later' && [ "$(db '.sent | length')" -lt 2 ] || fail "F · it went on asking"; change 'del(.refuse, .limit)'
track sync x && fail "F · an argument it does not take"
# A loop reports while GitHub is asked: what it wrote stays.
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Todo"'; printf '#!/bin/sh\n[ -e "%s/once" ] || { touch "%s/once"; PATH="%s/bin:$PATH" "%s/bin/chief" track loop lane --status active >/dev/null; }\nexec "%s/bin/gh" "$@"\n' "$WORK" "$WORK" "$WORK" "$ROOT" "$WORK" > "$WORK/slow"; mkdir -p "$WORK/late"; mv "$WORK/slow" "$WORK/late/gh"; chmod +x "$WORK/late/gh"
PATH="$WORK/late:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1 || true; [ "$(state '.loops[0].id') $(at issue-300 .status)" = 'lane todo' ] || fail "F · a report made meanwhile was lost: $(state .loops)"
change '(.cards[] | select(.number == 300 and .repo == null)).column = "Blocked"'; rm "$WORK/once"; sed -i.bak 's/loop lane --status active/set issue-300 review/' "$WORK/late/gh"
PATH="$WORK/late:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1 || true; [ "$(at issue-300 .status)" = review ] || fail "F · a status set meanwhile was overruled"
rm "$WORK/once"; sed -i.bak 's/set issue-300 review/set late todo/' "$WORK/late/gh"; track set late done; PATH="$WORK/late:$PATH" "$ROOT/bin/chief" track sync > "$WORK/said" 2>&1 || true
[ "$(at late '"\(.status) \(.extensions.github.closed)"')" = 'todo null' ] || fail "F · an item taken up again meanwhile is noted as closed: $(at late .)"
echo "  ok   F — a refusal is said and stops nothing else, and nobody's report is lost"
echo "TRACK-SYNC PASS — items, issues and a board agree both ways, and only the operator makes an item done"
