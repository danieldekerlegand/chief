// What the menu bar says, and what is worth a notification. Pure, so it can be tested without a window.
import { ENDED } from './model.js';

const clip = (text, size = 60) => (text.length > size ? `${text.slice(0, size - 1).trimEnd()}…` : text);
const plural = (n, one) => `${n} ${one}${n === 1 ? '' : 's'}`;
const way = (...parts) => `#/${parts.map(encodeURIComponent).join('/')}`;

function far(loop) {
  const last = loop.at?.rounds.filter((r) => r.score !== null).at(-1);
  if (loop.scope === 'roadmap') return last ? `scored ${last.score}${last.bar ? `, needs ${last.bar}` : ''}` : 'no rounds yet';
  return loop.progress ? `${loop.progress.percent}%` : '';
}

/** The menu: what waits on the operator first, then what runs. Each line opens its own page. */
export function menu(model) {
  const running = model.loops.filter((l) => l.status === 'running' && l.group !== 'quiet'), waiting = model.decisions;
  return {
    status: `${plural(running.length, 'loop')} running${waiting.length ? `, ${waiting.length} waiting on you` : ''}`,
    waiting: waiting.length,
    decisions: waiting.slice(0, 5).map((d) => ({ label: clip(d.title), to: way('decision', d.id) })),
    loops: running.slice(0, 8).map((l) => ({ label: [clip(l.title, 44), far(l)].filter(Boolean).join(' · '), to: way('loop', l.id) })),
  };
}

/** What changed between two readings that the operator would want to be told, once each. */
export function news(before, after) {
  if (!before) return [];
  const asked = new Set(before.decisions.map((d) => d.id)), were = new Map(before.loops.map((l) => [l.id, l]));
  const told = after.decisions.filter((d) => !asked.has(d.id)).map((d) => ({ title: `${d.project} is waiting on you`, body: clip(d.title, 140), to: way('decision', d.id) }));
  for (const loop of after.loops) {
    const was = were.get(loop.id);
    // A loop seen for the first time has not changed, and one nobody can read now has not ended.
    if (!was || was.status === loop.status) continue;
    const word = loop.status === 'done' ? 'finished' : loop.status === 'blocked' ? 'is blocked' : loop.status === 'failed' ? 'failed' : loop.status === 'stopped' && ENDED.includes(loop.status) ? 'was stopped' : loop.status === 'paused' ? 'paused' : '';
    if (word) told.push({ title: `${clip(loop.title)} ${word}`, body: clip(loop.summary || loop.project, 140), to: way('loop', loop.id) });
  }
  return told;
}
