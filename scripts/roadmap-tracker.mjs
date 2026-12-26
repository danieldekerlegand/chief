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
//   node scripts/roadmap-tracker.mjs shot <id> --before /anywhere/a.png --after /anywhere/b.png [--caption "..."]
//   node scripts/roadmap-tracker.mjs add <id> --wave N --title "..." [--status todo] [--source "..."] [--category feature]
//   node scripts/roadmap-tracker.mjs checks [--sha <commit>] [--dry-run]     show a pushed commit's loops on GitHub
//   node scripts/roadmap-tracker.mjs comment [--pr <number>] [--dry-run]     say on a pull request what it changes here
//   node scripts/roadmap-tracker.mjs link <id> [--issue <number|none>] [--dry-run] tie an item to a GitHub issue
//   node scripts/roadmap-tracker.mjs sync [--dry-run]                             linked issues and the board, both ways
//   node scripts/roadmap-tracker.mjs merge [--take ours|theirs]             settle a git merge conflict in the tracker
//   node scripts/roadmap-tracker.mjs run <start|stage|round|evidence|report|ask|answer|finish> <lane> …
//                                                                           one file per run of a loop; needs no tracker
//   node scripts/roadmap-tracker.mjs hook           what Claude Code's hooks call; 'chief track hooks' sets it up
//
// Item status: todo | in-progress | review | decision | blocked | parked | done
// Loop status (chief.lane/v1 words): queued | active | paused | blocked | complete | incomplete | cancelled
// Zero dependencies; Node 18+. chief owns this file and other repos vendor it byte for byte: never edit a
// copy. `chief track <command>` runs chief's own, `chief track vendor` refreshes a repo's copy, and
// `chief track --check` fails when the copy has drifted.

import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { closeSync, copyFileSync, openSync, readSync, readdirSync, readFileSync, writeFileSync, mkdirSync, existsSync, linkSync, realpathSync, renameSync, rmSync, statSync } from 'node:fs';
import { basename, dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { isDeepStrictEqual as same } from 'node:util';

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

let wayOut = '';   // what a command that is halfway through something says to do about any refusal
function die(msg) { console.error(`roadmap-tracker: ${msg}${wayOut}`); process.exit(2); }
function load(text, name = STATE) {
  if (text === undefined && !existsSync(STATE)) die(`no state file at ${STATE}; 'chief track init' starts one`);
  let s;
  text ??= readFileSync(STATE, 'utf8');
  if (/^<{7,} /m.test(text)) die(`${name} has a merge conflict in it; 'chief track merge', or this file's own merge command, settles it`);
  try { s = JSON.parse(text); } catch (e) { die(`${name} is not valid JSON: ${e.message}`); }
  if (!VERSIONS.includes(s?.schemaVersion)) die(`schemaVersion is ${JSON.stringify(s?.schemaVersion)}; this renderer reads ${VERSIONS.join(' and ')}`);
  for (const k of ['waves', 'items', 'loops']) if (!Array.isArray(s[k] ??= []) || s[k].some((x) => x === null || typeof x !== 'object')) die(`"${k}" must be a list of objects`);
  return s;
}
// What would make the state unrenderable or contradict itself. Asked before every write as well as
// every render, so a refused command leaves the file as it was.
function commit(s, at = nowIso()) {
  s.schemaVersion = VERSIONS.at(-1);
  s.updated = at;
  const page = { [STATE]: JSON.stringify(s, null, 2) + '\n', ...compose(s) };
  publish(s, page);
  return Object.keys(page);
}
// One writer per repository at a time. Several lanes report to one file, and a command that read it
// before another wrote it would put the old state back.
// In the git directory: every writer of this checkout finds the same file there, and it is never committed.
function ours(name) {
  const git = spawnSync('git', ['-C', ROOT, 'rev-parse', '--absolute-git-dir'], { encoding: 'utf8' });
  return git.status === 0 ? join(git.stdout.trim(), name) : undefined;
}
function lock(patience = 1200) {
  const file = ours('roadmap-tracker.lock') ?? join(OUT, 'roadmap-tracker.lock');
  if (!existsSync(dirname(file))) die(`${ROOT} is not in a Git repository`);
  const mine = `${file}.${process.pid}`, breaking = `${file}.breaking`;
  const take = (path) => { try { linkSync(mine, path); return true; } catch (e) { if (e.code === 'EEXIST') return false; die(`cannot lock: ${e.message}`); } };
  // Whether the process holding the lock is gone. A lock is linked whole, so it always names one. The
  // holder may finish, and another take the lock, while this looks; so the lock has to name the same
  // process afterwards. A dead one cannot let go of it any more.
  const holder = () => { try { return Number(readFileSync(file, 'utf8')); } catch { return 0; } };
  const dead = () => {
    const pid = holder();
    let gone = false;
    if (!pid) return false;                      // released meanwhile
    try { process.kill(pid, 0); } catch (e) { gone = e.code === 'ESRCH'; }
    // A killed writer nobody has waited for still answers a signal.
    gone ||= /^\s*Z/.test(spawnSync('ps', ['-o', 'stat=', '-p', String(pid)], { encoding: 'utf8' }).stdout ?? '');
    return gone && holder() === pid;
  };
  process.on('exit', () => rmSync(mine, { force: true }));
  try { writeFileSync(mine, String(process.pid)); } catch (e) { die(`cannot lock: ${e.message}`); }
  for (let tries = 0; !take(file); tries++) {
    // Only one waiter clears a dead writer's lock, and it looks again first: another may already hold a new one.
    if (tries % 20 === 1 && dead()) {
      if (take(breaking)) { if (dead()) rmSync(file, { force: true }); rmSync(breaking, { force: true }); continue; }
      try { if (Date.now() - statSync(breaking).mtimeMs > 10000) rmSync(breaking, { force: true }); } catch { /* cleared */ }
    }
    if (tries > patience) die(`${file} has been held for ${patience / 40} seconds. If no tracker command is running, delete it`);
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 25);
  }
  process.on('exit', () => rmSync(file, { force: true }));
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
    if (i + 1 >= args.length || options.includes(args[i + 1].replace(/^--/, '')) && args[i + 1].startsWith('--')) die(`--${name} needs a value`);
    flags[name] = args[++i];
  }
  const names = positionals.split(' ').filter(Boolean);
  if (found.length !== names.length) die(`expected ${names.map((n) => `<${n}>`).join(' ') || 'only options'}, got ${found.length ? found.join(' ') : 'nothing'}`);
  return [...found, flags];
}
function number(name, value, min, max = Infinity, whole = true) {
  const n = Number(value);
  if (value.trim() === '' || Number.isNaN(n) || n < min || n > max || (whole && !Number.isSafeInteger(n))) {
    die(`--${name} must be a ${whole ? 'whole ' : ''}number ${max === Infinity ? `of ${min} or more` : `from ${min} to ${max}`}, not "${value}"`);
  }
  return n;
}
function item(s, id) { return s.items.find((i) => i.id === id) || die(`no item ${id}`); }

// ---------- shots ----------
const MAX_WIDTH = 1400, MAX_BYTES = 2_000_000;
// [type, width] of a PNG or JPEG, read from its own header; null for anything else.
function imageSize(b) {
  // A PNG says where it ends; one that does not was cut off.
  if (b.length > 24 && b.readUInt32BE(0) === 0x89504e47) return b.includes('IEND') ? ['png', b.readUInt32BE(16)] : null;
  if (b.length < 4 || b.readUInt16BE(0) !== 0xffd8) return null;
  for (let at = 2; at + 9 < b.length && b[at] === 0xff; at += 2 + b.readUInt16BE(at + 2)) {
    const marker = b[at + 1];   // SOF0…SOF15, minus the three that are not frame headers
    if (marker >= 0xc0 && marker <= 0xcf && ![0xc4, 0xc8, 0xcc].includes(marker)) return ['jpg', b.readUInt16BE(at + 7)];
  }
  return null;
}
// The first resizer here that can: one may refuse a picture that another takes. Each writes a JPEG no wider than MAX_WIDTH, or this fails.
function shrink(from, to, width) {
  const tools = [
    ['sips', ['--resampleWidth', String(Math.min(width, MAX_WIDTH)), '-s', 'format', 'jpeg', '-s', 'formatOptions', '85', from, '--out', to]],
    ['magick', [from, '-resize', `${MAX_WIDTH}x>`, '-background', 'white', '-flatten', '-quality', '85', to]],
    ['convert', [from, '-resize', `${MAX_WIDTH}x>`, '-background', 'white', '-flatten', '-quality', '85', to]],
    ['ffmpeg', ['-y', '-loglevel', 'error', '-i', from, '-vf', `scale=${Math.min(width, MAX_WIDTH)}:-2`, '-q:v', '3', to]],
  ];
  const failed = [];
  for (const [tool, args] of tools) {
    const run = spawnSync(tool, args, { stdio: 'ignore' });
    if (run.error?.code === 'ENOENT') continue;
    const size = run.status === 0 && existsSync(to) && imageSize(readFileSync(to));
    if (size && size[1] <= MAX_WIDTH) return;
    failed.push(tool);
  }
  if (failed.length) die(`${failed.join(' and ')} could not shrink ${from}`);
  die(`${from} is wider than ${MAX_WIDTH}px or larger than 2 MB, and there is nothing here to shrink it with; install ImageMagick, or resize it first`);
}
function esc(t) { return String(t ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;'); }
// Text from the state is Markdown, never HTML: a `<` that would open a tag or a comment is shown as typed.
// One around a web address makes it a link, and stays.
// A code span already shows everything as typed, an entity included, so what is in one stays as it is.
export const CODE = '(?<![`\\\\])(`+)(?!`)[^\\n]*?[^`\\n]\\1(?!`)';
function prose(t) { return String(t ?? '').replace(new RegExp(`${CODE}|<https?://[^\\s<>\`]+>|<(?=[a-z/!?])`, 'gi'), (m) => (m === '<' ? '&lt;' : m)); }
// A backtick that opens no span is escaped, or it would pair with one in the value beside it.
function line(t) { return prose(t).replace(new RegExp(`${CODE}|(?<!\\\\)\`+`, 'g'), (m, span) => (span ? m : m.replace(/`/g, '\\`'))).replace(/\r\n?|\n/g, '<br>'); }
function cell(t) { return line(t).replace(/\\(?=\|)/g, '\\\\').replace(/\|/g, '\\|'); }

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
  L.push(`## ${cell(s.title || 'Roadmap')}`);
  L.push('');
  if (s.lede) { L.push(prose(s.lede)); L.push(''); }
  const parts = ITEM_STATUSES.filter((k) => c[k]).map((k) => `${c[k]} ${k === 'decision' ? 'decision owed' : k}`);
  L.push(`**${c.done} of ${total} items done** — ${parts.join(' · ') || 'nothing on it yet'}.${s.updated ? ` *Updated ${fmtDate(s.updated)}.*` : ''}`);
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
    L.push(`*No loop is running on this repo.* ${s.nextUp ? `Next up: ${prose(s.nextUp)}` : ''}`.trim());
  }
  L.push('');
  const owed = items.filter((i) => i.status === 'decision');
  if (owed.length) {
    L.push('**Waiting on the operator:** ' + owed.map((i) => `\`${i.id}\` ${cell(i.title)}`).join(' · '));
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
  shots.sort((a, b) => (Date.parse(a.at) || 0) - (Date.parse(b.at) || 0));   // the newest three, whichever items they are of
  if (shots.length) {
    L.push('### Before / after');
    L.push('');
    for (const sh of shots.slice(-3).reverse()) {
      L.push(`**\`${sh.id}\`** — ${cell(sh.caption || sh.title)}`);
      L.push('');
      L.push('| Before | After |');
      L.push('|---|---|');
      L.push(`| ${sh.before ? `<img src="${esc(sh.before)}" width="400" alt="before">` : '—'} | ${sh.after ? `<img src="${esc(sh.after)}" width="400" alt="after">` : '—'} |`);
      L.push('');
    }
  }

  L.push('<details><summary><b>Every item, by wave</b></summary>');
  L.push('');
  L.push('| Wave | Item | What | Status | Category | Comes from |');
  L.push('|---|---|---|---|---|---|');
  for (const w of s.waves) {
    for (const i of items.filter((x) => String(x.wave) === String(w.id))) {
      const what = cell(i.title) + (i.note ? `<br>*${cell(i.note)}*` : '') + scoreTrail(i);
      L.push(`| ${w.id} | \`${i.id}\` | ${what} | ${i.status} | ${cell(i.category)} | ${cell(i.source)} |`);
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
  const all = text.split('\n');
  let fence = '';
  const fenced = all.map((l) => {
    const mark = l.match(/^ {0,3}(`{3,}|~{3,})(.*)$/), was = fence;
    if (mark && !fence) fence = mark[1];
    else if (mark && mark[1].startsWith(fence) && !mark[2].trim()) fence = '';
    return Boolean(was || fence);
  });
  // A marker is a line of its own outside any code block: one quoted in a sentence or an example is
  // prose about this tool. A value in the section may leave a fence open, which hides the end marker.
  const linesOf = (mark) => all.flatMap((l, n) => (l.trim() === mark ? [n] : [])), open = (n) => !fenced[n];
  const starts = linesOf(START).filter(open), after = linesOf(END);
  const ends = after.some(open) || !starts.length ? after.filter(open) : after.filter((n) => n > starts[0]).slice(0, 1);
  if (starts.length === 1 && ends.length === 1 && starts[0] < ends[0]) return [...all.slice(0, starts[0]), section, ...all.slice(ends[0] + 1)].join('\n');
  if (starts.length || ends.length) die(`README.md needs exactly one ${START} line above one ${END} line; it has ${starts.length} and ${ends.length}. Nothing was changed.`);
  // First render: insert after the first H1 and the block that follows it (a status banner, a
  // tagline or the one-paragraph intro), so the title still opens the page. HTML may stay open past
  // a blank line, so nothing is inserted after it.
  let at = all.findIndex((l, n) => !fenced[n] && /^# /.test(l));
  if (at < 0) return section + '\n\n' + text;
  let j = at + 1;
  while (j < all.length && all[j].trim() === '') j++;
  if (j < all.length && !fenced[j] && !/^(#|\s*<)/.test(all[j])) { while (j < all.length && !fenced[j] && all[j].trim() !== '') j++; at = j - 1; }
  return [...all.slice(0, at + 1), '', section, '', ...all.slice(at + 1)].join('\n');
}

// Refuses a state that contradicts itself.
function sound(s) {
  const unique = (kind, ids) => ids.forEach((id, n) => { if (ids.indexOf(id) !== n) die(`duplicate ${kind} id ${id}`); });
  unique('wave', s.waves.map((w) => String(w.id)));
  unique('item', s.items.map((i) => i.id));
  unique('loop', s.loops.map((l) => l.id));
  for (const i of s.items) {
    if (!/^[A-Za-z0-9][A-Za-z0-9._-]*$/.test(i.id)) die(`item id ${JSON.stringify(i.id)} must be letters, digits, dots, dashes and underscores`);
    if (!i.title) die(`item ${i.id}: needs a title`);
    if (i.rounds != null && !(Array.isArray(i.rounds) && i.rounds.every((r) => r && typeof r === 'object'))) die(`item ${i.id}: "rounds" must be a list of objects`);
  }
  if (s.loops.some((l) => !l.id)) die('a loop needs an id');
  for (const i of s.items) {
    if (!ITEM_STATUSES.includes(i.status)) die(`item ${i.id}: status must be one of ${ITEM_STATUSES.join(', ')}, not "${i.status}"`);
    if (!s.waves.some((w) => String(w.id) === String(i.wave))) die(`item ${i.id}: unknown wave ${i.wave}`);
  }
  for (const l of s.loops) {
    if (!LOOP_STATUSES.includes(l.status)) die(`loop ${l.id}: --status must be one of ${LOOP_STATUSES.join(', ')}, not "${l.status}"`);
    if (l.item && !s.items.some((i) => i.id === l.item)) die(`loop ${l.id}: no item ${l.item}`);
  }
}
// Every file a state renders to, path → text. Everything that can fail fails here, before a write.
function compose(s) {
  sound(s);
  const { files, section } = render(s);
  const page = Object.fromEntries(Object.entries(files).map(([f, body]) => [join(OUT, f), body]));
  const own = existsSync(README) ? readFileSync(README) : Buffer.alloc(0), text = own.toString('utf8');
  if (!Buffer.from(text).equals(own)) die('README.md is not UTF-8, and rendering would damage it. Nothing was changed.');
  page[README] = spliceReadme(text, section);
  return page;
}
// Whole or not at all: every new file is written beside its target first, and only then are they all
// moved into place, so a reader never sees half a file and a failed write changes none of them.
const leftovers = new Set();
process.on('exit', () => { for (const path of leftovers) rmSync(path, { force: true }); });
function publish(s, page) {
  const moves = [];
  try {
    for (const [path, body] of Object.entries(page)) {
      const to = existsSync(path) ? realpathSync(path) : path, part = `${to}.${process.pid}.part`;
      if (existsSync(to) && !statSync(to).isFile()) throw new Error(`${to} is not a file`);
      mkdirSync(dirname(to), { recursive: true });
      // What a killed writer left behind: only the lock's holder writes here, so no other is in use.
      for (const name of readdirSync(dirname(to))) if (name.startsWith(`${basename(to)}.`) && /\.\d+\.part$/.test(name)) rmSync(join(dirname(to), name), { force: true });
      leftovers.add(part);
      writeFileSync(part, body, { mode: existsSync(to) ? statSync(to).mode : 0o666 });
      moves.push([part, to]);
    }
    for (const [part, to] of moves) renameSync(part, to);
  } catch (e) { die(`cannot write: ${e.message}`); }
  leftovers.clear();
  if (s) console.log(`roadmap-tracker: ${counts(s.items).done}/${s.items.length} done; README and ${Object.keys(page).filter((path) => path.endsWith('.svg')).length} SVGs written`);
}

// ---------- a file per run ----------
// What one run of a loop did, in chief's loop-run contract (packages/contracts/loop-run.schema.json), for a loop
// whose repository has no tracker, or that wants its stages and rounds told apart per run. The loop is the only
// writer of its run, and commits the file with its work. Nothing it was not told is made up: it stays null.
const RUNS = join(ROOT, '.github/loop-runs');
const RUN_ENDED = ['complete', 'incomplete', 'cancelled'];
const STAGE_CLOSED = ['passed', 'capped', 'failed', 'skipped'];
const STAGE_STATUSES = ['not-started', 'queued', 'blocked', 'running', 'judging', 'paused', ...STAGE_CLOSED];
const ROUND_OPEN = ['queued', 'running', 'builder-complete', 'judging'];
const ROUND_STATUSES = [...ROUND_OPEN, 'passed', 'failed', 'void', 'capped'];
const HARNESSES = ['claude', 'codex', 'opencode', 'chief', 'devin', 'amp', 'other'];
function oneOf(what, value, all) { return all.includes(value) ? value : die(`${what} must be one of ${all.join(', ')}, not "${value}"`); }
// "map: Map the code; plan: Write the plan" → [['map', 'Map the code'], …]. A name alone is its own title.
function named(text, option) {
  const all = String(text ?? '').split(';').map((x) => x.trim()).filter(Boolean).map((x) => { const [, id, title] = x.match(/^([^:\s]+)(?::\s*(.*))?$/s) ?? die(`--${option} takes "id: Title; id: Title", not "${x}"`); return [id, title || id]; });
  if (!all.length) die(`--${option} needs at least one, as "id: Title; id: Title"`);
  const twice = all.find(([id], n) => all.findIndex(([x]) => x === id) !== n);
  if (twice) die(`--${option} names ${twice[0]} twice`);
  return all;
}
function newStage(id, title) {
  if (!/^[A-Za-z0-9][A-Za-z0-9.-]*$/.test(id)) die(`a stage's id is letters, digits, dots and dashes, not "${id}"`);
  return { schemaVersion: 'chief.stage/v1', id, title, status: 'not-started', roundSummary: { observed: 0, void: 0, current: null, cap: null }, rounds: [], result: { summary: '' } };
}
// The lane's run that has not ended: the newest, for a lane has one at a time.
function openRun(lane) { return runs(lane).findLast(({ run }) => !RUN_ENDED.includes(run.status)); }
// Every run of a lane, or of all, by when it began.
function runs(lane) {
  const found = [];
  for (const name of existsSync(RUNS) ? readdirSync(RUNS).filter((x) => x.endsWith('.json')) : []) {
    const path = join(RUNS, name);
    let run, text;
    try { text = readFileSync(path, 'utf8'); run = JSON.parse(text); } catch (e) { if (name.startsWith(`${lane}-`) && /^\d{8}t\d{6}z\.json$/.test(name.slice(lane.length + 1))) die(`${relative(ROOT, path)} cannot be read: ${/^<{7,} /m.test(text ?? '') ? `it is in a merge conflict. A run has one writer, so keep that one's: git checkout --ours, or --theirs, -- ${relative(ROOT, path)}` : e.message}`); continue; }
    if (run?.schemaVersion === 'chief.loop-run/v1' && (lane === undefined ? run.lanes?.[0] : run.lanes?.[0]?.id === lane)) found.push({ path, run });
  }
  return found.sort((a, b) => Date.parse(a.run.startedAt) - Date.parse(b.run.startedAt));
}
// Counts follow from the records, and the session that reports is one of the run's. `on` is the stage it works on.
function saveRun({ path, run }, o, says, on) {
  const [lane] = run.lanes, at = nowIso(), harness = oneOf('--harness', (o.harness ?? (process.env.CLAUDECODE ? 'claude' : 'other')).replace(/^claude-code$/, 'claude'), HARNESSES);
  for (const s of lane.stages) {
    const numbers = [...new Set(s.rounds.map((x) => x.number))];
    Object.assign(s.roundSummary, { observed: numbers.length, void: numbers.filter((n) => s.rounds.every((x) => x.number !== n || x.status === 'void')).length, current: numbers.at(-1) ?? null });
  }
  const tally = counts(lane.stages), completed = STAGE_CLOSED.reduce((n, k) => n + (tally[k] ?? 0), 0), total = lane.stages.length;
  lane.progress = { metric: 'closed', completed, total, percent: Math.round(completed * 1000 / total) / 10, passed: tally.passed ?? 0, capped: tally.capped ?? 0 };
  lane.status = run.status;
  run.observedAt = run.sources[0].observedAt = at;
  const id = o.session ?? (harness === 'claude' ? process.env.CLAUDE_CODE_SESSION_ID : undefined);
  if (id && id !== 'none') {
    const key = `${harness}:${id}`, known = run.nativeSessions.find((x) => x.id === key), link = { laneId: lane.id, stageId: on ?? known?.links[0].stageId ?? null };
    // The last to report comes last: the run is its. Whether it still runs is for its harness to say, through a hook.
    run.nativeSessions = [...run.nativeSessions.filter((x) => x !== known), { schemaVersion: 'chief.native-session/v1', id: key, provider: harness, externalId: id, status: o.seen ?? 'unknown', observedAt: at, attribution: o.seen ? 'hook' : 'tracker', links: [link] }];
  }
  o.first?.();   // what the record names is there before it, and only when all else is in order
  publish(null, { [path]: JSON.stringify(run, null, 2) + '\n' });
  if (!o.hook) mind('runs', lane.id, !RUN_ENDED.includes(run.status) && harness === 'claude' && id === process.env.CLAUDE_CODE_SESSION_ID && id);
  console.log(`${says}; written to ${relative(ROOT, path)}`);
}
const EVIDENCE = ['report', 'log', 'document', 'image', 'video', 'artifact', 'commit', 'test', 'link'], MAX_EVIDENCE = 5e6;
// Keys and tokens that look like nothing else, and the addresses that are a key themselves.
const SECRET = /-----BEGIN [A-Z ]*PRIVATE KEY|\b(gh[pousr]_\w{36}|github_pat_\w{50}|AKIA[0-9A-Z]{16}\b|xox[abprs]-[\w-]{20}|sk-ant-[\w-]{20})|hooks\.slack\.com\/services\/\w|api\.telegram\.org\/(file\/)?bot\d/;
const TYPES = { avif: ['image', 'image/avif'], heic: ['image', 'image/heic'], svg: ['image', 'image/svg+xml'], xml: ['report', 'application/xml'], png: ['image', 'image/png'], jpg: ['image', 'image/jpeg'], jpeg: ['image', 'image/jpeg'], gif: ['image', 'image/gif'], webp: ['image', 'image/webp'], mp4: ['video', 'video/mp4'], mov: ['video', 'video/quicktime'], webm: ['video', 'video/webm'], log: ['log', 'text/plain'], txt: ['document', 'text/plain'], md: ['document', 'text/markdown'], html: ['document', 'text/html'], json: ['document', 'application/json'], pdf: ['document', 'application/pdf'], zip: ['artifact', 'application/zip'] };
const RUN = {
  start(args) {
    const [lane, o] = parse(args, 'lane', ['title', 'stages', 'summary', 'project', 'harness', 'session']);
    if (!/^[a-z0-9][a-z0-9-]*$/.test(lane)) die(`a lane is lower-case letters, digits and dashes, not "${lane}"`);
    if (!o.title) die('--title says what this run is for');
    const stages = named(o.stages, 'stages').map(([id, title]) => newStage(id, title)), open = openRun(lane);
    if (open) die(`${lane} has a run that has not ended, ${relative(ROOT, open.path)}. Go on with it, or end it first: run finish ${lane} incomplete`);
    // A linked worktree is named after its branch; the repository is the folder that holds the .git.
    const shared = resolve(ROOT, git('rev-parse', '--git-common-dir')), at = nowIso(), stamp = new Date().toISOString().slice(0, 19).replace(/[-:]/g, '').toLowerCase();
    // A second clone may have another folder name, and is the same project: the runs that are here say which.
    const project = o.project || runs().at(-1)?.run.project || basename(/^\.(git|bare)$/.test(basename(shared)) ? dirname(shared) : shared, '.git');
    const path = join(RUNS, `${lane}-${stamp}z.json`), summary = o.summary || o.title;
    if (existsSync(path)) die(`${relative(ROOT, path)} is there already; a lane starts one run a second`);
    const run = {
      schemaVersion: 'chief.loop-run/v1', id: `${project.toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '') || 'run'}:${lane}:${stamp}z`, definitionId: lane, project, title: o.title, status: 'active', observedAt: at, startedAt: at, startedAtPrecision: 'exact',
      runtime: { activeSeconds: null, activeApproximate: false, pausedSeconds: null, pausedSecondsKnown: false, pauseReasons: [], summary },
      lanes: [{ schemaVersion: 'chief.lane/v1', id: lane, title: o.title, status: 'active', summary, progress: {}, stages }],
      nativeSessions: [], findings: [], operatorDecisions: [], evidence: [], events: [], followOnWork: [],
      sources: [{ kind: 'tracker', ref: relative(ROOT, path), observedAt: at, authority: 'the loop itself' }],
    };
    saveRun({ path, run }, o, `${lane} has begun a run`);
  },
  stage(args) {
    const [lane, id, status, o] = parse(args, 'lane stage status', ['title', 'cap', 'summary', 'harness', 'session']), open = goingOn(lane), { stages } = open.run.lanes[0];
    oneOf('a stage', status, STAGE_STATUSES);
    let s = stages.find((x) => x.id === id);
    if (!s) stages.push(s = newStage(id, o.title || id));
    const unjudged = s.rounds.find((x) => ROUND_OPEN.includes(x.status));
    if (STAGE_CLOSED.includes(status) && unjudged) die(`round ${unjudged.number} of ${id} has no verdict yet. Give it one first: run round ${lane} ${id} <passed|failed|void|capped>`);
    if (o.title) s.title = o.title;
    if (o.cap !== undefined) s.roundSummary.cap = number('cap', o.cap, Math.max(1, s.roundSummary.current ?? 1));
    if (o.summary) s.result.summary = o.summary;
    s.status = status;
    if (['running', 'judging'].includes(status)) open.run.status = 'active';
    saveRun(open, o, `${lane}: ${id} is ${status}`, id);
  },
  // The last round while it has no verdict, and otherwise the next.
  round(args) {
    const [lane, id, status, o] = parse(args, 'lane stage status', ['score', 'bar', 'blockers', 'majors', 'note', 'phase', 'harness', 'session']), open = goingOn(lane);
    const s = open.run.lanes[0].stages.find((x) => x.id === id) || die(`${lane} has no stage ${id}; run stage ${lane} ${id} running adds it`);
    oneOf('a round', status, ROUND_STATUSES);
    const at = nowIso(), last = s.rounds.at(-1), going = ROUND_OPEN.includes(status), { cap } = s.roundSummary;
    let x = last && ROUND_OPEN.includes(last.status) ? last : null;
    if (!x) {
      const n = (last?.number ?? 0) + 1;
      if (cap && n > cap) die(`round ${n} is past the cap of ${cap}. End the stage, or raise it: run stage ${lane} ${id} running --cap ${n}`);
      s.rounds.push(x = { schemaVersion: 'chief.round/v1', id: `${id}/r${n}`, number: n, status, phase: 'round', startedAt: null, completedAt: null });
    }
    if (going && status !== 'queued') x.startedAt ??= at;
    x.status = status;
    if (o.phase) x.phase = o.phase;
    if (!going) x.completedAt = at;
    if (o.note) x.summary = o.note;
    const said = { ...(o.score !== undefined && { score: number('score', o.score, 1, 10, false) }), ...(o.bar !== undefined && { scoreBar: number('bar', o.bar, 1, 10, false) }), ...(o.blockers !== undefined && { blockers: number('blockers', o.blockers, 0) }), ...(o.majors !== undefined && { majors: number('majors', o.majors, 0) }) };
    if (Object.keys(said).length) x.measurements = { ...x.measurements, ...said };
    // The bar stays from round to round. A score is of its round, and one that nobody scored has none.
    if (said.scoreBar !== undefined) s.result.scoreBar = said.scoreBar;
    if (x.measurements?.score !== undefined) s.result.score = x.measurements.score; else if (!going) delete s.result.score;
    s.status = status === 'judging' ? 'judging' : 'running';
    open.run.status = 'active';
    saveRun(open, o, `${lane}: round ${x.number} of ${id} is ${status}`, id);
  },
  report(args) {
    const [lane, o] = parse(args, 'lane', ['status', 'summary', 'active-seconds', 'harness', 'session']), open = goingOn(lane), { run } = open;
    if (o.status) run.status = oneOf('--status', o.status, ['active', 'paused', 'blocked']);
    if (o.status === 'paused' && o.summary) run.runtime.pauseReasons.push(o.summary);
    told(run, o);
    saveRun(open, o, `${lane} is ${run.status}`);
  },
  ask(args) {
    const [lane, id, o] = parse(args, 'lane question-id', ['question', 'title', 'options', 'stage', 'harness', 'session']), open = goingOn(lane), { run } = open;
    if (!/^[A-Za-z0-9][\w.-]*$/.test(id)) die(`a question's id is letters, digits, dots and dashes, not "${id}"`);
    if (!o.question) die('--question is what the operator has to answer');
    if (run.operatorDecisions.some((d) => d.id === id)) die(`${lane} has asked ${id} already`);
    const options = named(o.options, 'options').map(([key, label]) => ({ id: key, label, description: '' })), s = o.stage && (run.lanes[0].stages.find((x) => x.id === o.stage) || die(`${lane} has no stage ${o.stage}`));
    if (s && STAGE_CLOSED.includes(s.status)) die(`${s.id} is ${s.status}, so nothing there waits for an answer. Leave out --stage, or take it up again: run stage ${lane} ${s.id} running`);
    const was = !s ? undefined : s.status === 'blocked' ? run.operatorDecisions.findLast((d) => d.links.stageId === s.id)?.extensions?.['chief.loop-writer']?.was : s.status;   // to go back to
    if (s) s.status = 'blocked';
    run.operatorDecisions.push({ schemaVersion: 'chief.operator-decision/v1', id, status: 'pending', title: o.title || o.question, question: o.question, requestedAt: nowIso(), resolvedAt: null, links: { laneId: lane, ...(s && { stageId: s.id }) }, options, selectedOptionId: null, ...(was && { extensions: { 'chief.loop-writer': { was } } }) });
    saveRun(open, o, `${lane} asks the operator: ${id}`, s?.id);
  },
  // Something to look at: a small file is copied beside the record, and of one that lies elsewhere the address is kept.
  evidence(args) {
    const [lane, ref, o] = parse(args, 'lane file-or-address', ['title', 'caption', 'stage', 'kind', 'file', 'public', 'harness', 'session']), open = goingOn(lane), { run } = open;
    const s = o.stage && (run.lanes[0].stages.find((x) => x.id === o.stage) || die(`${lane} has no stage ${o.stage}`)), away = /^[a-z][a-z0-9+.-]+:/i.test(ref) && !existsSync(ref);
    if (!away && o.file) die('--file is the local copy of what lies at an address');
    if (away) {
      // The record is read by everyone who can read the repository, so an address may not open the door for them.
      let url;
      try { url = new URL(ref); } catch { die(`${ref} is not an address`); }
      const key = url.username || url.password ? 'a password' : [...new URLSearchParams(`${url.search}&${url.hash.slice(1)}&${(url.pathname.match(/[^;/]+=[^;/]*/g) ?? []).join('&')}`).keys()].find((x) => /^(x-(amz|goog)-|sig$|key$|auth$|jwt$|pwd$|policy$)|signature|password|token|secret|(api|access|pair).?(key|id)|credential/i.test(x));
      oneOf('an address', url.protocol.slice(0, -1), ['https', 'http', 's3', 'gs', 'az', 'r2', 'b2']);
      if (SECRET.test(ref)) die('the address holds an access token. Give one that is safe for everyone to read');
      if (key) die(`the address holds a credential (${key}). Give the plain address, without what signs it`);
      // The names of keys are without number, so whatever follows the plain address is somebody's word.
      if (/[?#]/.test(ref) && o.public !== 'yes') die('what follows the ? or # of an address can be a key. Give it without, or add --public yes when anyone may have all of it');
    }
    const from = away ? o.file && resolve(o.file) : [resolve(ref), join(ROOT, ref)].find((x) => existsSync(x)) ?? die(`no file at ${ref}`);
    if (from && !(existsSync(from) && statSync(from).isFile())) die(`${from} is not a file`);
    const name = away ? new URLSearchParams(`n=${new URL(ref).pathname.split('/').at(-1).replace(/\+/g, '%2B')}`).get('n') : basename(from), type = TYPES[name.match(/\.(\w+)$/)?.[1].toLowerCase()];
    // A link is judged by what it leads to. In the repository, .github holds nothing that is hidden.
    const real = away ? '' : realpathSync(from), home = realpathSync(ROOT) + '/', secret = (real.startsWith(home) ? real.slice(home.length).replace(/^\.github\//, '') : real).split('/').find((x) => x.startsWith('.'));
    if (!away && /^id_(rsa|dsa|ecdsa|ed25519)|\.(pem|key|p12|pfx|env|kdbx?|tfstate)(\.|$)|^(credentials|secrets|kubeconfig|service-account)([.-]|$)/i.test(basename(real))) die(`${ref} has the name of a file that holds a secret. Give a copy under another name if it does not`);
    if (secret) die(`${ref} is hidden, or in the hidden folder ${secret}, which may hold a secret. Give a copy from another place if it does not`);
    if (!away && statSync(from).size > MAX_EVIDENCE) die(`${name} is over ${MAX_EVIDENCE / 1e6} MB, too large for Git. Put it in your own storage and give its address: run evidence ${lane} https://… --file ${ref}`);
    let sha256 = null, body;
    if (from) {
      const hash = createHash('sha256');
      // What is hashed is what is kept, though a log may be growing meanwhile.
      if (!away) hash.update(body = readFileSync(from));
      else {   // a recording can be larger than what Node reads at once
        const piece = Buffer.alloc(1 << 20), file = openSync(from, 'r');
        for (let n; (n = readSync(file, piece, 0, piece.length, null)) > 0;) hash.update(piece.subarray(0, n));
        closeSync(file);
      }
      sha256 = hash.digest('hex');
      if (body && SECRET.test(body.toString('latin1'))) die(`${ref} holds a private key or an access token. Take it out first`);
    }
    const uri = away ? ref : `${basename(open.path, '.json')}/${sha256.slice(0, 8)}-${name.replace(/[^\w.-]+/g, '-').slice(-120)}`;
    // It belongs to the round that is going on, or to the one that was judged last. Another round may have the same file.
    const round = s?.rounds.at(-1), kind = o.kind ? oneOf('--kind', o.kind, EVIDENCE) : type?.[0] ?? (away ? 'link' : 'artifact'), twice = run.evidence.find((x) => x.uri === uri && x.links?.stageId === s?.id && x.links?.roundId === round?.id && x.sha256 === sha256);
    // The same file again is a mistake, unless the copy was lost or altered: then it is put back.
    const lost = twice && !away && !(existsSync(join(RUNS, uri)) && readFileSync(join(RUNS, uri)).equals(body));
    if (twice && !lost) die(`${ref} is there already, as ${twice.id}`);
    const id = `e${run.evidence.reduce((n, x) => Math.max(n, Number(x.id.match(/^e(\d+)$/)?.[1] ?? 0)), 0) + 1}`;
    if (!lost) run.evidence.push({ schemaVersion: 'chief.evidence/v1', id, kind, uri, title: o.title || name || ref, ...(o.caption && { caption: o.caption }), capturedAt: nowIso(), source: 'the loop itself', sha256, mediaType: type?.[1] ?? null, links: { laneId: lane, ...(s && { stageId: s.id }), ...(round && { roundId: round.id }) } });
    if (round && !lost) round.evidenceIds = [...round.evidenceIds ?? [], id];
    if (!away) o.first = () => {
      mkdirSync(dirname(join(RUNS, uri)), { recursive: true });
      // Git leaves out no log here, and changes no line's end and sends none to LFS, whatever the repository's rules say of other folders.
      for (const [rules, text] of [['.gitignore', '!*\n.DS_Store\n'], ['.gitattributes', '* -text -filter\n']]) if (!existsSync(join(RUNS, rules))) writeFileSync(join(RUNS, rules), text);
      writeFileSync(join(RUNS, uri), body);
    };
    saveRun(open, o, lost ? `${lane}: ${twice.id} has its file again` : `${lane}: ${id} is ${name || ref}`, s?.id);
    if (!away && real.startsWith(home) && spawnSync('git', ['check-ignore', '-q', real], { cwd: ROOT }).status === 0) console.error(`Git ignores ${ref} where it lies, and carries this copy to everyone who can read the repository`);
    if (!away && spawnSync('git', ['check-ignore', '-q', join(RUNS, uri)], { cwd: ROOT }).status === 0) console.error(`Git ignores ${relative(ROOT, join(RUNS, uri))}, so nobody else gets it. Change the rule, or commit it with: git add -f`);
  },
  // What the operator said. It is never the loop's to choose.
  answer(args) {
    const [lane, id, option, o] = parse(args, 'lane question-id option', ['harness', 'session']), returns = Boolean(process.env.CLAUDECODE || o.session), open = goingOn(lane, returns), { run } = open;
    o.hook = !returns;   // a person who answers is not the loop
    const d = run.operatorDecisions.find((x) => x.id === id) || die(`${lane} has not asked ${id}`);
    if (d.status !== 'pending') die(`${id} is ${d.status} already`);
    oneOf('the answer', option, d.options.map((x) => x.id));
    Object.assign(d, { status: 'resolved', resolvedAt: nowIso(), selectedOptionId: option });
    const s = run.lanes[0].stages.find((x) => x.id === d.links.stageId);
    if (s?.status === 'blocked' && !run.operatorDecisions.some((x) => x.status === 'pending' && x.links.stageId === s.id)) {
      const { was } = d.extensions?.['chief.loop-writer'] ?? {};
      s.status = ['running', 'judging'].includes(was) ? was : 'queued';
    }
    if (run.status === 'blocked' && !run.operatorDecisions.some((x) => x.status === 'pending')) run.status = 'active';
    saveRun(open, o, `${id} is answered: ${option}`, s?.id);
  },
  finish(args) {
    const [lane, status, o] = parse(args, 'lane status', ['summary', 'active-seconds', 'harness', 'session']), open = goingOn(lane), { run } = open, { stages } = run.lanes[0];
    oneOf('a finished run', status, RUN_ENDED);
    if (status === 'complete') {
      const left = [...stages.filter((s) => !STAGE_CLOSED.includes(s.status)).map((s) => `${s.id} is ${s.status}`), ...run.operatorDecisions.filter((d) => d.status === 'pending').map((d) => `${d.id} is unanswered`)];
      if (left.length) die(`${lane} is not complete: ${left.join(', ')}. Close them first, or finish it as incomplete`);
    }
    for (const s of stages) {
      if (['running', 'judging'].includes(s.status)) s.status = 'paused';
      for (const x of s.rounds) if (ROUND_OPEN.includes(x.status)) x.status = 'unknown';   // nobody will say any more
    }
    for (const d of run.operatorDecisions) if (d.status === 'pending') d.status = 'withdrawn';   // the next run asks again, where it can be answered
    run.status = status;
    told(run, o);
    saveRun(open, o, `${lane} is ${status}`);
  },
};
function goingOn(lane, returns = true) {
  const open = openRun(lane) ?? die(`${lane} has no open run; run start ${lane} --title "…" --stages "…" begins one`);
  // One that a hook put on hold is at work again when it reports.
  if (returns && open.run.status === 'paused' && open.run.nativeSessions.at(-1)?.attribution === 'hook') open.run.status = 'active';
  return open;
}
// Time at work is what the loop says it was. Nothing here can measure it, so it is approximate, or unknown.
function told(run, o) {
  if (o.summary) run.runtime.summary = run.lanes[0].summary = o.summary;
  if (o['active-seconds'] !== undefined) Object.assign(run.runtime, { activeSeconds: number('active-seconds', o['active-seconds'], 0), activeApproximate: true });
}

// ---------- Claude Code's hooks ----------
// Which session reported each loop last in this checkout, and where a subagent was sent. That is this machine's own
// knowledge and never committed. It lies in the git directory that all worktrees share, one file per checkout, for a
// loop goes on when the worktree it began in is merged and removed.
function shared() {
  const run = spawnSync('git', ['-C', ROOT, 'rev-parse', '--git-common-dir'], { encoding: 'utf8' });
  return run.status === 0 ? resolve(ROOT, run.stdout.trim()) : undefined;
}
function minded() {
  if (!shared()) return { held: { loops: {}, runs: {}, agents: {} } };   // a tracker outside Git has no worktrees
  const path = join(shared(), `roadmap-loops-${createHash('sha256').update(ROOT).digest('hex').slice(0, 12)}.json`), none = { root: ROOT, at: prefix(), loops: {}, runs: {}, agents: {} };
  try { return { path, held: { ...none, ...JSON.parse(readFileSync(path, 'utf8')) } }; } catch { return { path, held: none }; }
}
function note(change) {
  const { path, held } = minded(), after = structuredClone(held);
  change(after);
  if (path && !same(held, after)) publish(null, { [path]: JSON.stringify(after) });
}
// With the time: another worktree may have taken the loop over since, and the last word counts, a run's end included.
function mind(kind, lane, session) { note((m) => { m[kind][lane] = { session: session || null, at: Date.now() }; }); }
// For a session, the checkouts with loops that it reported last, each with the time, and where the subagent was sent.
function claims(id, agent) {
  const common = shared(), last = new Map(), found = new Map();
  if (!common) return { checkouts: [] };
  // The main checkout; next to a bare repository, the worktree that has its branch.
  const trees = git('worktree', 'list', '--porcelain').split('\n\n').map((x) => x.split('\n')), bare = trees[0].includes('bare');
  const [main] = bare ? trees.find((x) => x.includes(`branch ${git('--git-dir', common, 'symbolic-ref', 'HEAD')}`)) ?? trees[1] ?? trees[0] : trees[0];
  const all = readdirSync(common).filter((x) => /^roadmap-loops-\w+\.json$/.test(x)).flatMap((x) => { try { return [JSON.parse(readFileSync(join(common, x), 'utf8'))]; } catch { return []; } });
  for (const { root, at, loops, runs } of all) {
    for (const [kind, lanes] of Object.entries({ loops, runs })) for (const [lane, c] of Object.entries(lanes)) {
      const key = JSON.stringify([at, kind, lane]);
      // What was in a worktree that is gone is looked for in the main checkout.
      if (!(last.get(key)?.at >= c.at)) last.set(key, { ...c, kind, lane, root: existsSync(root) ? root : join(main.replace(/^worktree /, ''), at) });
    }
  }
  const checkout = (root) => found.get(root) ?? found.set(root, { root, loops: {}, runs: {} }).get(root);
  for (const { kind, lane, root, session, at } of last.values()) if (session === id && existsSync(root)) checkout(root)[kind][lane] = at;
  const from = agent ? all.find((x) => x.agents[agent]) : undefined;
  if (from && existsSync(from.root)) checkout(from.root).sent = true;
  return { sent: from ? from.agents[agent] : undefined, checkouts: [...found.values()] };
}
const FAILED = { rate_limit: 'The account reached its limit', billing_error: 'The account has a billing problem', account_on_hold: 'The account is on hold', authentication_failed: 'The account is signed out' };
// Why a session is no longer at work, and in what state that leaves it. Undefined while it goes on, or cannot be told.
function halted(e) {
  if (e.hook_event_name === 'SessionEnd') return ['stopped', 'Its session ended'];
  if (e.hook_event_name === 'StopFailure') return [e.error === 'rate_limit' ? 'rate-limited' : 'failed', FAILED[e.error] ?? `Claude Code stopped: ${e.error || 'unknown error'}`];
  // The end of a turn is the end of the work only when nothing will wake the session again.
  if (e.hook_event_name !== 'Stop' || ![e.background_tasks, e.session_crons].every((x) => Array.isArray(x) && !x.length)) return undefined;
  // Nor when it ever asked something outside itself, by its transcript. One that cannot be read does not tell.
  try { const all = readFileSync(e.transcript_path); if (OUTSIDE.some((tool) => all.includes(`${tool}","input":`))) return undefined; } catch { return undefined; }
  return ['waiting', 'Its session stopped with nothing scheduled'];
}
// Tools that have something outside the session start it again. The event lists only what the session itself holds.
const OUTSIDE = ['CronCreate', 'RemoteTrigger', 'send_later', 'create_trigger', 'update_trigger', 'subscribe_pr_activity', 'watch_url', 'create_session', 'send_message'];
// The loop's own session that reports on an item is the loop at work. Another one that does, or a person, is not. A
// session with several loops is at work on the one whose item it is.
function working(s, id) {
  const session = process.env.CLAUDECODE && process.env.CLAUDE_CODE_SESSION_ID;
  if (!session) return;
  const loops = Object.assign({}, ...claims(session).checkouts.map((x) => x.loops));
  // Not one that somebody else reported since, unless that was a hook that put it on hold.
  const own = s.loops.filter((l) => loops[l.id] && (l.extensions?.held || !(Date.parse(l.updatedAt) > loops[l.id]))), its = own.length === 1 ? own : own.filter((l) => l.item === id);
  for (const l of its) { takeUp(l); mind('loops', l.id, session); }   // the loop is in this checkout now
}
// A loop that a hook put on hold is at work again when it reports.
function takeUp(l) {
  if (!l.extensions?.held) return;
  const { held, ...others } = l.extensions;
  if (l.status === 'paused') { l.status = 'active'; l.stage = held.stage; l.updatedAt = nowIso(); }
  if (Object.keys(others).length) l.extensions = others; else delete l.extensions;
}

// ---------- GitHub ----------
function git(...args) {
  const run = spawnSync('git', ['-C', ROOT, ...args], { encoding: 'utf8', maxBuffer: 1 << 28 });
  if (run.status !== 0) die(`git ${args[0]}: ${(run.stderr || run.error?.message || '').trim()}`);
  return run.stdout.trim();
}
// Where the commit is: Actions' own repository, the one GH_REPO names, or that of a remote that holds the
// commit, origin before others. gh by itself would take a fork's parent. A shallow clone does not know what it
// pushed; with one remote there is nothing to choose, and GitHub says whether it has the commit.
function home(sha) {
  const { GITHUB_ACTIONS, GITHUB_REPOSITORY, GITHUB_SERVER_URL, GH_REPO, GH_HOST } = process.env;
  let url = GITHUB_ACTIONS && GITHUB_REPOSITORY ? `${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}` : GH_REPO;
  if (!url) {
    const refs = git('for-each-ref', '--contains', sha, '--format=%(refname)', 'refs/remotes').split('\n');
    const remotes = git('remote').split('\n').filter(Boolean);
    const holds = remotes.length === 1 ? remotes : remotes.filter((name) => refs.some((ref) => ref.startsWith(`refs/remotes/${name}/`)));
    if (!holds.length) die(remotes.length ? `cannot tell which of ${remotes.join(', ')} has ${sha.slice(0, 7)}. Push it, or name the repository as GH_REPO=owner/repo` : 'no remote to publish to; name the repository as GH_REPO=owner/repo');
    url = git('remote', 'get-url', holds.includes('origin') ? 'origin' : holds[0]);
  }
  const [, scheme, named, repo] = url.match(/^(?:([\w+]+):\/\/)?(?:[^@/]+@)?(?:([^/:]+)(?::\d+)?[/:]\/?)??([\w-]+\/[\w.-]+?)(?:\.git)?\/?$/) ?? die(`cannot tell the GitHub repository from ${url.replace(/\/\/[^@/]*@/, '//')}; name it as GH_REPO=owner/repo`);
  if (!named && url !== GH_REPO) die(`${url} is a folder; name the repository as GH_REPO=owner/repo`);
  let host = named?.replace(/^www\./, '') ?? (GH_HOST || 'github.com');
  // Over SSH the name may be an alias, as someone with two accounts or a key per repository has.
  if (named && !GH_REPO && !/^http/.test(scheme)) host = spawnSync('ssh', ['-G', '--', named], { encoding: 'utf8' }).stdout?.match(/^hostname (\S+)$/m)?.[1] ?? named;
  return { host: host === 'ssh.github.com' ? 'github.com' : host, repo };
}
// What gh answered, or what went wrong. gh holds the credential; this file never sees one.
function gh({ host, repo }, path, body, method = body ? 'POST' : 'GET', more = []) {
  const run = spawnSync('gh', ['api', '--hostname', host, path.startsWith('/') ? path.slice(1) : `repos/${repo}/${path}`, '--method', method, ...(body ? ['--input', '-'] : ['-H', `Accept: application/vnd.github.${path.startsWith('contents/') ? 'raw+' : ''}json`]), ...more],
    { cwd: ROOT, input: body && JSON.stringify(body), encoding: 'utf8', maxBuffer: 1 << 28, env: { ...process.env, CLICOLOR_FORCE: '' } });
  if (run.error) die(`needs the gh CLI, signed in: ${run.error.message}`);
  return run.status === 0 ? { out: run.stdout } : { wrong: (run.stderr || run.stdout).trim() || `gh ended with ${run.status ?? run.signal}` };
}
function ask(at, path, body, method) {
  const { out, wrong } = gh(at, path, body, method);
  return wrong ? die(`${at.host}/${at.repo} did not take ${path}: ${wrong}`) : JSON.parse(out);
}
// The tracker's directory in its repository, as part of a web address.
const encoded = (path) => path.split('/').map(encodeURIComponent).join('/');
const prefix = () => git('rev-parse', '--show-prefix');
const command = (args) => [args.includes('--dry-run'), args.filter((a) => a !== '--dry-run')];
const DAY = 86400000;
// GitHub takes 65535 in a summary, and does not say of what: whole characters, so many bytes at most.
const cut = (text) => Buffer.from(text).subarray(0, 60000).toString().replace(/\uFFFD+$/, '');
// A commit status refuses characters of four bytes, which most emoji are.
const plain = (text) => text.replace(/[\u{10000}-\u{10FFFF}]/gu, '□');
const clip = (t, most = 1500) => { const all = [...String(t ?? '')]; return all.length > most ? `${all.slice(0, most).join('')}…` : all.join(''); };
// The state holds local times, and whoever reads this may be elsewhere.
function utc(iso) {
  const at = Date.parse(iso);
  return at ? `${fmtDate(new Date(at).toISOString())} UTC` : 'at an unknown time';
}
// The newest rounds, newest first.
function roundTable(rounds, most) {
  const rows = rounds.map((r, n) => `| ${n + 1} | ${r.score ?? '–'} | ${r.blockers ?? '–'} | ${r.majors ?? '–'} | ${cell(clip(r.note))} |`);
  return rows.length ? ['| Round | Score | Blockers | Majors | Note |', '|---|---|---|---|---|', ...rows.slice(-most).reverse()].join('\n') : '';
}
// What each loop said in one commit. A loop that ended stays for a day after its last report.
function reports(s, committed) {
  return s.loops.filter((l) => !['complete', 'cancelled'].includes(l.status) || !(committed - Date.parse(l.updatedAt) > DAY)).map((l) => {
    const it = s.items.find((i) => i.id === l.item), rounds = it?.rounds ?? [];
    const scored = rounds.filter((r) => r.score != null).at(-1)?.score;
    return {
      name: `loop/${l.id}`,
      done: l.status === 'complete',
      title: [`${LOOP_ICON[l.status]} ${l.status}`, l.item, l.round != null && `round ${l.round}`, scored != null && `last score ${scored}`, l.stage].filter(Boolean).join(' · '),
      when: utc(l.updatedAt),
      summary: [
        `**${line(l.title || l.id)}**${l.summary ? `: ${prose(l.summary)}` : ''}`,
        it && `Working on \`${it.id}\`: ${line(it.title)}`,
        `Last reported ${utc(l.updatedAt)}${l.harness || l.machine ? ` by ${line([l.harness, l.machine].filter(Boolean).join(' · '))}` : ''}. This is what the loop said then; it does not show that it still runs.`,
        roundTable(rounds, 10),
      ].filter(Boolean).join('\n\n'),
    };
  });
}

// Text on a pull request notifies people and shows up on the issues it names. A tracker's notes do neither,
// written plainly or as an entity. What is in a code span or an address does nothing, and is left alone.
const quiet = (text) => text.replace(new RegExp(`${CODE}|(?:https?://|www\\.)(?=[a-z0-9])[^\\s<>")\\]\`]+|&(?=#|commat;|num;)|(?:(?<![a-z0-9])@(?=\\w)|#(?=\\d)|(?<![a-z0-9])GH-(?=\\d))`, 'gi'),
  (m, span) => (span || /^(http|www)/i.test(m) ? m : m === '&' ? '&amp;' : `${m}\u200b`));
// The comment: what the tracker says after a pull request and did not say before it.
function digest(was, now, at, sha, home) {
  // Which issue an item has, and where its card was seen, is no news.
  const news = ({ extensions, ...x } = {}) => JSON.stringify({ ...x, extensions: { ...extensions, github: undefined } });
  const same = (a, b) => news(a) === news(b), before = (it) => was.items.find((i) => i.id === it.id);
  const changed = now.items.filter((it) => !same(it, before(it)));
  const fresh = changed.filter((it) => !before(it) && it.status === 'todo' && !it.rounds?.length);
  const gone = was.items.filter((it) => !now.items.some((i) => i.id === it.id));
  const loops = now.loops.filter((l) => !same(l, was.loops.find((x) => x.id === l.id)));
  const web = `https://${at.host}/${at.repo}`, list = (all) => all.slice(0, 200).map((it) => `\`${it.id}\``).join(', ') + (all.length > 200 ? ` and ${all.length - 200} more` : '');
  const image = (path) => (path ? `<img src="${esc(/^https?:/.test(path) ? path : `${web}/raw/${sha}/${encoded(home + path)}`)}" width="400">` : '—');
  // A note stands in the middle of a line, where it cannot open a code block and swallow the rest.
  const told = changed.filter((it) => !fresh.includes(it)).sort((a, b) => Boolean(b.rounds?.length) - Boolean(a.rounds?.length));
  const parts = told.map((it) => {
    const old = before(it), shot = it.shots?.filter((sh) => !old?.shots?.some((x) => same(x, sh))).at(-1);
    return [
      `#### \`${it.id}\` ${line(clip(it.title, 200))}`,
      `**${it.status}**${old && old.status !== it.status ? ` (was ${old.status})` : ''}${scoreTrail({ ...it, rounds: it.rounds?.slice(-10) })}${it.note ? `<br>${line(clip(it.note))}` : ''}`,
      roundTable(it.rounds ?? [], 5),
      shot && `Before and after${shot.caption ? `: ${line(clip(shot.caption, 200))}` : ''}\n\n| Before | After |\n|---|---|\n| ${image(shot.before)} | ${image(shot.after)} |`,
    ].filter(Boolean).join('\n\n');
  });
  const c = counts(now.items), d = c.done - counts(was.items).done;
  const head = [
    `### ${line(clip(now.title || 'Roadmap', 200))}`,
    `**${c.done} of ${now.items.length} items done**${d ? ` (${d > 0 ? '+' : '−'}${Math.abs(d)} here)` : ''}.${changed.length || gone.length ? '' : ' This pull request changes no item.'}${was.broken ? ' The tracker it started from cannot be read, so every item counts as new.' : ''}`,
    loops.length && reports({ ...now, loops: loops.slice(0, 10) }, 0).map((l) => `- \`${l.name}\` ${line(clip(l.title, 300))} · reported ${l.when}`).join('\n') + (loops.length > 10 ? `\n- and ${loops.length - 10} more` : ''),
  ];
  const tail = [
    fresh.length && `**Added to the board, to do:**\n\n${fresh.slice(0, 20).map((it) => `- \`${it.id}\` ${line(clip(it.title, 200))}`).join('\n')}${fresh.length > 20 ? `\n- and ${list(fresh.slice(20))}` : ''}`,
    gone.length && `**Taken off the board:** ${list(gone)}`,
    `<sub>From [the tracker](${web}/blob/${sha}/${encoded(home)}README.md) at ${sha.slice(0, 7)}. Edited in place by \`chief track comment\`.</sub>`,
  ];
  // A comment holds 65536 characters. Whole items only: half a table would take what follows with it.
  // What does not fit is still named.
  let shown = parts.length, body;
  do body = quiet([...head, ...parts.slice(0, shown), shown < parts.length && `**Also changed, too long for here:** ${list(told.slice(shown))}`, ...tail].filter(Boolean).join('\n\n'));
  while (Buffer.byteLength(body) > 60000 && shown-- > 0);
  return { body, empty: !changed.length && !gone.length && !loops.length };
}

// Who is signed in: an app has no user, and is a bot itself. And who may write to the repository.
const me = (at) => { const { out } = process.env.GITHUB_ACTIONS ? {} : gh(at, '/user'); return out && JSON.parse(out).login; };
function may(at, user) {
  if (user?.type === 'Bot' || !user?.login) return user?.type === 'Bot';
  const { out, wrong } = gh(at, `collaborators/${user.login}/permission`);
  // Who may not write may not ask either. Any other refusal is no answer.
  if (wrong && (!/HTTP 40[34]/.test(wrong) || /rate limit/i.test(wrong))) die(`cannot tell whether ${user.login} may write to ${at.repo}: ${wrong}`);
  return Boolean(out) && ['admin', 'write'].includes(JSON.parse(out).permission);
}
// Writes or edits the comment on one pull request.
function remark(at, where, pr, dry) {
  // An open one is compared with its base as it is now: the commit GitHub noted may be from before a merge.
  const { head, base, state: is } = ask(at, `pulls/${pr}`), fork = ask(at, `compare/${is === 'open' ? encoded(base.ref) : base.sha}...${head.sha}?per_page=1`).merge_base_commit.sha;
  const none = { items: [], loops: [] };
  const read = (sha) => {
    const { out, wrong } = gh(at, `contents/${encoded(where + relative(ROOT, STATE))}?ref=${sha}`);
    return !wrong ? out : /HTTP 404/.test(wrong) ? '' : die(`${at.host}/${at.repo} did not give the tracker in ${sha.slice(0, 7)}: ${wrong}`);
  };
  // What was there before may be broken, and this the pull request that repairs it.
  const old = read(fork), text = read(head.sha);
  let was = old ? { ...none, broken: true } : none, now = none;
  try { const s = JSON.parse(old); if ([s.items, s.loops].every((all) => Array.isArray(all) && all.every((x) => x && typeof x === 'object'))) was = s; } catch { /* none, or broken */ }
  if (text) sound(now = load(text, `the tracker in ${head.sha.slice(0, 7)}`));
  const mark = `<!-- chief track comment ${encoded(where)}-->`, { body, empty } = digest(was, now, at, head.sha, where);
  if (dry) return console.log(body);
  const login = me(at);
  // Anyone may write that line. A comment is taken at it when it is one's own; or, by those who may edit what others
  // wrote, when a bot or another of them wrote it.
  const trusted = (by) => (login && by.login === login) || ((!login || may(at, { login })) && may(at, by));
  let mine;
  for (let page = 1, some; !mine && (!some || some.length === 100); page++) {
    some = ask(at, `issues/${pr}/comments?per_page=100&page=${page}`);
    mine = some.find((c) => c.body?.startsWith(mark) && c.user && trusted(c.user));
  }
  if (!mine && empty) return console.log(`${at.repo}#${pr} changes no item or loop in the tracker`);
  const { html_url: url } = mine ? ask(at, `issues/comments/${mine.id}`, { body: `${mark}\n${body}` }, 'PATCH') : ask(at, `issues/${pr}/comments`, { body: `${mark}\n${body}` });
  console.log(`${mine ? 'edited' : 'wrote'} ${url}`);
}

// ---------- Issues and a board ----------
// What is linked is in the state's own room for extras: "extensions": {"github": …}, on the tracker (label, wave,
// board, branch) and on an item: the address of its issue, whether that was closed for it, and the status, board and column
// that both sides agreed on last.
function settings(s) {
  const { label = 'roadmap', wave = s.waves.at(-1)?.id, board, branch } = s.extensions?.github ?? {};
  if (!s.waves.length) die('the tracker has no wave yet; add one to "waves" first');
  if (typeof label !== 'string' || !label.trim() || label.includes(',')) die('extensions.github.label must name one label');
  if (!s.waves.some((w) => String(w.id) === String(wave))) die(`extensions.github.wave: unknown wave ${wave}`);
  if (board !== undefined && !/^[\w-]+\/[1-9]\d*$/.test(board)) die(`extensions.github.board must be <owner>/<number>, as in github.com/users/<owner>/projects/<number>, not ${JSON.stringify(board)}`);
  return { label, wave, board, branch };
}
// The repository by the name it has now: a remote may still hold an older one, and GitHub answers to both.
function present() {
  if (spawnSync('git', ['-C', ROOT, 'rev-parse', '--verify', '-q', 'HEAD']).status !== 0) die('nothing is committed here yet; commit and push first');
  const at = home(git('rev-parse', '--verify', 'HEAD')), { full_name: repo, default_branch: main } = ask(at, `/repos/${at.repo}`);
  return { ...at, repo, main };
}
// Two branches hold two states of one item, and would undo each other on GitHub, as would a clone that is behind.
function current(at, on = at.main) {
  const here = process.env.GITHUB_ACTIONS ? process.env.GITHUB_REF_NAME : git('branch', '--show-current');
  if (here !== on) die(`sync runs on ${on}, and this is ${here || 'no branch'}: two branches would undo each other. To use another, name it as extensions.github.branch in ${relative(ROOT, STATE)}`);
  const { sha } = ask(at, `commits/${encoded(on)}`);
  if (spawnSync('git', ['-C', ROOT, 'merge-base', '--is-ancestor', sha, 'HEAD']).status !== 0) die(`${on} is at ${sha.slice(0, 7)} on ${at.repo}, which is not here yet; pull first`);
}
const web = (at, n) => `https://${at.host}/${at.repo}/issues/${n}`;
// GitHub answers for an issue that was transferred with the one it became, elsewhere and under another number.
function fetched(at, n) {
  const { out, wrong } = gh(at, `issues/${n}`), i = out && JSON.parse(out);
  if (wrong) return { wrong, gone: /HTTP 4(04|10)/.test(wrong) };
  if (i.pull_request) return { wrong: 'it is a pull request' };
  return i.number === n && i.html_url.toLowerCase() === web(at, n).toLowerCase() ? { i } : { wrong: `it is ${i.html_url} now`, gone: true };
}
const issueOf = (it) => it.extensions?.github?.issue;
// The number of an issue by its address, if it is one of this repository's, whatever that was called at the time. A
// fork or a copy brings its items along, and the same number is another issue there.
function locate(at) {
  const same = new Map([[at.repo.toLowerCase(), true]]);
  return (url) => {
    const [, host, repo, n] = String(url).match(/^https:\/\/([^/]+)\/([^/]+\/[^/]+)\/issues\/(\d+)$/) ?? [], key = repo?.toLowerCase();
    if (host !== at.host) return undefined;
    if (!same.has(key)) {
      const { out, wrong } = gh(at, `/repos/${repo}`);
      if (wrong && !/HTTP 404/.test(wrong)) die(`cannot tell whether ${repo} is ${at.repo}: ${wrong}`);
      same.set(key, Boolean(out) && JSON.parse(out).full_name === at.repo);
    }
    return same.get(key) ? Number(n) : undefined;
  };
}
const remember = (it, what) => { it.extensions = { ...it.extensions, github: { ...it.extensions?.github, ...what } }; };
// An issue made for an item says so in its text, so it is found again when the state was never saved.
const TAG = '<!-- chief track item ', CLOSE = '<!-- /chief track item -->';
const tag = (where, id) => `${TAG}${encoded(where)}${id} -->`;
const about = (it, at, where) => [
  tag(where, it.id), `**${it.status}**${scoreTrail({ ...it, rounds: it.rounds?.slice(-10) })}${it.note ? `<br>${quiet(line(clip(it.note)).split(CLOSE).join(''))}` : ''}`,
  `<sub>\`${it.id}\` in [the tracker](https://${at.host}/${at.repo}/blob/HEAD/${encoded(where)}README.md). \`chief track sync\` rewrites this part; what is below it stays.</sub>`, CLOSE,
].join('\n\n');
const made = (at, where, id, i) => i.body?.includes(tag(where, id)) && may(at, i.user);   // anyone can write a tag
// Every issue that carries the label, by number. A pull request is an issue too, and is not meant.
function labelled(at, label) {
  const found = new Map();
  for (let page = 1, some; !some || some.length === 100; page++) {
    some = ask(at, `issues?state=all&labels=${encodeURIComponent(label)}&per_page=100&page=${page}`);
    for (const i of some) if (!i.pull_request) found.set(i.number, i);
  }
  return found;
}
// A board's columns are the options of its Status field, whatever they are called there. A status goes to the first
// of these that the board has, and a column stands for the first status that goes to it.
const word = (name) => String(name ?? '').toLowerCase().replace(/[^\p{L}\p{N}]/gu, '');
const COLUMNS = {
  todo: ['todo', 'backlog', 'ready'], 'in-progress': ['inprogress', 'doing'], review: ['review', 'inreview', 'inprogress', 'doing'], decision: ['decision', 'inprogress', 'doing'],
  blocked: ['blocked', 'inprogress', 'doing'], parked: ['parked', 'todo', 'backlog', 'ready'], done: ['done', 'completed'],
};
const column = (b, status) => COLUMNS[status].map((w) => b.columns.find((c) => word(c.name) === w)).find(Boolean);
function board(at, name) {
  const [owner, n] = name.split('/'), wrongs = [];
  for (const kind of ['users', 'orgs']) {
    const path = `/${kind}/${owner}/projectsV2/${n}`, fields = gh(at, `${path}/fields?per_page=100`);
    if (fields.wrong) { wrongs.push(fields.wrong); continue; }
    const status = JSON.parse(fields.out).find((f) => f.name === 'Status' && f.options);
    if (!status) return { wrong: 'it has no Status field' };
    const columns = status.options.map((o) => ({ id: o.id, name: o.name.raw ?? o.name })), cards = new Map();
    const items = gh(at, `${path}/items?per_page=100&fields=${status.id}`, undefined, 'GET', ['--paginate', '--jq', '.[] | tojson']);
    if (items.wrong) return items;
    for (const c of items.out.split('\n').filter(Boolean).map((l) => JSON.parse(l))) {
      const value = c.fields?.find((f) => f.id === status.id)?.value;
      if (c.content_type === 'Issue' && c.content?.html_url) cards.set(c.content.html_url.toLowerCase(), { id: c.id, archived: Boolean(c.archived_at), column: columns.find((o) => o.id === (value?.id ?? value))?.name });
    }
    return { name, path, field: status.id, columns, cards };
  }
  return { wrong: wrongs.join('; ') };
}

// One sync: what it says, what it sends, and what the state is to take over afterwards.
function syncing(at, where, s, dry) {
  const later = [], failed = (what, wrong) => { console.error(`roadmap-tracker: ${what}: ${wrong}`); process.exitCode = 2; run.tired ||= /rate limit|HTTP 429/i.test(wrong); };
  const run = {
    at, where, s, later, failed, number: locate(at),
    // To the state read here now, and to the one that is there when all is sent.
    take(change) { change(s); later.push(change); },
    say: (text) => console.log(text),
    took: (text) => console.log(`${dry ? 'would: ' : ''}${text}`),
    send(what, path, body, method) {
      if (dry) { console.log(`would: ${what}`); return {}; }
      const { out, wrong } = gh(at, path, body, method);
      if (wrong) failed(`${what} failed`, wrong); else console.log(what);
      return wrong ? undefined : out ? JSON.parse(out) : {};
    },
  };
  return run;
}
// Labelled issues nobody has linked yet: one made for an item is linked to it, any other becomes an item.
function bring(run, issues, wave) {
  const { s, at, where } = run;
  for (const i of [...issues.values()].sort((a, b) => a.number - b.number)) {
    if (s.items.some((it) => run.number(issueOf(it)) === i.number)) continue;
    const id = `issue-${i.number}`, own = s.items.find((it) => it.id === id || made(at, where, it.id, i));
    if (own && !issueOf(own)) {
      run.take((to) => { const it = to.items.find((x) => x.id === own.id); if (it && !issueOf(it)) remember(it, { issue: web(at, i.number) }); });
      run.took(`${own.id} is #${i.number}`);
    } else if (!own && i.state === 'open' && !(i.body?.includes(TAG) && may(at, i.user))) {
      const title = clip(i.title.replace(/\s+/g, ' ').replace(/\]\(/g, '] (').trim(), 200) || id, category = i.labels?.some((l) => word(l.name ?? l) === 'bug') ? 'fix' : 'feature';
      run.take((to) => { if (!to.items.some((x) => x.id === id)) to.items.push({ id, status: 'todo', category, source: web(at, i.number), wave, title, extensions: { github: { issue: web(at, i.number) } } }); });
      run.took(`#${i.number} is new here: ${id}, ${title}`);
    } else if (i.state === 'open') run.say(`#${i.number} is left out: ${own ? `${own.id} has another issue` : 'its text says that it was made for an item that is not here'}`);
  }
}
// The card of one item. Each side is held against what both last agreed on: a card that moved counts, unless the
// item changed as well, and where neither did there is nothing to do. The first time there is nothing to hold them
// against, and an item that is still to do gives way. Done is the operator's, both ways: a board moves a card there,
// and back, by itself when an issue is closed or opened again.
function card(run, b, it, n) {
  const { at } = run, was = it.status, want = column(b, was), last = it.extensions.github;
  const { column: seen, status: agreed, added } = last.board === b.name ? last : {}, changed = was !== (agreed ?? 'todo');
  if (!want) return run.failed(`the card of ${it.id}`, `the board has no column for ${was}, such as ${COLUMNS[was][0]}`);
  const settle = (status, name, made) => (status === agreed && name === seen && !added && !made) || run.take((to) => {
    const x = to.items.find((i) => i.id === it.id);
    if (!x || x.status !== was) return;   // it changed meanwhile, and the next sync sees to that
    x.status = status;
    remember(x, { status, column: name, board: b.name, added: made });
  });
  let c = b.cards.get(web(at, n).toLowerCase());
  if (!c && seen && !changed) return;   // somebody took it off the board
  if (c?.archived) {
    if (changed) run.say(`${it.id}: its card is archived, and stays so; it is ${was} here`);
    return settle(was, c.column);
  }
  if (c?.column === want.name) return settle(was, want.name);
  if (c?.column && word(c.column) === word(seen) && !changed) return settle(was, c.column);
  if (c?.column && word(c.column) !== word(seen)) {
    const to = ITEM_STATUSES.find((x) => column(b, x)?.name === c.column);
    // Many boards put a card that was just added into their first column, a moment after it was placed here.
    if (added && to === 'todo') run.say(`${it.id}: the board put its new card in ${c.column}, and it is ${was} here`);
    else if (changed) run.say(`${it.id}: its card is in ${c.column}, and it is ${was} here${agreed ? ' since' : ''}; the tracker decides`);
    else {
      const taken = to && ![to, was].includes('done') && !(seen && word(seen) === word(column(b, 'done')?.name));
      if (taken) run.took(`${it.id}: its card is in ${c.column}, so it is ${to} (was ${was})`);
      else run.say(`${it.id}: its card is in ${c.column}, and it stays ${was} here${to ? `; to change that, run: chief track set ${it.id} ${to}` : ''}`);
      return settle(taken ? to : was, c.column);
    }
  }
  const [owner, repo] = at.repo.split('/');
  const made = !c || undefined;
  c ??= run.send(`#${n} goes on the board`, `${b.path}/items`, { type: 'Issue', owner, repo, number: n });
  if (c && run.send(`#${n} goes to ${want.name}`, `${b.path}/items/${c.id}`, { fields: [{ id: b.field, value: want.id }] }, 'PATCH')) settle(was, want.name, made);
}
// The issue of one item. Only the part it was made with is rewritten, and only a done item closes one, once: who
// opens it again has something to say.
function issue(run, it, i) {
  const { at, where } = run, { closed } = it.extensions.github, done = it.status === 'done', change = {};
  const shut = (yes) => Boolean(closed) === yes || run.take((to) => { const x = to.items.find((y) => y.id === it.id); if (x?.status === it.status) remember(x, { closed: yes || undefined }); });
  const parts = ({ body: text }) => { const body = (text ?? '').replace(/\r\n/g, '\n'), start = body.indexOf(tag(where, it.id)); return { body, start, end: body.indexOf(CLOSE, start) }; };
  const next = ({ body, start, end }) => (start >= 0 && end > 0 ? body.slice(0, start) + about(it, at, where) + body.slice(end + CLOSE.length) : body);
  let now = parts(i);
  if (now.start >= 0 && now.end < 0) run.say(`${it.id}: #${i.number} is not brought up to date, for the line ${CLOSE} is gone from its text`);
  if (now.start < 0 && now.body.includes(TAG)) run.say(`${it.id}: #${i.number} is not brought up to date, for its text names another item. Put ${tag(where, it.id)} there instead`);
  if (next(now) !== now.body) {
    // The text goes back whole, so it is read again: somebody may have written in it since this sync began.
    const { i: fresh, wrong } = fetched(at, i.number);
    if (wrong) return run.failed(`${it.id}: #${i.number} could not be read again`, wrong);
    now = parts(fresh);
    if (next(now) !== now.body) change.body = next(now);
  }
  if (done && i.state === 'open' && !closed) Object.assign(change, { state: 'closed', state_reason: 'completed' });
  else if (done && i.state === 'open') run.say(`${it.id}: #${i.number} was opened again, and it is done here; close it, or take the item up again: chief track set ${it.id} todo`);
  else if (!done && i.state === 'closed') run.say(`${it.id}: #${i.number} is closed, and it is ${it.status} here; one of the two has to follow`);
  const sent = !Object.keys(change).length || run.send(`#${i.number} ${change.state ? 'is closed' : 'is brought up to date'}: ${it.id} is ${it.status}`, `issues/${i.number}`, change, 'PATCH');
  if (sent) shut(done);
}
// To the state as it is now: what was reported while GitHub was asked stays.
function keep(changes) {
  const s = load();
  for (const change of changes) change(s);
  commit(s);
}

// ---------- merging ----------
// What two sides made of their bases: of one, or of several where each branch had merged the other before. What only one
// side changed is taken from it, and lists are matched by id, rounds and shots by their time. clash(at, ours, theirs)
// decides where both say something different of the same thing.
function meet(bases, o, t, at, clash) {
  const kept = (x) => bases.some((b) => same(b, x)), [list, , field] = at, all = (test) => [o, t].every(test);
  if (same(o, t)) return o;
  // What one of several bases had may have been put back since, which only the fields can tell.
  const crossed = bases.length > 1 && at.length < 3 && all((x) => x && typeof x === 'object');
  if (!crossed && kept(o) !== kept(t)) return kept(t) ? o : t;
  const each = (of) => bases.map((b) => of(b ?? undefined)), find = (l, key, x) => l?.find((y) => String(y[key]) === x);
  if (list === 'loops' && at.length === 2 && o && t) {   // a report without a time is older than any with one
    const [mine, other] = [o, t].map((l) => Date.parse(l.updatedAt) || 0);
    if (mine !== other) return other > mine ? t : o;
  }
  if (at.length === 3 && field === 'doneAt' && o && t) return Date.parse(t) < Date.parse(o) ? t : o;
  if (at.length === 3 && ['rounds', 'shots'].includes(field) && all(Array.isArray)) {
    const lists = [o, t, ...bases.map((b) => b ?? [])];
    // Two that share a second are told apart only by what they say, and two that say the same by their number.
    const timed = lists.every((l) => l.every((x) => x.at) && new Set(l.map((x) => x.at)).size === l.length);
    const [mine, other, ...known] = lists.map((l) => {
      const by = new Map();
      for (const x of l) { const k = timed ? x.at : JSON.stringify(x); let n = 1; while (by.has(`${k} ${n}`)) n++; by.set(`${k} ${n}`, x); }
      return by;
    });
    const old = new Set(known.flatMap((l) => [...l.keys()])), fresh = (l) => [...l].filter(([k]) => !old.has(k));
    const was = [...old].map((k) => meet(known.map((l) => l.get(k)), mine.get(k), other.get(k), [...at, k.replace(/ \d+$/, '')], clash));
    const added = [...fresh(mine), ...fresh(other).filter(([k, x]) => !same(x, mine.get(k)))].map(([, x]) => x);
    let last = 0;   // one without a time stays behind the one it followed
    return [...was.filter((x) => x !== undefined), ...added].map((x) => [last = Date.parse(x.at) || last, x]).sort(([x], [y]) => x - y).map(([, x]) => x);
  }
  if (at.length === 1 && ['waves', 'items', 'loops'].includes(list) && all(Array.isArray)) {
    const ids = (l) => (l ?? []).map((x) => String(x.id)), [first, mine, other] = [ids(bases[0]), ids(o), ids(t)];
    // The order of the side that changed it, and what only the other has goes behind what it follows there.
    const moved = !same(mine.filter((id) => first.includes(id)), first.filter((id) => mine.includes(id)));
    const order = moved ? mine : other, rest = moved ? other : mine;
    rest.forEach((id, n) => { if (!order.includes(id)) order.splice(n && order.indexOf(rest[n - 1]) + 1, 0, id); });
    return order.map((id) => meet(each((b) => find(b, 'id', id)), find(o, 'id', id), find(t, 'id', id), [...at, id], clash)).filter((x) => x !== undefined);
  }
  if (all((x) => x && typeof x === 'object' && !Array.isArray(x))) {
    // What is remembered of an issue goes with that issue.
    if (list === 'items' && at[3] === 'github' && at.length === 4 && o.issue !== t.issue) {
      const was = (x) => bases.some((b) => b?.issue === x.issue);
      return was(o) === was(t) ? clash(at, o, t) : was(t) ? o : t;
    }
    const made = {};
    for (const k of new Set([...Object.keys(o), ...Object.keys(t)])) {
      if (list === 'items' && at.length === 2 && ['status', 'doneAt'].includes(k) && o.status !== t.status) continue;
      const v = meet(each((b) => b?.[k]), o[k], t[k], [...at, k], clash);
      if (v !== undefined) made[k] = v;
    }
    // A status and the day it was reached are one answer: reopened here and finished again there are two.
    if (list === 'items' && at.length === 2 && o.status !== t.status) {
      const reached = (x) => [x?.status, x?.doneAt], was = (x) => bases.some((b) => same(reached(b), reached(x)));
      made.status = was(o) === was(t) ? clash([...at, 'status'], o.status, t.status) : was(t) ? o.status : t.status;
      const { doneAt } = made.status === o.status ? o : t;
      if (doneAt) made.doneAt = doneAt; else delete made.doneAt;
    }
    return made;
  }
  return clash(at, o, t);
}
// The versions of the state that git could not join, stage → blob; none outside a conflict.
function stages() {
  const run = spawnSync('git', ['-C', ROOT, 'ls-files', '-u', '-z', '--', relative(ROOT, STATE)], { encoding: 'utf8' });
  return Object.fromEntries((run.stdout ?? '').split('\0').filter(Boolean).map((line) => { const [, blob, stage] = line.match(/^\d+ (\w+) (\d)/); return [stage, blob]; }));
}

const COMMANDS = {
  render(args) {
    if (args.some((a) => a !== '--check')) die(`render takes only --check, not ${args.join(' ')}`);
    const s = load(), page = compose(s);
    if (!args.includes('--check')) return publish(s, page);
    if (Object.entries(page).some(([path, body]) => !existsSync(path) || readFileSync(path, 'utf8') !== body)) {
      console.error('roadmap-tracker: README tracker is stale — run node scripts/roadmap-tracker.mjs');
      process.exit(1);
    }
  },
  set(args) {
    const [id, status, o] = parse(args, 'id status', ['note']);
    const s = load(), it = item(s, id);
    it.status = status;
    if (status === 'done') it.doneAt ??= nowIso(); else delete it.doneAt;
    if (o.note) it.note = o.note; else if (o.note === '') delete it.note;
    working(s, id);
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
    working(s, id);
    commit(s, r.at);
  },
  loop(args) {
    const [id, o] = parse(args, 'lane', ['status', 'item', 'stage', 'round', 'harness', 'machine', 'summary', 'title']);
    const s = load();
    let l = s.loops.find((x) => x.id === id);
    if (!l) { l = { id }; s.loops.push(l); }
    if (o.round !== undefined) o.round = number('round', o.round, 0);
    takeUp(l);
    Object.assign(l, o, { updatedAt: nowIso() });
    commit(s, l.updatedAt);
    mind('loops', id, process.env.CLAUDECODE && process.env.CLAUDE_CODE_SESSION_ID);
  },
  shot(args) {
    const [id, o] = parse(args, 'id', ['before', 'after', 'caption']);
    const s = load(), it = item(s, id);
    if (!o.before && !o.after) die('--before and/or --after required');
    const at = nowIso(), stamp = at.slice(0, 19).replace(/[-:]/g, '');
    if (!/^[A-Za-z0-9._-]+$/.test(id) || id.startsWith('.')) die(`${id} cannot name a directory for its shots`);
    // Both paths are looked at before either is copied, so a refused command leaves no file behind.
    // Each is tried from where the command was typed, then from the repo root.
    const dir = join(OUT, 'shots', id), shots = [];
    for (const which of ['before', 'after'].filter((k) => o[k])) {
      const from = [resolve(o[which]), join(ROOT, o[which])].find((p) => existsSync(p) && statSync(p).isFile());
      if (!from) die(`--${which}: no file at ${o[which]}`);
      const size = imageSize(readFileSync(from));
      if (!size) die(`--${which}: ${o[which]} is not a whole PNG or JPEG`);
      shots.push({ which, from, type: size[0], width: size[1], small: size[1] <= MAX_WIDTH && statSync(from).size <= MAX_BYTES });
    }
    mkdirSync(dir, { recursive: true });
    for (const { which, from, type, width, small } of shots) {
      // Always a new name, wherever the image lay: the next capture may be saved over this one, and
      // several shots of one item can land in the same second.
      let to, n = 1;
      do to = join(dir, `${stamp}${n > 1 ? `-${n}` : ''}-${which}.${small ? type : 'jpg'}`); while (n++ && existsSync(to));
      leftovers.add(to);   // until the state names it
      if (small) copyFileSync(from, to); else shrink(from, to, width);
      o[which] = relative(ROOT, to);
    }
    const sh = { ...o, at };
    (it.shots ??= []).push(sh);
    commit(s, sh.at);
    const ignored = spawnSync('git', ['-C', ROOT, 'check-ignore', '--', ...['before', 'after'].filter((k) => o[k]).map((k) => o[k])], { encoding: 'utf8' }).stdout?.trim();
    if (ignored) console.error(`roadmap-tracker: Git ignores ${ignored.replace(/\n/g, ' and ')}; add it with git add -f, or GitHub shows a broken picture`);
  },
  add(args) {
    const [id, o] = parse(args, 'id', ['wave', 'title', 'status', 'source', 'category', 'note', 'target']);
    const s = load();
    if (!o.wave || !o.title) die('--wave and --title required');
    if (o.target !== undefined) o.target = number('target', o.target, 1, 10, false);
    const wave = s.waves.find((w) => String(w.id) === o.wave) || die(`no wave ${o.wave}; add it to "waves" in ${relative(ROOT, STATE)}`);
    s.items.push({ id, status: 'todo', category: 'feature', source: '', ...o, wave: wave.id });
    commit(s);
  },
  // From git's own three versions, not from the text it left behind, in which an item may be cut in half.
  merge(args) {
    const [{ take }] = parse(args, '', ['take']);
    if (take !== undefined && !['ours', 'theirs'].includes(take)) die(`--take must be ours or theirs, not "${take}"`);
    const state = relative(ROOT, STATE), of = stages(), marked = () => /^<{7,} /m.test(existsSync(STATE) ? readFileSync(STATE, 'utf8') : '');
    const held = git('ls-files', '-u', '-z', '--', relative(ROOT, OUT), 'README.md').split('\0').filter(Boolean).map((line) => line.slice(line.indexOf('\t') + 1));
    // Where git joins a file as text it leaves marks. Where it does not, it leaves one side whole.
    const joins = (path) => /: (unspecified|set|text)$/.test(git('check-attr', 'merge', '--', path).trim());
    if (!of[2] && !of[3]) {
      if (marked()) die(`${state} was added with its conflict in it. Bring that back with git checkout -m -- ${state}, or, where that changes nothing, settle it by hand; then run this again`);
      // Or the README was added with marks where the section is, which is drawn anew.
      const torn = existsSync(README) && new RegExp(`${START}(?:(?!${END})[^])*?^<{7,} `, 'm').test(readFileSync(README, 'utf8'));
      if (!held.length && !torn) return console.log('no merge conflict in the tracker');
      if (!existsSync(STATE)) die(`the tracker is removed here. Remove the rest of it too: git rm -r ${relative(ROOT, OUT)}, and its section in README.md`);
    } else if (!of[2] || !of[3]) die(`${of[2] ? 'theirs' : 'ours'} has no tracker, and ${of[2] ? 'ours' : 'theirs'} reported to it. Keep it with git add ${state}, or remove it with git rm ${state}; then run this again`);
    const by = (path) => relative(ROOT, path);
    let written;
    const retry = '\nSettle that by hand, and run this again.';
    // What git left has marks in it, or is one side's where git does not join. Anything else somebody settled by hand.
    const settled = !of[2] || !(marked() || (!joins(state) && [of[2], of[3]].includes(git('hash-object', '--', state))));
    if (of[2] && settled && take) die(`${state} is settled already, so there is nothing for --take to decide. Run this without it, or bring the conflict back with git checkout -m -- ${state}`);
    if (!settled) {
      const read = (from, name) => { wayOut = `\nThat is in ${name}, as it was committed. Settle ${state} here by hand, git add it and run this again.`; const text = git('show', `${from}:./${state}`); if (/^<{7,} /m.test(text)) die('a merge conflict was committed with the tracker'); const x = load(text, `the tracker of ${name}`); sound(x); wayOut = ''; delete x.updated; x.schemaVersion = VERSIONS.at(-1); return x; };
      const merging = spawnSync('git', ['-C', ROOT, 'rev-parse', '-q', '--verify', 'MERGE_HEAD'], { encoding: 'utf8' }).stdout.trim();
      const older = merging ? spawnSync('git', ['-C', ROOT, 'merge-base', '--all', 'HEAD', merging], { encoding: 'utf8' }).stdout.split('\n').filter(Boolean) : [];
      // Of several common ancestors git makes one by joining them as text, which may be no tracker at all.
      const bases = older.length > 1 ? older.filter((sha) => git('ls-tree', '--name-only', sha, '--', `./${state}`)).map((sha) => read(sha, `the common ancestor ${sha.slice(0, 7)}`)) : of[1] ? [read(':1', 'the common ancestor')] : [];
      const ours = read(':2', 'ours'), theirs = read(':3', 'theirs'), sides = { ours, theirs }, open = [];
      const s = meet(bases.length ? bases : [undefined], ours, theirs, [], (at, o, t) => {
        if (!take) open.push(`  ${at.join(' · ')}: ours ${o === undefined ? 'has none' : clip(JSON.stringify(o), 160)}, theirs ${t === undefined ? 'has none' : clip(JSON.stringify(t), 160)}`);
        return take === 'theirs' ? t : o;
      });
      // Where one side removed what the other goes on naming: a wave with a new item in it, an item a loop is on.
      for (const [kind, from, key] of [['waves', 'items', 'wave'], ['items', 'loops', 'item'], ['waves', 'items', 'wave']]) {
        for (const x of [...s[from]]) {
          const is = (y) => String(y.id) === String(x[key]), holder = ['ours', 'theirs'].find((name) => sides[name][kind].some(is));
          if (x[key] === undefined || s[kind].some(is) || !holder) continue;
          if (!take) open.push(`  ${kind} · ${x[key]}: ${holder} has it, and the other side removed it; ${from} · ${x.id} names it`);
          else if (take === holder) {   // back to its place, behind what it follows there
            const there = sides[holder][kind], n = there.findIndex(is), before = there.slice(0, n).map((y) => String(y.id));
            s[kind].splice(s[kind].findLastIndex((y) => before.includes(String(y.id))) + 1, 0, there[n]);
          }
          else if (key === 'item') delete x.item;
          else {
            // Without its wave, an item is where the side that was taken has it. One which that side never had goes.
            const there = sides[take].items.find((y) => y.id === x.id);
            if (there) x.wave = there.wave; else { s.items = s.items.filter((y) => y !== x); console.log(`${x.id} is not taken over: it was added in wave ${x.wave}, which ${take} removed`); }
          }
        }
      }
      if (open.length) die(`both sides changed the same, and differently:\n${[...new Set(open)].join('\n')}\nNothing was changed. Settle ${state} by hand, git add it and run this again; or --take ours or --take theirs decides all of these; ours is what HEAD has, which in a rebase is the branch you rebase onto`);
      for (const it of s.items) if (it.status !== 'done') delete it.doneAt;
      wayOut = retry;
      written = commit(s).map(by);
    } else {
      wayOut = retry;
      const s = load(), page = compose(s);
      publish(s, page);
      written = [state, ...Object.keys(page).map(by)];
    }
    wayOut = '';
    // The README is the person's wherever it conflicts outside the section, or git did not join it: one side removed it, say.
    const sides = held.filter((path) => path === 'README.md').length;
    const mine = sides && (/^(<{7,}|>{7,}) /m.test(readFileSync(README, 'utf8')) || !joins('README.md') || !['2', '3'].every((n) => git('ls-files', '-u', '--', 'README.md').includes(` ${n}\t`)));
    git('add', '--', ...written.filter((path) => path !== 'README.md' || !mine));
    const gone = held.filter((path) => /\/wave-[^/]*\.svg$/.test(path) && !written.includes(path));
    if (gone.length) git('rm', '-q', '-f', '--', ...gone);   // the bar of a wave that is no more
    const left = git('diff', '--name-only', '--diff-filter=U');
    console.log(`the tracker is settled and staged${left ? `. Still open:\n${left.replace(/^/gm, '  ')}` : '; go on with the merge or the rebase'}`);
  },
  // Called by Claude Code, with the event on stdin. It speaks for a loop only when the session was the last to report
  // it, writes only what has changed, and never fails: a hook that does can keep the session from stopping.
  hook([root]) {
    process.on('exit', () => { process.exitCode = 0; });
    console.log = () => {};
    const event = readFileSync(0, 'utf8'), e = JSON.parse(event), id = e.session_id;
    const agent = /^Subagent(Start|Stop)$/.test(e.hook_event_name) && e.agent_type && e.agent_id, halt = agent ? undefined : root ? e.halt : halted(e);
    if (!id || (!agent && !halt)) return;
    // The loop may report from any worktree of this repository, wherever the session stands. Each is done by a process of its own.
    if (!root) {
      const { sent, checkouts } = claims(id, agent), start = e.hook_event_name === 'SubagentStart';
      if (start && checkouts.reduce((n, x) => n + Object.keys(x.runs).length, 0) !== 1) return;   // nobody has said for which
      // The runs and the tracker each by themselves: one that cannot be read does not keep the other from being written.
      const jobs = checkouts.flatMap(({ root: at, runs, loops, sent: here }) => [...(Object.keys(runs).length || here ? [{ at, own: { runs, loops: {} } }] : []), ...(Object.keys(loops).length && !agent ? [{ at, own: { runs: {}, loops } }] : [])]);
      for (const { at, own } of jobs) {
        spawnSync(process.execPath, [fileURLToPath(import.meta.url), 'hook', at], { env: { ...process.env, ROADMAP_ROOT: at }, input: JSON.stringify({ ...e, halt, own, sent }), stdio: ['pipe', 'ignore', 'inherit'] });
      }
      return;
    }
    lock(200);
    // The record has the last word: another clone may have taken the loop over, and what it wrote was pulled since.
    const mine = minded().held, still = (kind) => Object.keys(e.own[kind]).filter((lane) => !(mine[kind][lane]?.at > e.own[kind][lane]));
    const all = still('runs').map(openRun).filter((x) => x?.run.nativeSessions.at(-1)?.id === `claude:${id}`), active = all.filter((x) => x.run.status === 'active');
    if (e.hook_event_name === 'SubagentStart') {
      // The one round open in it is what the agent is for, or else the one stage at work. Otherwise nobody has said.
      if (all.length !== 1) return;
      const [{ run }] = all, { stages } = run.lanes[0], rounds = stages.flatMap((s) => s.rounds.filter((x) => ROUND_OPEN.includes(x.status)).map((x) => ({ stageId: s.id, roundId: x.id })));
      const open = rounds.length ? rounds : stages.filter((s) => ['running', 'judging'].includes(s.status)).map((s) => ({ stageId: s.id, roundId: null }));
      return note((m) => { m.agents[agent] = { run: run.id, link: { laneId: run.lanes[0].id, ...(open.length === 1 ? open[0] : { stageId: null, roundId: null }) } }; });
    }
    if (agent) {
      const { sent } = e, open = all.find(({ run }) => run.id === sent?.run);
      if (open) {
        const { run } = open, key = `claude:${agent}`, last = run.nativeSessions.at(-1);
        run.nativeSessions = [{ schemaVersion: 'chief.native-session/v1', id: key, provider: 'claude', externalId: agent, status: 'complete', observedAt: nowIso(), attribution: 'hook', links: [...(run.nativeSessions.find((x) => x.id === key)?.links ?? []).filter((x) => !same(x, sent.link)), sent.link], extensions: { 'claude-code': { agentType: e.agent_type, parentSessionId: id } } }, ...run.nativeSessions.filter((x) => x.id !== key)];
        saveRun(open, { hook: true, harness: 'claude', session: id, seen: last?.attribution === 'hook' ? last.status : undefined }, '');
      }
      return note((m) => { delete m.agents[agent]; });
    }
    for (const open of active) {
      open.run.status = 'paused';
      open.run.runtime.pauseReasons.push(halt[1]);
      saveRun(open, { hook: true, harness: 'claude', session: id, seen: halt[0] }, '');
    }
    if (!existsSync(STATE)) return;
    const s = load(), rows = s.loops.filter((l) => l.status === 'active' && still('loops').includes(l.id) && !(Date.parse(l.updatedAt) > e.own.loops[l.id]));
    if (!rows.length) return;
    // What to go back to is in the row, for the next report may come from another clone.
    for (const l of rows) Object.assign(l, { extensions: { ...l.extensions, held: { stage: l.stage } }, status: 'paused', stage: halt[1], updatedAt: nowIso() });
    commit(s);
  },
  run([what, ...args]) {
    if (!Object.hasOwn(RUN, what ?? '')) die(`run takes ${Object.keys(RUN).join(', ')}${what ? `, not ${what}` : ''}`);
    RUN[what](args);
  },
  // Writes nothing here, and on GitHub only what the commit already says. Only a GitHub App may make a check
  // run, and in Actions gh is one; a person's own gh makes commit statuses.
  checks(args) {
    const [dry, rest] = command(args), [o] = parse(rest, '', ['sha']);
    const sha = git('rev-parse', '--verify', '--end-of-options', `${o.sha ?? 'HEAD'}^{commit}`);
    const short = sha.slice(0, 7), path = `./${relative(ROOT, STATE)}`;
    if (!git('ls-tree', '--name-only', sha, '--', path)) return console.log(`no tracker in ${short}`);
    const s = load(git('show', `${sha}:${path}`), `the tracker in ${short}`);
    sound(s);
    const found = reports(s, Number(git('show', '-s', '--no-show-signature', '--format=%ct', sha)) * 1000);
    if (!found.length) return console.log(`no loop to publish at ${short}`);
    const runs = Boolean(process.env.GITHUB_ACTIONS), kind = runs ? 'check run' : 'commit status', at = home(sha);
    const page = `https://${at.host}/${at.repo}/blob/${sha}/${encoded(prefix())}README.md`;
    for (const { name, done, title, when, summary } of found) {
      const age = ` · reported ${when}`, line = [...title].slice(0, 140 - age.length).join('') + age;   // 140 is what a status takes
      let wrong = '';
      // Never a failure: red means that the build is broken, and a loop that waits has not broken it.
      if (!dry && runs) ({ wrong } = gh(at, 'check-runs', { name, head_sha: sha, status: 'completed', conclusion: done ? 'success' : 'neutral', output: { title: line, summary: `${cut(summary)}\n\n[The tracker in this commit](${page})` } }));
      else if (!dry) ({ wrong } = gh(at, `statuses/${sha}`, { context: plain(name), state: done ? 'success' : 'pending', target_url: page, description: plain(line) }));
      if (wrong) { console.error(`roadmap-tracker: ${name} was not published on ${at.host}/${at.repo}@${short}: ${wrong}`); process.exitCode = 2; }
      else console.log(`${dry ? 'would publish' : 'published'} ${kind} ${name} on ${at.host}/${at.repo}@${short}: ${line}`);
    }
  },
  // One comment per pull request and tracker, found again by its first line. It describes the pull request's own
  // head on GitHub, so nothing here has to be committed, or fetched.
  comment(args) {
    const [dry, rest] = command(args), [o] = parse(rest, '', ['pr']);
    const at = home(git('rev-parse', '--verify', 'HEAD')), where = prefix();
    const event = process.env.GITHUB_ACTIONS && JSON.parse(readFileSync(process.env.GITHUB_EVENT_PATH, 'utf8')).pull_request?.number;
    const named = o.pr === undefined ? event : number('pr', o.pr, 1);
    let all = [[at, named]];
    if (!named) {
      const sha = git('rev-parse', 'HEAD'), none = `no open pull request has ${sha.slice(0, 7)} on ${at.repo}`;
      all = ask(at, `commits/${sha}/pulls`).filter((p) => p.state === 'open').map((p) => [{ ...at, repo: p.base.repo.full_name }, p.number]);
      // For a commit on the default branch GitHub names only what it merged. One from there is found by its branch.
      const branch = process.env.GITHUB_ACTIONS ? process.env.GITHUB_REF_NAME : git('branch', '--show-current');
      if (!all.length && branch) {
        all = ask(at, `pulls?state=open&head=${encodeURIComponent(`${at.repo.split('/')[0]}:${branch}`)}`).filter((p) => p.head.sha === sha).map((p) => [at, p.number]);
      }
      // Asked about a fork's commit, GitHub may name the parent's pull request, where the fork's own workflow may not write.
      if (process.env.GITHUB_ACTIONS) all = all.filter(([to]) => to.repo === at.repo);
      // A push to a branch that has none is nothing wrong.
      if (!all.length) return process.env.GITHUB_ACTIONS ? console.log(none) : die(`${none}. Push it, or name one with --pr; from a fork, name the repository too, as GH_REPO=owner/repo`);
    }
    for (const [to, pr] of all) remark(to, where, pr, dry);
  },
  // Ties an item to an issue: a new one, or the one named; or lets go of it.
  link(args) {
    const [dry, rest] = command(args), [id, o] = parse(rest, 'id', ['issue']);
    if (!dry) lock();   // two at once would open two issues
    const s = load(), it = item(s, id), has = issueOf(it), { label } = settings(s);
    sound(s);
    const tie = (issue) => keep([(to) => {
      const x = item(to, id), { github, ...others } = x.extensions ?? {};
      if (issue || Object.keys(others).length) x.extensions = { ...others, ...(issue && { github: { issue } }) }; else delete x.extensions;
    }]);
    if (o.issue === 'none') {
      if (!dry) tie();
      return console.log(`${dry ? 'would untie ' : ''}${id}${dry ? '' : ' is tied to no issue'}${has ? `. Take the label ${label} off ${has}, or the next sync takes it in again` : ''}`);
    }
    const at = present(), where = prefix(), local = locate(at);
    let n = o.issue === undefined ? undefined : number('issue', o.issue, 1);
    if (has && (n === undefined || local(has) === n)) return console.log(`${id} is ${has} already`);
    n ??= [...labelled(at, label).values()].find((i) => made(at, where, id, i))?.number;
    const other = n && s.items.find((x) => x !== it && local(issueOf(x)) === n);
    if (other) die(`#${n} is ${other.id} already`);
    const wrong = o.issue !== undefined && fetched(at, n).wrong;
    if (wrong) die(`cannot use #${n}: ${wrong}`);
    if (dry) return console.log(n ? `would tie ${id} to #${n}` : `would open an issue on ${at.host}/${at.repo}, labelled ${label}: ${it.title}`);
    if (!n) {
      const i = ask(at, 'issues', { title: clip(it.title, 250), body: about(it, at, where), labels: [label] });
      n = i.number;
      if (!i.labels?.some((l) => (l.name ?? l).toLowerCase() === label.toLowerCase())) console.error(`roadmap-tracker: ${at.repo} did not let you label #${n}. Commit this link: nothing else finds an issue again when who opened it may not write here`);
    }
    tie(web(at, n));
    console.log(`${id} is ${web(at, n)}`);
  },
  // Both ways, for linked items and for labelled issues that are not items yet. Nothing else is touched.
  sync(args) {
    const [dry, rest] = command(args); parse(rest, '', []);
    const s = load(), { label, wave, board: name, branch } = settings(s);
    sound(s);
    const at = present();
    current(at, branch);
    const run = syncing(at, prefix(), s, dry), issues = labelled(at, label);
    bring(run, issues, wave);
    const linked = s.items.filter(issueOf), holders = (n) => linked.filter((x) => run.number(issueOf(x)) === n), b = name && linked.length ? board(at, name) : undefined;
    if (b?.wrong) run.failed(`the board ${name} was left out`, b.wrong);
    for (const it of linked) {
      if (run.tired) { run.failed('stopped', 'GitHub takes no more for now; run it again later, and it goes on from here'); break; }
      const url = issueOf(it), n = run.number(url), { i, wrong, gone } = n === undefined ? { wrong: `sync works on ${at.host}/${at.repo}`, gone: true } : issues.has(n) ? { i: issues.get(n) } : fetched(at, n);
      if (gone) run.failed(`${it.id} is left as it is, for ${url} is not its issue here`, `${wrong}. To tie it to another, or to none: chief track link ${it.id} --issue <number|none>`);
      else if (wrong) run.failed(`${it.id}: ${url} could not be read`, wrong);
      if (wrong) continue;
      if (holders(n).length > 1) { run.failed(`${it.id} is left as it is`, `#${n} is the issue of ${holders(n).map((x) => x.id).join(' and ')}. Let go of one: chief track link <id> --issue none`); continue; }
      if (b && !b.wrong) card(run, b, it, n);
      if (!run.tired) issue(run, it, i);
    }
    if (run.later.length && !dry) { lock(); keep(run.later); }   // not before: nobody waits for GitHub
    if (!linked.length) console.log(`no item is linked to an issue, and none is labelled ${label} on ${at.host}/${at.repo}`);
  },
};

// Imported (chief's portfolio board reuses the bars), this file defines and does nothing.
if (process.argv[1] && realpathSync(process.argv[1]) === fileURLToPath(import.meta.url)) {
  let [cmd = 'render', ...args] = process.argv.slice(2);
  if (cmd === '--check') { cmd = 'render'; args = ['--check', ...args]; }
  if (!Object.hasOwn(COMMANDS, cmd)) die(`unknown command ${cmd}; one of ${Object.keys(COMMANDS).join(', ')}`);
  if (!['merge', 'run', 'hook'].includes(cmd) && !args.includes('--check') && !['checks', 'comment'].includes(cmd) && Object.keys(stages()).length) die(`${relative(ROOT, STATE)} is in a merge conflict; 'chief track merge', or this file's own merge command, settles it`);
  if (!args.includes('--check') && !['checks', 'comment', 'link', 'sync', 'hook'].includes(cmd)) lock();
  // A file or folder that the system refuses is said in one line, like every other refusal.
  try { COMMANDS[cmd](args); } catch (e) { if (!e.syscall) throw e; die(e.message); }
}

export { COLOR, ITEM_STATUSES, LOOP_ICON, bar, cell, counts, fmtDate };
