// The pieces every screen is made of. `html` escapes whatever it is given unless a piece made it.
import { time } from './model.js';

const ESCAPES = { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' };
const put = (value) => (value == null || value === false || value === true ? '' : Array.isArray(value) ? value.map(put).join('') : value.markup !== undefined ? value.markup : String(value).replace(/[&<>"']/g, (c) => ESCAPES[c]));
export const html = (strings, ...values) => ({ markup: strings.reduce((out, part, i) => out + put(values[i - 1]) + part) });

const MINUTE = 60e3, HOUR = 60 * MINUTE, DAY = 24 * HOUR;
export const span = (ms) => (ms < MINUTE ? 'moments' : ms < HOUR ? `${Math.floor(ms / MINUTE)}m` : ms < 48 * HOUR ? `${Math.floor(ms / HOUR)}h${ms < 10 * HOUR && Math.floor((ms % HOUR) / MINUTE) ? ` ${Math.floor((ms % HOUR) / MINUTE)}m` : ''}` : `${Math.floor(ms / DAY)}d`);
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
  threat: html`<path d="M8 1.9 13.4 4v3.8c0 3-2.2 5.2-5.4 6.4-3.2-1.2-5.4-3.4-5.4-6.4V4zM8 5.4v3M8 10.6v.1"/>`, socket: html`<path d="M6 2v3M10 2v3M4.2 5.2h7.6v2.3a3.8 3.8 0 0 1-7.6 0zM8 11.3V14"/>`, ignore: html`<path d="M4 8h8"/>`,
  skipped: html`<path d="M4 8h8"/>`, stopped: html`<rect x="4" y="4" width="8" height="8" rx="1.5"/>`,
};
Object.assign(ICONS, { needs: ICONS.waiting, done: ICONS.passed, ended: ICONS.passed, queued: ICONS.todo });
export const WORDS = { needs: 'Needs your answer', running: 'Running', quiet: 'Gone quiet', blocked: 'Blocked', paused: 'Paused', idle: 'Idle', queued: 'Queued', unknown: 'Unknown', ended: 'Finished', done: 'Complete', stopped: 'Stopped', failed: 'Failed',
  passed: 'Passed', capped: 'Round limit reached', waiting: 'Needs your answer', todo: 'Not started', skipped: 'Skipped', threat: 'Threat', socket: 'Socket', ignore: 'Ignore', unjudged: 'Not judged' };
// What each verdict asks of whoever reads it.
export const MEANS = { threat: 'does what this project claims as its own', socket: 'does something related, so plug into it and do not build it', ignore: 'neither, and the reason is written down', unjudged: 'nobody has said yet' };
export const icon = (state) => html`<svg class="icon" viewBox="0 0 16 16" aria-hidden="true">${ICONS[state] || ICONS.unknown}</svg>`;
export const badge = (state, words = WORDS[state] || state) => html`<span class="state is-${state}">${icon(state)}${words}</span>`;
export const empty = (title, text) => html`<div class="panel empty"><strong>${title}</strong>${text}</div>`;

const ORDER = ['passed', 'capped', 'skipped', 'running', 'waiting', 'blocked', 'failed', 'paused', 'unknown', 'todo'];
export const tally = (stages) => ORDER.map((status) => [status, stages.filter((s) => s.status === status).length]).filter(([, n]) => n);

/** How far along: one block a stage while they can be told apart, one bar when there are too many. */
export function meter(progress, stages, unit, more = '') {
  if (!progress) return html`<div class="meter" data-tip="Its source does not say how far along it is"><small class="faint">Not reported</small></div>`;
  const { done, total, percent, label } = progress;
  const bar = !stages.length ? html`<div class="bar is-passed">${percent ? html`<i style="width:${percent}%"></i>` : ''}</div>`
    : stages.length <= 24 ? html`<div class="steps">${stages.map((s) => html`<i class="is-${s.status}"></i>`)}</div>`
      : html`<div class="bar">${tally(stages).filter(([status]) => status !== 'todo').map(([status, n]) => html`<i class="is-${status}" style="width:${(n * 100) / stages.length}%"></i>`)}</div>`;
  return html`<div class="meter" ${stages.length ? html`data-tip="${tally(stages).map(([status, n]) => `${n} ${WORDS[status].toLowerCase()}`).join('\n')}${more}"` : ''}>${bar}<small class="num"><b>${percent}%</b> ${total === null ? label : `${done} of ${total} ${unit}`}</small></div>`;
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
/** Every round at its own time and as high as its score, joined to the next one of the same item. Rounds too close
    to tell apart overlap, a blocker on top, and share one tooltip: a mark never leaves its time to make room. */
const lift = (score) => 14 + (Math.max(score ?? 3, 3) - 3) * 11;
export function climb(rounds, scale) {
  const shown = rounds.filter((r) => r.at !== null).slice(-60), need = shown.at(-1)?.bar, items = Map.groupBy ? Map.groupBy(shown, (r) => r.stage) : new Map([[0, shown]]);
  const near = (r) => shown.filter((one) => Math.abs(scale.at(one.at) - scale.at(r.at)) < 1.2), told = (r) => { const all = near(r); return all.length < 2 ? about(r) : `${all.length} rounds close together\n${all.slice(-6).map((one) => `${short(one.at, scale.now)} ago · ${one.title ? `${one.title}, ` : ''}round ${one.number}: ${judged(one).toLowerCase()}`).join('\n')}${all.length > 6 ? `\nand ${all.length - 6} before them` : ''}`; };
  return html`${days(scale).map((at) => html`<i class="day" style="left:${scale.at(at)}%"></i>`)}${need ? html`<i class="need" style="bottom:${lift(need)}%"></i>` : ''}
    <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true">${[...items.values()].filter((all) => all.length > 1).map((all) => html`<polyline vector-effect="non-scaling-stroke" points="${all.map((r) => `${scale.at(r.at)},${100 - lift(r.score)}`).join(' ')}"/>`)}</svg>
    ${shown.map((r) => html`<i class="pt ${look(r)}" style="left:${scale.at(r.at)}%;bottom:${lift(r.score)}%" data-tip="${told(r)}"></i>`)}`;
}
/** Midnights, where days are long enough to matter. */
function days(scale) {
  if (scale.range < 2 * DAY) return [];
  const all = [], first = new Date(scale.from); first.setHours(24, 0, 0, 0);
  for (let at = first.getTime(); at < scale.now; at = new Date(at).setHours(24, 0, 0, 0)) all.push(at);
  return all.length > 31 ? [] : all;
}
export function timeline(loop, scale) {
  const spans = loop.sessions.filter((s) => s.started !== null && s.updated !== null && s.updated >= scale.from);
  const rounds = loop.rounds.filter((r) => scale.has(r.at)), next = loop.next !== null && scale.has(loop.next) ? loop.next : null;
  // The wakeup keeps clear of the marks before it. Its exact time is in the tooltip.
  const clear = loop.overdue ? Math.max(-8, ...rounds.map((r) => scale.at(r.at)).filter((at) => next !== null && at < scale.at(next) + 5)) : scale.at(scale.now);
  const words = [rounds.length ? `${plural(rounds.length, 'round')}, the last ${judged(rounds.at(-1)).toLowerCase()}` : 'No rounds', loop.next !== null ? `${loop.overdue ? 'was due' : 'wakes'} ${when(loop.next)}` : ''].filter(Boolean).join(', ');
  return html`<div class="time" role="img" aria-label="${words}">
    ${spans.map((s) => html`<i class="span" style="left:${Math.max(0, scale.at(s.started))}%;right:${100 - scale.at(s.updated)}%" data-tip="Session open: ${s.title}\n${when(s.started)} to ${when(s.updated)}"></i>`)}
    ${(loop.near || []).filter((s) => s.started !== null && s.updated !== null && s.updated >= scale.from).map((s) => html`<i class="span guess" style="left:${Math.max(0, scale.at(s.started))}%;right:${100 - scale.at(s.updated)}%" data-tip="Session open, probably for this loop: ${s.title}\n${when(s.started)} to ${when(s.updated)}"></i>`)}
    <i class="now" style="left:${scale.at(scale.now)}%"></i>
    ${scale.has(loop.updated) ? html`<i class="heard" style="left:${scale.at(loop.updated)}%" data-tip="Last heard from ${when(loop.updated)}"></i>` : ''}
    ${climb(rounds, scale)}
    ${next !== null ? html`<i class="wake ${loop.overdue ? 'late' : ''}" style="left:${Math.max(scale.at(next), clear + 5)}%" data-tip="${loop.overdue ? 'Was due' : 'Wakes'} ${when(next)}"></i>${loop.overdue ? '' : html`<span class="soon num" style="left:${Math.max(scale.at(next), clear + 5)}%">${span(next - scale.now).replace(/ .*/, '')}</span>`}` : ''}</div>`;
}
export function ticks(scale, room = 4) {
  const all = days(scale), step = Math.ceil(all.length / room), named = all.filter((at, i) => i % step === 0 && scale.at(scale.now) - scale.at(at) > (room > 4 ? 6 : 9));
  const name = (at) => new Date(at).toLocaleDateString(undefined, room > 4 || scale.range > 8 * DAY ? { day: 'numeric', month: 'short' } : { weekday: 'short' });
  const early = scale.range === DAY ? [[scale.from, '24h ago'], [scale.now - DAY / 2, '12h']] : [[scale.from, when(scale.from)]];
  return html`<div class="axis">${(named.length ? named.map((at) => [at, name(at)]) : early).map(([at, words]) => html`<span class="${scale.at(at) < 4 ? 'first' : ''}" style="left:${scale.at(at)}%">${words}</span>`)}<span style="left:${scale.at(scale.now)}%">Now</span></div>`;
}

export const marks = (rounds, bar, live = '') => html`<span class="marks">${rounds.slice(-5).map((r) => html`<span class="mark ${look(r)}" data-tip="${about(r)}">${r.score ?? (hit(r) ? '✓' : hit(r) === false ? '✕' : '·')}</span>`)}${live ? html`<span class="mark live" data-tip="${live}"><i class="pulse"></i></span>` : ''}${bar ? html`<small>needs ${bar}</small>` : ''}</span>`;

export function chart(stage) {
  const all = stage.rounds.filter((r) => r.score !== null), bar = all.at(-1)?.bar ?? stage.target;
  if (all.length < 2) return '';   // the line below says one score better than a chart of one point
  const last = Math.max(stage.cap || 0, all.length, 5), x = (i) => ((i + 0.5) * 100) / last, y = (score) => 100 - ((score - 1) * 100) / 9;
  return html`<div class="chart" role="img" aria-label="Scores by round: ${all.map((r) => r.score).join(', ')}${bar ? `. The bar is ${bar}` : ''}">
    ${[1, 4, 7, 10].map((n) => html`<div class="grid" style="top:${y(n)}%"><span class="num">${n}</span></div>`)}
    ${bar ? html`<div class="grid goal" style="top:${y(bar)}%"><em>Bar ${bar}</em></div>` : ''}
    <svg viewBox="0 0 100 100" preserveAspectRatio="none" aria-hidden="true"><polyline vector-effect="non-scaling-stroke" points="${all.map((r, i) => `${x(i)},${y(r.score)}`).join(' ')}"/></svg>
    ${all.map((r, i) => html`<i class="dot ${look(r)}" style="left:${x(i)}%;top:${y(r.score)}%" data-tip="${about(r)}"></i><span class="x num" style="left:${x(i)}%">${r.number}</span>`)}</div>`;
}

const image = (path) => (link(path) ? path : `${globalThis.CHIEF_API || ''}api/v1/image?path=${encodeURIComponent(path)}`);
/** New markup in place of the old. A video that stays goes back as the very same element, and a browser plays on when that is done at once. */
export function redraw(content, next, stays) {
  const films = stays ? [...content.querySelectorAll('video')] : [], src = (film) => film.getAttribute('src');
  content.innerHTML = next;
  content.querySelectorAll('video').forEach((film) => { const was = films.find((f) => src(f) === src(film)); if (was) film.replaceWith(was); });
}
const KEPT = { same: 'As it was recorded', changed: 'Changed since it was recorded', missing: 'The file is gone', unread: 'Outside its folder, so not read', unchecked: 'No hash to check it by', large: 'Over 64 MB, so not checked', remote: 'Kept elsewhere, not checked' };
/** What a loop points to as proof, and whether it still is what the loop recorded. */
export const proofs = (all, now) => html`<div class="panel list proof">${all.map((e) => { const to = e.state === 'remote' ? link(e.uri) : ['missing', 'unread'].includes(e.state) ? null : `${globalThis.CHIEF_API || ''}api/v1/evidence?run=${encodeURIComponent(e.run)}&id=${encodeURIComponent(e.id)}`, where = [e.stage, e.round ? `round ${e.round}` : ''].filter(Boolean).join(', ');
  return html`<div class="piece"><div class="what">${to ? html`<a class="link" href="${to}" target="_blank" rel="noreferrer">${e.title}</a>` : html`<b>${e.title}</b>`}<small class="muted">${[sentence(e.kind), where, e.at === null ? '' : ago(e.at, now)].filter(Boolean).join(' · ')}</small>${e.caption ? html`<small>${e.caption}</small>` : ''}${to || e.state !== 'remote' ? '' : html`<small class="faint">${e.uri}</small>`}</div>
    ${['changed', 'missing'].includes(e.state) ? badge('failed', KEPT[e.state]) : html`<small class="muted" title="${e.hash ? `SHA-256 ${e.hash}` : ''}">${KEPT[e.state] || KEPT.unchecked}</small>`}${e.kind === 'video' && to && e.state !== 'remote' ? html`<video controls preload="metadata" src="${to}" aria-label="${e.title}"></video>` : ''}</div>`; })}</div>`;
export function shot(s, now, where) {
  const both = s.before && s.after, name = s.caption || 'Screenshot';
  return html`<figure class="panel shot"><div class="frame">
      <img src="${image(s.after || s.before)}" alt="${both ? 'After: ' : ''}${name}" loading="lazy">
      ${both ? html`<img class="before" src="${image(s.before)}" alt="Before: ${name}" loading="lazy"><span class="edge"></span><span class="tag b">Before</span><span class="tag a">After</span><input type="range" min="0" max="100" value="30" aria-label="Slide between before and after: ${name}">` : html`<span class="tag b">${s.after ? 'After' : 'Before'}</span>`}
    </div><figcaption>${sentence(name)}<small>${where}${where && s.at !== null ? ' · ' : ''}${s.at !== null ? ago(s.at, now) : ''}</small><small>${both ? '' : s.after ? 'No “before” was recorded. ' : 'No “after” was recorded. '}Full size: ${[['before', s.before], ['after', s.after]].filter(([, path]) => path).map(([side, path], i) => html`${i ? ' or ' : ''}<a class="link" href="${image(path)}" target="_blank" rel="noreferrer">${side}</a>`)}</small></figcaption></figure>`;
}
export { time, HOUR, DAY };
