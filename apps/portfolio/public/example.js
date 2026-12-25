// What a loop looks like, for a workspace that has none yet. Invented, and shown as an example.
export function example(now, name = 'shop') {
  const ago = (hours) => new Date(now - hours * 3600e3).toISOString();
  const round = (number, score, hours) => ({ number, status: score >= 9 ? 'passed' : 'failed', completedAt: ago(hours), measurements: { score, scoreBar: 9, blockers: 0, majors: score >= 9 ? 0 : 1 } });
  const item = (id, title, status, more) => ({ id, wave: 1, title, status, ...more });
  const items = [item('search', 'Search finds what people type', 'done', { doneAt: ago(15) }), item('import', 'Import keeps every address', 'done', { doneAt: ago(8) }), item('checkout', 'Checkout works on a phone', 'in-progress'), item('receipts', 'Receipts by email', 'todo'), item('refunds', 'Refunds in one step', 'todo')];
  const rounds = { search: [round(1, 6, 21), round(2, 8, 18), round(3, 9, 15.5), round(4, 9, 15)], import: [round(1, 7, 12), round(2, 9, 9), round(3, 9, 8)], checkout: [round(1, 7, 4), round(2, 8, 1.5)] };
  const state = { project: name, title: name, waves: [{ id: 1, theme: 'First' }], items, loops: [{ id: 'main', title: `${name.charAt(0).toUpperCase()}${name.slice(1)}, main loop`, status: 'active', item: 'checkout', stage: 'critic', round: 3, harness: 'claude', updatedAt: ago(0.05) }] };
  const wakes = { id: 'example', provider: 'claude', status: 'active', extensions: { title: 'Check the backups', updatedAt: ago(0.4), correlation: { project: name }, native: { loop: { nextWakeupAt: ago(-3.5), wakeups: 12 } } } };
  return { workspace: { name: 'Example' }, trackers: [{ project: name, path: '', source: '', state, rounds, counts: {}, issue: null }], nativeSessions: [wakes] };
}
