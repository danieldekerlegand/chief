// The pieces every screen is made of. `html` escapes whatever it is given unless a piece made it.
import { time } from './model.js';

const ESCAPES = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
const put = (value) => (value == null || value === false || value === true ? '' : Array.isArray(value) ? value.map(put).join('') : value.markup !== undefined ? value.markup : String(value).replace(/[&<>"']/g, (c) => ESCAPES[c]));
export const html = (strings, ...values) => ({ markup: strings.reduce((out, part, i) => out + put(values[i - 1]) + part) });

const MINUTE = 60e3, HOUR = 60 * MINUTE, DAY = 24 * HOUR;
export const span = (ms) => (ms < MINUTE ? 'under a minute' : ms < HOUR ? `${Math.floor(ms / MINUTE)}m` : ms < 48 * HOUR ? `${Math.floor(ms / HOUR)}h${ms < 10 * HOUR && Math.floor((ms % HOUR) / MINUTE) ? ` ${Math.floor((ms % HOUR) / MINUTE)}m` : ''}` : `${Math.floor(ms / DAY)}d`);
export const ago = (at, now) => (at === null ? 'Unknown' : now - at < MINUTE ? (at - now > MINUTE ? `in ${span(at - now)}` : 'Just now') : `${span(now - at)} ago`);
export const short = (at, now) => (at === null ? '?' : now - at < MINUTE ? 'now' : span(now - at).replace(/ .*/, ''));
export const when = (at) => (at === null ? 'an unknown time' : new Date(at).toLocaleString(undefined, { weekday: 'short', day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' }));
export const plural = (n, one, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
export const sentence = (text) => { const s = String(text || ''); return s.charAt(0).toUpperCase() + s.slice(1); };
export const link = (url) => { try { const to = new URL(url); return ['http:', 'https:'].includes(to.protocol) ? to.href : null; } catch { return null; } };

const ICONS = {
  running: html`<circle class="pulse" cx="8" cy="8" r="5.5"/><circle cx="8" cy="8" r="2" fill="currentColor" stroke="none"/>`,
  passed: html`<circle cx="8" cy="8" r="6"/><path d="m5.4 8.2 1.8 1.8 3.5-3.8"/>`, capped: html`<circle cx="8" cy="8" r="6"/><path d="M5 8h6"/>`,
  waiting: html`<path d="M8 2.2 14.2 13H1.8zM8 6.6v2.6M8 11.1v.1"/>`, quiet: html`<circle cx="8" cy="8" r="6"/><path d="M8 4.8V8l2 1.6"/>`,
  blocked: html`<circle cx="8" cy="8" r="6"/><path d="m3.9 3.9 8.2 8.2"/>`, failed: html`<circle cx="8" cy="8" r="6"/><path d="m6 6 4 4m0-4-4 4"/>`,
  paused: html`<path d="M5.7 4v8M10.3 4v8"/>`, idle: html`<circle cx="8" cy="8" r="6"/>`, todo: html`<circle cx="8" cy="8" r="6"/>`, unknown: html`<path d="M5.8 6a2.3 2.3 0 1 1 3.4 2c-.8.5-1.2.9-1.2 1.7M8 12v.1"/>`,
  skipped: html`<path d="M4 8h8"/>`, stopped: html`<rect x="4" y="4" width="8" height="8" rx="1.5"/>`,
};
Object.assign(ICONS, { needs: ICONS.waiting, done: ICONS.passed, ended: ICONS.passed, queued: ICONS.todo });
export const WORDS = { needs: 'Waiting on you', running: 'Running', quiet: 'Gone quiet', blocked: 'Blocked', paused: 'Paused', idle: 'Idle', queued: 'Queued', unknown: 'Unknown', ended: 'Finished', done: 'Complete', stopped: 'Stopped', failed: 'Failed',
  passed: 'Passed', capped: 'Capped', waiting: 'Waiting on you', todo: 'Not started', skipped: 'Skipped' };
export const icon = (state) => html`<svg class="icon" viewBox="0 0 16 16" aria-hidden="true">${ICONS[state] || ICONS.unknown}</svg>`;
export const badge = (state, words = WORDS[state] || state) => html`<span class="state is-${state}">${icon(state)}${words}</span>`;
export const empty = (title, text) => html`<div class="panel empty"><strong>${title}</strong>${text}</div>`;

const ORDER = ['passed', 'capped', 'skipped', 'running', 'waiting', 'blocked', 'failed', 'paused', 'unknown', 'todo'];
export const tally = (stages) => ORDER.map((status) => [status, stages.filter((s) => s.status === status).length]).filter(([, n]) => n);
const spell = (stages) => tally(stages).map(([status, n]) => `${n} ${WORDS[status].toLowerCase()}`).join('\n');

/** A loop on a shared roadmap is as far as its own item is: the last score, against the score it needs. */
export function reach(stage, roadmap) {
  const last = stage?.rounds.filter((r) => r.score !== null).at(-1), bar = last?.bar ?? stage?.target ?? null;
  const tip = `${stage ? stage.title : 'No item named'}${last ? `\n${plural(stage.rounds.length, 'round')}: ${stage.rounds.map((r) => r.score ?? '?').join(', ')}` : ''}${roadmap}`;
  if (!last) return html`<div class="meter" data-tip="${tip}"><div class="bar"></div><small>${stage?.seen ? 'Unscored' : 'No rounds yet'}</small></div>`;
  return html`<div class="meter" data-tip="${tip}"><div class="bar scored ${hit(last) ? 'is-passed' : 'is-running'}"><i style="width:${last.score * 10}%"></i>${bar ? html`<b style="left:${bar * 10}%"></b>` : ''}</div>
    <small class="num"><b>Scored ${last.score}</b>${bar ? `, needs ${bar}` : ''}</small></div>`;
}

/** How far along: one block a stage while they can be told apart, one bar when there are too many. */
export function meter(progress, stages, unit) {
  if (!progress) return html`<div class="meter" data-tip="Its source does not say how far along it is"><small class="faint">Not reported</small></div>`;
  const { done, total, percent, label } = progress;
  const bar = !stages.length ? html`<div class="bar is-passed">${percent ? html`<i style="width:${percent}%"></i>` : ''}</div>`
    : stages.length <= 24 ? html`<div class="steps">${stages.map((s) => html`<i class="is-${s.status}"></i>`)}</div>`
      : html`<div class="bar">${tally(stages).filter(([status]) => status !== 'todo').map(([status, n]) => html`<i class="is-${status}" style="width:${(n * 100) / stages.length}%"></i>`)}</div>`;
  return html`<div class="meter" ${stages.length ? html`data-tip="${spell(stages)}"` : ''}>${bar}<small class="num"><b>${percent}%</b> ${total === null ? label : `${done} of ${total} ${unit}`}</small></div>`;
}

export const hit = (round) => (round.score !== null && round.bar !== null ? round.score >= round.bar && !round.blockers && !round.majors : round.status === 'passed' ? true : round.score === null && round.status !== 'failed' ? null : false);
export const judged = (r) => [r.score !== null ? `Scored ${r.score}` : WORDS[r.status] || sentence(r.status.replace(/-/g, ' ')), r.blockers ? plural(r.blockers, 'blocker') : '', r.majors ? plural(r.majors, 'major') : ''].filter(Boolean).join(', ');
const about = (r) => `${r.title ? `${r.title}\n` : ''}Round ${r.number}: ${judged(r).toLowerCase()}\n${when(r.at)}`;
const look = (r) => (hit(r) ? 'hit' : hit(r) === null ? 'none' : r.blockers ? 'bad' : '');

/** The same stretch of time in every row: what was judged on the left, what comes next right of now. */
export function axis(now, range) {
  const ahead = range / 5, from = now - range, whole = range + ahead;
  return { from, to: now + ahead, now, at: (t) => ((t - from) * 100) / whole, has: (t) => t !== null && t >= from && t <= now + ahead, range };
}
// Rounds too close to tell apart share one mark, which says how many they are.
export function dots(rounds, scale) {
  const near = [];
  for (const r of rounds) (near.length && scale.at(r.at) - scale.at(near.at(-1)[0].at) < 3.6 ? near.at(-1) : near[near.push([]) - 1]).push(r);
  return near.map((all) => html`<i class="dot ${look(all.at(-1))} ${all.length > 1 ? 'many' : ''}" style="left:${scale.at(all.at(-1).at)}%" data-tip="${all.length > 1 ? all.slice(-6).map((r) => `${when(r.at)}: ${judged(r).toLowerCase()}`).join('\n') : about(all[0])}">${all.length > 1 ? all.length : ''}</i>`);
}
export function timeline(loop, scale) {
  const spans = loop.sessions.filter((s) => s.started !== null && s.updated !== null && s.updated >= scale.from);
  const rounds = loop.rounds.filter((r) => scale.has(r.at)), next = loop.next !== null && scale.has(loop.next) ? loop.next : null;
  const words = [rounds.length ? `${plural(rounds.length, 'round')}, the last ${judged(rounds.at(-1)).toLowerCase()}` : 'No rounds', loop.next !== null ? `${loop.overdue ? 'was due' : 'wakes'} ${when(loop.next)}` : ''].filter(Boolean).join(', ');
  return html`<div class="time" role="img" aria-label="${words}">
    ${spans.map((s) => html`<i class="span" style="left:${Math.max(0, scale.at(s.started))}%;right:${100 - scale.at(s.updated)}%" data-tip="Session: ${s.title}\n${when(s.started)} to ${when(s.updated)}"></i>`)}
    <i class="now" style="left:${scale.at(scale.now)}%"></i>
    ${scale.has(loop.updated) ? html`<i class="heard" style="left:${scale.at(loop.updated)}%" data-tip="Last heard from ${when(loop.updated)}"></i>` : ''}
    ${dots(rounds, scale)}
    ${next !== null ? html`<i class="wake ${loop.overdue ? 'late' : ''}" style="left:${scale.at(next)}%" data-tip="${loop.overdue ? 'Was due' : 'Wakes'} ${when(next)}"></i>` : ''}</div>`;
}
export function ticks(scale) {
  const day = scale.range <= DAY;
  return html`<div class="axis"><span style="left:0">${day ? '24h ago' : `${Math.round(scale.range / DAY)}d ago`}</span><span style="left:${scale.at(scale.now - scale.range / 2)}%">${day ? '12h' : `${(scale.range / 2 / DAY).toFixed(1).replace('.0', '')}d`}</span><span style="left:${scale.at(scale.now)}%">Now</span></div>`;
}

export const marks = (rounds) => html`<span class="marks">${rounds.slice(-5).map((r) => html`<span class="mark ${look(r)}" data-tip="${about(r)}">${r.score ?? (hit(r) ? '✓' : hit(r) === false ? '✕' : '·')}</span>`)}</span>`;

export function chart(stage) {
  const all = stage.rounds.filter((r) => r.score !== null), bar = all.at(-1)?.bar ?? stage.target;
  if (!all.length) return '';
  const last = Math.max(stage.cap || 0, all.length, 5), x = (i) => ((i + 0.5) * 100) / last, y = (score) => 100 - ((score - 1) * 100) / 9;
  return html`<div class="chart" role="img" aria-label="Scores by round: ${all.map((r) => r.score).join(', ')}${bar ? `. The bar is ${bar}` : ''}">
    ${[1, 4, 7, 10].map((n) => html`<div class="grid" style="top:${y(n)}%"><span class="num">${n}</span></div>`)}
    ${bar ? html`<div class="grid goal" style="top:${y(bar)}%"><em>Bar ${bar}</em></div>` : ''}
    <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true"><polyline vector-effect="non-scaling-stroke" points="${all.map((r, i) => `${x(i)},${y(r.score)}`).join(' ')}"/></svg>
    ${all.map((r, i) => html`<i class="dot ${look(r)}" style="left:${x(i)}%;top:${y(r.score)}%" data-tip="${about(r)}"></i><span class="x num" style="left:${x(i)}%">${r.number}</span>`)}</div>`;
}

const image = (path) => (link(path) ? path : `api/v1/image?path=${encodeURIComponent(path)}`);
export function shot(s, now, where) {
  const both = s.before && s.after, name = s.caption || 'Screenshot';
  return html`<figure class="panel shot"><div class="frame">
      <img src="${image(s.after || s.before)}" alt="${both ? 'After: ' : ''}${name}" loading="lazy">
      ${both ? html`<img class="before" src="${image(s.before)}" alt="Before: ${name}" loading="lazy"><span class="edge"></span><span class="tag b">Before</span><span class="tag a">After</span><input type="range" min="0" max="100" value="50" aria-label="Slide between before and after: ${name}">` : html`<span class="tag b">${s.after ? 'After' : 'Before'}</span>`}
    </div><figcaption>${sentence(name)}<small>${where}${where && s.at !== null ? ' · ' : ''}${s.at !== null ? ago(s.at, now) : ''}</small></figcaption></figure>`;
}
export { time, HOUR, DAY };
