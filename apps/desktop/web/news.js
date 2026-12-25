// What the menu bar says, and what is worth a notification. Pure, so it can be tested without a window.
import { about } from './model.js';

// By character. Half an emoji, which some tools leave behind, is replaced: the native side refuses it.
const clip = (words, size = 60) => { const text = [...String(words ?? '').replace(/\s+/g, ' ').replace(/\p{Surrogate}/gu, '\ufffd')]; return text.length > size ? `${text.slice(0, size - 1).join('').trimEnd()}…` : text.join(''); };
const plural = (n, one) => `${n} ${one}${n === 1 ? '' : 's'}`;
const span = (ms) => (ms < 48 * 3600e3 ? `${ms < 3600e3 ? Math.floor(ms / 60e3) + 'm' : Math.floor(ms / 3600e3) + 'h'}` : `${Math.floor(ms / 86400e3)}d`);
const way = (...parts) => `#/${parts.map(encodeURIComponent).join('/')}`;

function far(loop) {
  const last = loop.at?.rounds.filter((r) => r.score !== null).at(-1);
  if (loop.scope === 'roadmap') return last ? `scored ${last.score}${last.bar ? `, needs ${last.bar}` : ''}` : 'no rounds yet';
  return loop.progress ? `${loop.progress.percent}%` : '';
}

/** Where a rival is told in full: the finding that is about it, or else its row among the project's rivals. The
    address of a finding names the rival too, because a finding can be gone by the time it is opened. */
const told = (market, r) => { const [work] = about(market, r); return work ? way('finding', work.id, r.project, r.id) : way('rivals', r.project, r.id); };

/** Each rival that became a threat to a project since `known`: every verdict told or seen before, by project and
    rival. It is null at the first reading, which tells nothing. A rival that leaves the record is remembered, and
    one that goes and comes back is not told again before the market was `read`. What was a threat already when the
    market was read, in `seen`, is no news either. A note names who it is `about`. */
export function threats(market, known, read = true, seen = {}) {
  if (!market) return { notes: [], known };
  const now = { ...known }, by = new Map(), fresh = market.rivals.filter((r) => known && r.verdict === 'threat' && ![known, seen].some((said) => said[`${r.project}|${r.id}`] === 'threat'));
  for (const r of market.rivals) if (read || now[`${r.project}|${r.id}`] !== 'threat') now[`${r.project}|${r.id}`] = r.verdict;
  for (const r of fresh) by.set(r.project, [...(by.get(r.project) || []), r.name]);
  // A few are named; of many, each project says how many are its own.
  const body = [...by].sort((a, b) => b[1].length - a[1].length).map(([project, names]) => (fresh.length > 6 ? `${names.length} to ${project}` : `${project}: ${names.join(', ')}`)).join(fresh.length > 6 ? ', ' : '; ');
  return { known: now, notes: fresh.length > 2 ? [{ title: `${fresh.length} new threats`, body: plain(body, 140), to: way('market', 'feed'), about: fresh.map((r) => `${r.project}|${r.id}`) }]
    : fresh.map((r) => ({ title: `New threat to ${plain(r.project, 60)}`, body: plain([r.name, r.why].filter(Boolean).join(': '), 140), to: told(market, r), about: [`${r.project}|${r.id}`] })) };
}

/** The menu: what waits on the operator first, then new threats and what runs. Each line opens its own page.
    `news` is what the market screen counts as new since it was last marked as read. */
export function menu(model, now = Date.now(), news = []) {
  const some = (all, size, line, ...page) => [...all.slice(0, size).map(line), ...(all.length > size ? [{ label: `${all.length - size} more…`, to: way(...page) }] : [])];
  // The first of every project comes before the second of any.
  const spread = news.flatMap((c) => c.threats.map((r, nth) => [nth, r])).sort((a, b) => a[0] - b[0]).map(([, r]) => r);
  const age = model.collected === null ? 0 : now - model.collected, gaps = model.gaps, late = age > 10 * 60e3 ? `Out of date: read ${span(age)} ago` : '';
  const running = model.loops.filter((l) => l.status === 'running' && l.group !== 'quiet'), waiting = model.decisions;
  return {
    status: model.failed ? 'The last reading failed' : late || `${plural(running.length, 'loop')} running${waiting.length ? `, ${waiting.length} waiting on you` : ''}${gaps.length ? `, ${gaps.length} not read` : ''}`,
    unread: some(gaps, 5, (g) => ({ label: clip(g.why ? `${g.title}: ${g.why}` : g.title, 80), to: g.project ? way('project', g.project) : way('sources') }), 'sources'),
    waiting: waiting.length,
    decisions: some(waiting, 5, (d) => ({ label: `${clip(d.project, 24)}: ${clip(d.title)}`, to: way('decision', d.id) }), 'decisions'),
    threats: some(spread, 5, (r) => ({ label: `${clip(r.project, 24)}: ${clip(r.name)}`, to: told(model.market, r) }), 'market', 'feed'),
    loops: some(running, 8, (l) => ({ label: [clip(l.title, 44), far(l)].filter(Boolean).join(' · '), to: way('loop', l.id) }), 'loops'),
  };
}

const ENDS = { done: 'finished', blocked: 'is blocked', failed: 'failed', stopped: 'was stopped', paused: 'paused' };
// Some notification services read markup, so a title may not carry any.
export const plain = (words, size) => clip(words, size).replace(/</g, '‹').replace(/>/g, '›');

/** Whether what a note says still holds: a question can be answered, or a loop go on, before it could be shown. */
export const holds = (note, model) => (note.decision ? model.decisions.some((d) => d.id === note.decision) : !note.loop || model.loops.some((l) => l.id === note.loop && l.status === note.status));

/** Tells each change once. It remembers the last thing every source said that could be read, because a loop
    rewrites its files while it runs: a reading that misses one neither ends a loop nor answers a question. */
export function teller() {
  const status = new Map(), asked = new Map(), met = new Set();
  let begun = null, blind = false;
  return (model, now = Date.now()) => {
    const told = [], from = (d) => (d.path ? `tracker ${d.project}` : `loop ${d.loop}`), read = new Set([...model.read.map((project) => `tracker ${project}`), ...model.loops.map((l) => `loop ${l.id}`)]);
    for (const d of model.decisions) {
      // A source that comes into sight late brings its old questions with it. One that carries no date is new,
      // unless something could not be read just before.
      if (begun !== null && !asked.has(d.id) && (met.has(from(d)) || (d.at === null ? !blind : d.at > begun))) told.push({ title: `${plain(d.project, 60)} is waiting on you`, body: plain(d.title, 140), to: way('decision', d.id), decision: d.id });
      asked.set(d.id, from(d));
    }
    for (const [id, source] of asked) if (read.has(source) && !model.decisions.some((d) => d.id === id)) asked.delete(id);
    for (const loop of new Map(model.loops.filter((l) => l.status !== 'unknown').map((l) => [l.id, l])).values()) {
      const was = status.get(loop.id);
      if (was && was !== loop.status && ENDS[loop.status]) told.push({ title: `${plain(loop.title, 60)} ${ENDS[loop.status]}`, body: plain(loop.summary || loop.project, 140), to: way('loop', loop.id), loop: loop.id, status: loop.status });
      status.set(loop.id, loop.status);
    }
    for (const source of read) met.add(source);
    begun ??= now;
    blind = model.gaps.length > 0;
    return told.length > 4 ? [...told.slice(0, 3), { title: `${told.length - 3} more changes`, body: 'Open Chief to see them all.', to: way('loops') }] : told;
  };
}
