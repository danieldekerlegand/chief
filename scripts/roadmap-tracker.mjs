#!/usr/bin/env node
// roadmap-tracker.mjs — renders a repo's roadmap state into its README as a progress tracker.
//
// Source of truth: .github/roadmap/roadmap.json (schemaVersion "chief.readme-tracker/v0").
// Output: .github/roadmap/*.svg (one segmented bar per wave + an overall bar) and the section of
// README.md between <!-- roadmap:start --> and <!-- roadmap:end -->. Never edit that section by hand:
// change the state with the commands below and re-render.
//
//   node scripts/roadmap-tracker.mjs                        render (README + SVGs)
//   node scripts/roadmap-tracker.mjs --check                exit 1 when README/SVGs are stale
//   node scripts/roadmap-tracker.mjs set <id> <status> [--note "..."]
//   node scripts/roadmap-tracker.mjs round <id> --score 7 [--blockers 0] [--majors 2] [--note "..."]
//   node scripts/roadmap-tracker.mjs loop <laneId> --status active [--item <id>] [--stage "..."]
//                                         [--round N] [--harness claude-code] [--machine "..."] [--summary "..."]
//   node scripts/roadmap-tracker.mjs shot <id> --before .github/roadmap/shots/<id>/a.jpg --after …/b.jpg [--caption "..."]
//   node scripts/roadmap-tracker.mjs add <id> --wave N --title "..." [--status todo] [--source "..."] [--category feature]
//
// Item status: todo | in-progress | review | decision | blocked | parked | done
// Loop status (chief.lane/v1 words): queued | active | paused | blocked | complete | incomplete | cancelled
// Zero dependencies; Node 18+. A copy of this file lives in each tracked repo; chief owns the original.

import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(process.env.ROADMAP_ROOT || join(dirname(fileURLToPath(import.meta.url)), '..'));
const STATE = join(ROOT, '.github/roadmap/roadmap.json');
const OUT = join(ROOT, '.github/roadmap');
const README = join(ROOT, 'README.md');
const START = '<!-- roadmap:start -->';
const END = '<!-- roadmap:end -->';

const ITEM_STATUSES = ['todo', 'in-progress', 'review', 'decision', 'blocked', 'parked', 'done'];
const LOOP_STATUSES = ['queued', 'active', 'paused', 'blocked', 'complete', 'incomplete', 'cancelled'];
const COLOR = {
  done: '#2da44e', 'in-progress': '#3b82f6', review: '#8250df', decision: '#d4a72c',
  blocked: '#cf222e', parked: '#afb8c1', todo: '#d0d7de',
};
const LOOP_ICON = { queued: '⏳', active: '▶', paused: '⏸', blocked: '⛔', complete: '✅', incomplete: '◐', cancelled: '✖' };

function die(msg) { console.error(`roadmap-tracker: ${msg}`); process.exit(2); }
function load() {
  if (!existsSync(STATE)) die(`no state file at ${STATE}`);
  const s = JSON.parse(readFileSync(STATE, 'utf8'));
  s.waves ??= []; s.items ??= []; s.loops ??= [];
  return s;
}
function save(s) { writeFileSync(STATE, JSON.stringify(s, null, 2) + '\n'); }
function nowIso() {
  const d = new Date(); const off = -d.getTimezoneOffset();
  const pad = (n) => String(Math.trunc(Math.abs(n))).padStart(2, '0');
  const local = new Date(d.getTime() + off * 60000).toISOString().slice(0, 19);
  return `${local}${off >= 0 ? '+' : '-'}${pad(off / 60)}:${pad(off % 60)}`;
}
function flag(args, name, fallback) {
  const i = args.indexOf(`--${name}`);
  return i >= 0 ? args[i + 1] : fallback;
}
function esc(t) { return String(t ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;'); }
function cell(t) { return String(t ?? '').replace(/\|/g, '\\|').replace(/\n/g, '<br>'); }

// ---------- SVG ----------
function bar(items, width) {
  const h = 18, gap = items.length > 60 ? 0 : 2, n = Math.max(items.length, 1);
  const w = (width - gap * (n - 1)) / n;
  let x = 0, rects = '';
  for (const it of items) {
    const fill = it.status === 'in-progress' ? 'url(#prog)' : COLOR[it.status] || COLOR.todo;
    rects += `<rect x="${x.toFixed(2)}" y="0" width="${Math.max(w, 0.5).toFixed(2)}" height="${h}" rx="2" fill="${fill}"><title>${esc(it.id)}: ${esc(it.status)}</title></rect>`;
    x += w + gap;
  }
  if (!items.length) rects = `<rect x="0" y="0" width="${width}" height="${h}" rx="2" fill="${COLOR.todo}"/>`;
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${h}" viewBox="0 0 ${width} ${h}">` +
    `<defs><pattern id="prog" width="8" height="8" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">` +
    `<rect width="8" height="8" fill="${COLOR['in-progress']}"/><rect width="4" height="8" fill="#93c5fd"/></pattern></defs>` +
    `${rects}</svg>\n`;
}

// ---------- Markdown ----------
function counts(items) {
  const c = Object.fromEntries(ITEM_STATUSES.map((k) => [k, 0]));
  for (const it of items) c[it.status] = (c[it.status] || 0) + 1;
  return c;
}
function scoreTrail(it) {
  if (!it.rounds?.length) return '';
  const trail = it.rounds.map((r) => (r.score ?? '–')).join(' → ');
  return ` · rounds ${trail}${it.target ? ` (target ${it.target})` : ''}`;
}
function fmtDate(iso) { return iso ? String(iso).slice(0, 16).replace('T', ' ') : ''; }

function render(s) {
  const files = {};
  const items = s.items;
  const c = counts(items);
  const total = items.length;
  files['overall.svg'] = bar(items, 640);
  for (const w of s.waves) files[`wave-${w.id}.svg`] = bar(items.filter((i) => String(i.wave) === String(w.id)), 220);
  const rel = '.github/roadmap';

  const L = [];
  L.push(START);
  L.push('<!-- Rendered from .github/roadmap/roadmap.json by scripts/roadmap-tracker.mjs; do not edit by hand. -->');
  L.push(`## ${s.title || 'Roadmap'}`);
  L.push('');
  if (s.lede) { L.push(s.lede); L.push(''); }
  const parts = ITEM_STATUSES.filter((k) => c[k]).map((k) => `${c[k]} ${k === 'decision' ? 'decision owed' : k}`);
  L.push(`**${c.done} of ${total} items done** — ${parts.join(' · ')}.${s.updated ? ` *Updated ${fmtDate(s.updated)}.*` : ''}`);
  L.push('');
  L.push(`<img src="${rel}/overall.svg" width="640" alt="${c.done} of ${total} items done">`);
  L.push('');
  L.push('*One segment per item: green done · striped blue in progress · purple in review · amber decision owed · red blocked · light grey parked · grey not started.*');
  L.push('');

  // Loops now
  const live = s.loops.filter((l) => !['complete', 'cancelled'].includes(l.status));
  L.push('### Where things stand');
  L.push('');
  if (live.length) {
    L.push('| Loop lane | Status | Working on | Round | Harness · machine | Updated | Latest |');
    L.push('|---|---|---|---|---|---|---|');
    for (const l of live) {
      L.push(`| ${cell(l.title || l.id)} | ${LOOP_ICON[l.status] || ''} ${l.status} | ${cell([l.item && '`' + l.item + '`', l.stage].filter(Boolean).join(' · '))} | ${l.round ?? ''} | ${cell([l.harness, l.machine].filter(Boolean).join(' · '))} | ${fmtDate(l.updatedAt)} | ${cell(l.summary)} |`);
    }
  } else {
    L.push(`*No loop is running on this repo.* ${s.nextUp ? `Next up: ${s.nextUp}` : ''}`.trim());
  }
  L.push('');
  const owed = items.filter((i) => i.status === 'decision');
  if (owed.length) {
    L.push('**Waiting on the operator:** ' + owed.map((i) => `\`${i.id}\` ${i.title}`).join(' · '));
    L.push('');
  }
  const recent = items.filter((i) => i.status === 'done' && i.doneAt).sort((a, b) => String(b.doneAt).localeCompare(String(a.doneAt))).slice(0, 5);
  if (recent.length) {
    L.push('**Recently done:** ' + recent.map((i) => `\`${i.id}\` (${String(i.doneAt).slice(0, 10)})`).join(' · '));
    L.push('');
  }

  // Waves
  L.push('| Wave | Theme | Focus | Progress |');
  L.push('|---|---|---|---|');
  for (const w of s.waves) {
    const wi = items.filter((i) => String(i.wave) === String(w.id));
    const d = wi.filter((i) => i.status === 'done').length;
    L.push(`| ${w.id} | ${cell(w.theme)} | ${cell(w.focus)} | <img src="${rel}/wave-${w.id}.svg" width="220" alt="${d} of ${wi.length}"> ${d} / ${wi.length} |`);
  }
  L.push('');

  // Shots
  const shots = items.flatMap((i) => (i.shots || []).map((sh) => ({ ...sh, id: i.id, title: i.title })));
  if (shots.length) {
    L.push('### Before / after');
    L.push('');
    for (const sh of shots.slice(-3).reverse()) {
      L.push(`**\`${sh.id}\`** — ${cell(sh.caption || sh.title)}`);
      L.push('');
      L.push('| Before | After |');
      L.push('|---|---|');
      L.push(`| ${sh.before ? `<img src="${sh.before}" width="400" alt="before">` : '—'} | ${sh.after ? `<img src="${sh.after}" width="400" alt="after">` : '—'} |`);
      L.push('');
    }
  }

  L.push('<details><summary><b>Every item, by wave</b></summary>');
  L.push('');
  L.push('| Wave | Item | What | Status | Category | Comes from |');
  L.push('|---|---|---|---|---|---|');
  for (const w of s.waves) {
    for (const i of items.filter((x) => String(x.wave) === String(w.id))) {
      const what = i.title + (i.note ? `<br>*${i.note}*` : '') + scoreTrail(i);
      L.push(`| ${w.id} | \`${i.id}\` | ${cell(what)} | ${i.status} | ${i.category || ''} | ${cell(i.source)} |`);
    }
  }
  L.push('');
  L.push('</details>');
  L.push('');
  L.push('*Loops: update `.github/roadmap/roadmap.json` with `node scripts/roadmap-tracker.mjs set|round|loop …`, re-render, and commit the state, the SVGs and this README together. `--check` fails when this section is stale.*');
  L.push(END);
  return { files, section: L.join('\n') };
}

function spliceReadme(text, section) {
  const a = text.indexOf(START), b = text.indexOf(END);
  if (a >= 0 && b > a) return text.slice(0, a) + section + text.slice(b + END.length);
  // First render: insert after the first H1 and the block that follows it (a status banner, a
  // tagline or the one-paragraph intro), so the title still opens the page.
  const lines = text.split('\n');
  let at = lines.findIndex((l) => /^# /.test(l));
  if (at < 0) return section + '\n\n' + text;
  let j = at + 1;
  while (j < lines.length && lines[j].trim() === '') j++;
  if (j < lines.length && !/^#/.test(lines[j])) { while (j < lines.length && lines[j].trim() !== '') j++; at = j - 1; }
  return [...lines.slice(0, at + 1), '', section, '', ...lines.slice(at + 1)].join('\n');
}

function doRender(check) {
  const s = load();
  for (const i of s.items) {
    if (!ITEM_STATUSES.includes(i.status)) die(`item ${i.id}: bad status "${i.status}"`);
    if (!s.waves.some((w) => String(w.id) === String(i.wave))) die(`item ${i.id}: unknown wave ${i.wave}`);
  }
  const ids = new Set();
  for (const i of s.items) { if (ids.has(i.id)) die(`duplicate item id ${i.id}`); ids.add(i.id); }
  const { files, section } = render(s);
  const readme = existsSync(README) ? readFileSync(README, 'utf8') : '';
  const next = spliceReadme(readme, section);
  let stale = next !== readme;
  for (const [f, body] of Object.entries(files)) {
    const p = join(OUT, f);
    if (!existsSync(p) || readFileSync(p, 'utf8') !== body) stale = true;
    if (!check) { mkdirSync(dirname(p), { recursive: true }); writeFileSync(p, body); }
  }
  if (check) { if (stale) { console.error('roadmap-tracker: README tracker is stale — run node scripts/roadmap-tracker.mjs'); process.exit(1); } return; }
  writeFileSync(README, next);
  const c = counts(s.items);
  console.log(`roadmap-tracker: ${c.done}/${s.items.length} done; README and ${Object.keys(files).length} SVGs written`);
}

const [cmd, ...args] = process.argv.slice(2);
if (!cmd || cmd === '--check' || cmd === 'render') doRender(cmd === '--check' || args.includes('--check'));
else if (cmd === 'set') {
  const [id, status] = args; const s = load();
  const it = s.items.find((i) => i.id === id) || die(`no item ${id}`);
  if (!ITEM_STATUSES.includes(status)) die(`status must be one of ${ITEM_STATUSES.join(', ')}`);
  it.status = status; if (status === 'done') it.doneAt ??= nowIso();
  const note = flag(args, 'note'); if (note) it.note = note;
  s.updated = nowIso(); save(s); doRender(false);
} else if (cmd === 'round') {
  const [id] = args; const s = load();
  const it = s.items.find((i) => i.id === id) || die(`no item ${id}`);
  const r = { at: nowIso() };
  for (const k of ['score', 'blockers', 'majors']) { const v = flag(args, k); if (v !== undefined) r[k] = Number(v); }
  const note = flag(args, 'note'); if (note) r.note = note;
  (it.rounds ??= []).push(r);
  if (it.status === 'todo') it.status = 'in-progress';
  s.updated = nowIso(); save(s); doRender(false);
} else if (cmd === 'loop') {
  const [id] = args; const s = load();
  let l = s.loops.find((x) => x.id === id);
  if (!l) { l = { id }; s.loops.push(l); }
  for (const k of ['status', 'item', 'stage', 'harness', 'machine', 'summary', 'title']) { const v = flag(args, k); if (v !== undefined) l[k] = v; }
  const rd = flag(args, 'round'); if (rd !== undefined) l.round = Number(rd);
  if (l.status && !LOOP_STATUSES.includes(l.status)) die(`loop status must be one of ${LOOP_STATUSES.join(', ')}`);
  l.updatedAt = nowIso(); s.updated = l.updatedAt; save(s); doRender(false);
} else if (cmd === 'shot') {
  // Paths are repo-relative (commit the JPEG/PNG under .github/roadmap/shots/<id>/, ≤1400 px wide).
  const [id] = args; const s = load();
  const it = s.items.find((i) => i.id === id) || die(`no item ${id}`);
  const sh = { before: flag(args, 'before'), after: flag(args, 'after'), caption: flag(args, 'caption', ''), at: nowIso() };
  if (!sh.before && !sh.after) die('--before and/or --after required');
  (it.shots ??= []).push(sh); s.updated = sh.at; save(s); doRender(false);
} else if (cmd === 'add') {
  const [id] = args; const s = load();
  if (s.items.some((i) => i.id === id)) die(`item ${id} exists`);
  const it = { wave: flag(args, 'wave') ?? die('--wave required'), id, title: flag(args, 'title') ?? die('--title required'),
    status: flag(args, 'status', 'todo'), category: flag(args, 'category', 'feature'), source: flag(args, 'source', '') };
  if (!isNaN(Number(it.wave))) it.wave = Number(it.wave);
  s.items.push(it); s.updated = nowIso(); save(s); doRender(false);
} else die(`unknown command ${cmd}`);
