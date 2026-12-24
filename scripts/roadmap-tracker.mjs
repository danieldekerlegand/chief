#!/usr/bin/env node
// roadmap-tracker.mjs — renders a repo's roadmap state into its README as a progress tracker.
//
// Source of truth: .github/roadmap/roadmap.json (schemaVersion "chief.readme-tracker/v1"; the contract
// is chief's packages/contracts/readme-tracker.schema.json). A "/v0" file has the same shape and becomes
// "/v1" the next time a command writes it.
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
// Zero dependencies; Node 18+. chief owns this file and other repos vendor it byte for byte: never edit a
// copy. `chief track <command>` runs chief's own, `chief track vendor` refreshes a repo's copy, and
// `chief track --check` fails when the copy has drifted.

import { readFileSync, writeFileSync, mkdirSync, existsSync, realpathSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(process.env.ROADMAP_ROOT || join(dirname(fileURLToPath(import.meta.url)), '..'));
const STATE = join(ROOT, '.github/roadmap/roadmap.json');
const OUT = join(ROOT, '.github/roadmap');
const README = join(ROOT, 'README.md');
const START = '<!-- roadmap:start -->';
const END = '<!-- roadmap:end -->';

const VERSIONS = ['chief.readme-tracker/v0', 'chief.readme-tracker/v1'];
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
  let s;
  try { s = JSON.parse(readFileSync(STATE, 'utf8')); } catch (e) { die(`${STATE} is not valid JSON: ${e.message}`); }
  if (!VERSIONS.includes(s.schemaVersion)) die(`schemaVersion is ${JSON.stringify(s.schemaVersion)}; this renderer reads ${VERSIONS.join(' and ')}`);
  s.waves ??= []; s.items ??= []; s.loops ??= [];
  return s;
}
// What would make the state unrenderable or contradict itself. Asked before every write as well as
// every render, so a refused command leaves the file as it was.
function assertSound(s) {
  const unique = (kind, ids) => ids.forEach((id, n) => { if (ids.indexOf(id) !== n) die(`duplicate ${kind} id ${id}`); });
  unique('wave', s.waves.map((w) => String(w.id)));
  unique('item', s.items.map((i) => i.id));
  unique('loop', s.loops.map((l) => l.id));
  for (const i of s.items) {
    if (!ITEM_STATUSES.includes(i.status)) die(`item ${i.id}: status must be one of ${ITEM_STATUSES.join(', ')}, not "${i.status}"`);
    if (!s.waves.some((w) => String(w.id) === String(i.wave))) die(`item ${i.id}: unknown wave ${i.wave}`);
  }
  for (const l of s.loops) {
    if (!LOOP_STATUSES.includes(l.status)) die(`loop ${l.id}: --status must be one of ${LOOP_STATUSES.join(', ')}, not "${l.status}"`);
    if (l.item && !s.items.some((i) => i.id === l.item)) die(`loop ${l.id}: no item ${l.item}`);
  }
}
function commit(s, at = nowIso()) {
  s.schemaVersion = VERSIONS.at(-1);
  s.updated = at;
  assertSound(s);
  writeFileSync(STATE, JSON.stringify(s, null, 2) + '\n');
  doRender(false);
}
function nowIso() {
  const d = new Date(); const off = -d.getTimezoneOffset();
  const pad = (n) => String(Math.trunc(Math.abs(n))).padStart(2, '0');
  const local = new Date(d.getTime() + off * 60000).toISOString().slice(0, 19);
  return `${local}${off >= 0 ? '+' : '-'}${pad(off / 60)}:${pad(off % 60)}`;
}
// parse(args, 'id', ['status', 'note']) → [id, {status, note}]. An option the command does not take, or
// one with no value, is refused: a silently dropped --blocker reads as a round with none.
function parse(args, positionals, options) {
  const found = [], flags = {};
  for (let i = 0; i < args.length; i++) {
    if (!args[i].startsWith('--')) { found.push(args[i]); continue; }
    const name = args[i].slice(2);
    if (!options.includes(name)) die(`unknown option --${name}${options.length ? ` (takes ${options.map((o) => `--${o}`).join(' ')})` : ''}`);
    if (i + 1 >= args.length) die(`--${name} needs a value`);
    flags[name] = args[++i];
  }
  const names = positionals.split(' ');
  if (found.length !== names.length) die(`expected ${names.map((n) => `<${n}>`).join(' ')}, got ${found.length ? found.join(' ') : 'nothing'}`);
  return [...found, flags];
}
function number(name, value, min, max = Infinity, whole = true) {
  const n = Number(value);
  if (value.trim() === '' || Number.isNaN(n) || n < min || n > max || (whole && !Number.isInteger(n))) {
    die(`--${name} must be a ${whole ? 'whole ' : ''}number ${max === Infinity ? `of ${min} or more` : `from ${min} to ${max}`}, not "${value}"`);
  }
  return n;
}
function item(s, id) { return s.items.find((i) => i.id === id) || die(`no item ${id}`); }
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
  assertSound(s);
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

const COMMANDS = {
  render(args) {
    if (args.some((a) => a !== '--check')) die(`render takes only --check, not ${args.join(' ')}`);
    doRender(args.includes('--check'));
  },
  set(args) {
    const [id, status, o] = parse(args, 'id status', ['note']);
    const s = load(), it = item(s, id);
    it.status = status;
    if (status === 'done') it.doneAt ??= nowIso(); else delete it.doneAt;
    if (o.note) it.note = o.note;
    commit(s);
  },
  round(args) {
    const [id, o] = parse(args, 'id', ['score', 'blockers', 'majors', 'note']);
    const s = load(), it = item(s, id), r = { at: nowIso() };
    if (o.score !== undefined) r.score = number('score', o.score, 1, 10, false);
    for (const k of ['blockers', 'majors']) if (o[k] !== undefined) r[k] = number(k, o[k], 0);
    if (o.note) r.note = o.note;
    (it.rounds ??= []).push(r);
    if (it.status === 'todo') it.status = 'in-progress';
    commit(s, r.at);
  },
  loop(args) {
    const [id, o] = parse(args, 'lane', ['status', 'item', 'stage', 'round', 'harness', 'machine', 'summary', 'title']);
    const s = load();
    let l = s.loops.find((x) => x.id === id);
    if (!l) { l = { id }; s.loops.push(l); }
    if (o.round !== undefined) o.round = number('round', o.round, 0);
    Object.assign(l, o, { updatedAt: nowIso() });
    commit(s, l.updatedAt);
  },
  shot(args) {
    // Paths are repo-relative (commit the JPEG/PNG under .github/roadmap/shots/<id>/, ≤1400 px wide).
    const [id, o] = parse(args, 'id', ['before', 'after', 'caption']);
    const s = load(), it = item(s, id);
    if (!o.before && !o.after) die('--before and/or --after required');
    for (const k of ['before', 'after']) if (o[k] && !existsSync(join(ROOT, o[k]))) die(`--${k}: no file at ${o[k]} (paths are relative to the repo root)`);
    const sh = { ...o, at: nowIso() };
    (it.shots ??= []).push(sh);
    commit(s, sh.at);
  },
  add(args) {
    const [id, o] = parse(args, 'id', ['wave', 'title', 'status', 'source', 'category', 'note', 'target']);
    const s = load();
    if (!o.wave || !o.title) die('--wave and --title required');
    if (o.target !== undefined) o.target = number('target', o.target, 1, 10, false);
    const wave = s.waves.find((w) => String(w.id) === o.wave) || die(`no wave ${o.wave}`);
    s.items.push({ id, status: 'todo', category: 'feature', source: '', ...o, wave: wave.id });
    commit(s);
  },
};

// Imported (chief's portfolio board reuses the bars), this file defines and does nothing.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  let [cmd = 'render', ...args] = process.argv.slice(2);
  if (cmd === '--check') { cmd = 'render'; args = ['--check', ...args]; }
  if (!Object.hasOwn(COMMANDS, cmd)) die(`unknown command ${cmd}; one of ${Object.keys(COMMANDS).join(', ')}`);
  COMMANDS[cmd](args);
}

export { COLOR, ITEM_STATUSES, LOOP_ICON, bar, cell, counts, fmtDate };
