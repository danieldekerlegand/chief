// What the menu bar says, and what is worth a notification. Pure, so it can be tested without a window.

const clip = (text, size = 60) => (text.length > size ? `${text.slice(0, size - 1).trimEnd()}…` : text);
const plural = (n, one) => `${n} ${one}${n === 1 ? '' : 's'}`;
const span = (ms) => (ms < 48 * 3600e3 ? `${ms < 3600e3 ? Math.floor(ms / 60e3) + 'm' : Math.floor(ms / 3600e3) + 'h'}` : `${Math.floor(ms / 86400e3)}d`);
const way = (...parts) => `#/${parts.map(encodeURIComponent).join('/')}`;

function far(loop) {
  const last = loop.at?.rounds.filter((r) => r.score !== null).at(-1);
  if (loop.scope === 'roadmap') return last ? `scored ${last.score}${last.bar ? `, needs ${last.bar}` : ''}` : 'no rounds yet';
  return loop.progress ? `${loop.progress.percent}%` : '';
}

/** The menu: what waits on the operator first, then what runs. Each line opens its own page. */
export function menu(model, now = Date.now()) {
  const some = (all, size, line, page) => [...all.slice(0, size).map(line), ...(all.length > size ? [{ label: `${all.length - size} more…`, to: way(page) }] : [])], lost = model.unread.map((project) => ({ label: clip(`The roadmap of ${project}`), to: way('project', project) }));
  // A roadmap that could not be read is said, or its loops and questions would seem to be gone.
  // The branches of a repository are left out: they hold neither.
  const other = model.sources.filter((s) => s.status === 'degraded' && s.kind !== 'readme-tracker' && s.id !== 'observer-git').length, age = model.collected === null ? 0 : now - model.collected;
  const running = model.loops.filter((l) => l.status === 'running' && l.group !== 'quiet'), waiting = model.decisions;
  return {
    status: age > 10 * 60e3 ? `Out of date: read ${span(age)} ago` : `${plural(running.length, 'loop')} running${waiting.length ? `, ${waiting.length} waiting on you` : ''}${lost.length + other ? `, ${lost.length + other} not read` : ''}`,
    unread: [...some(lost, 4, (line) => line, 'sources'), ...(other ? [{ label: `${plural(other, 'other source')}`, to: way('sources') }] : [])],
    waiting: waiting.length,
    decisions: some(waiting, 5, (d) => ({ label: clip(d.title), to: way('decision', d.id) }), 'decisions'),
    loops: some(running, 8, (l) => ({ label: [clip(l.title, 44), far(l)].filter(Boolean).join(' · '), to: way('loop', l.id) }), 'loops'),
  };
}

const ENDS = { done: 'finished', blocked: 'is blocked', failed: 'failed', stopped: 'was stopped', paused: 'paused' };
// Some notification services read markup, so a title may not carry any.
const text = (words, size) => clip(words.replace(/</g, '‹').replace(/>/g, '›'), size);

/** Tells each change once. It remembers the last thing every source said that could be read, because a loop
    rewrites its files while it runs: a reading that misses one neither ends a loop nor answers a question. */
export function teller() {
  const status = new Map(), asked = new Map(), met = new Set();
  let begun = null;
  return (model, now = Date.now()) => {
    const told = [], from = (d) => (d.path ? `tracker ${d.project}` : `loop ${d.loop}`), read = new Set([...model.read.map((project) => `tracker ${project}`), ...model.loops.map((l) => `loop ${l.id}`)]);
    for (const d of model.decisions) {
      // A source read for the first time brings its old questions with it. Only one asked since the start is new.
      if (begun !== null && !asked.has(d.id) && (met.has(from(d)) || d.at > begun)) told.push({ title: `${text(d.project, 60)} is waiting on you`, body: text(d.title, 140) });
      asked.set(d.id, from(d));
    }
    for (const [id, source] of asked) if (read.has(source) && !model.decisions.some((d) => d.id === id)) asked.delete(id);
    for (const loop of new Map(model.loops.filter((l) => l.status !== 'unknown').map((l) => [l.id, l])).values()) {
      const was = status.get(loop.id);
      if (was && was !== loop.status && ENDS[loop.status]) told.push({ title: `${text(loop.title, 60)} ${ENDS[loop.status]}`, body: text(loop.summary || loop.project, 140) });
      status.set(loop.id, loop.status);
    }
    for (const source of read) met.add(source);
    begun ??= now;
    return told.length > 4 ? [...told.slice(0, 3), { title: `${told.length - 3} more changes`, body: 'The menu and the Activity page have them all.' }] : told;
  };
}
