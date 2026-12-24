// What the menu bar says and what earns a notification, from the page as the app ships it.
//   node --test apps/desktop/tests/desktop.test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const at = (path) => fileURLToPath(new URL(path, import.meta.url));
execFileSync('python3', [at('../scripts/build_web.py')]);
const { menu, news } = await import('../dist/news.js');
const { build } = await import('../dist/model.js');

const NOW = Date.UTC(2026, 11, 24, 12), stamp = new Date(NOW).toISOString();
const read = (runs, items = []) => build({
  runs: runs.map(([id, status, progress = null]) => ({ id, project: 'pier', title: id, status, progress, updated: stamp })),
  trackers: items.length ? [{ project: 'pier', path: '/w/pier', source: '/w/pier/r.json', rounds: {}, state: { waves: [{ id: 1, theme: 'One' }], loops: [], items: items.map(([id, status]) => ({ id, wave: 1, title: `Is ${id} right?`, status })) } }] : [],
}, NOW);

test('the menu leads with what waits, and every line opens its own page', () => {
  const said = menu(read([['a', 'active', 40], ['b', 'paused'], ['c', 'active']], [['fee', 'decision']]));
  assert.equal(said.status, '2 loops running, 1 waiting on you');
  assert.deepEqual(said.decisions, [{ label: 'Is fee right?', to: '#/decision/pier%3Afee' }]);
  assert.deepEqual(said.loops, [{ label: 'a · 40%', to: '#/loop/a' }, { label: 'c', to: '#/loop/c' }]);
});

test('a change is told once, and a first reading tells nothing', () => {
  const before = read([['a', 'active'], ['b', 'active'], ['gone', 'active']]), after = read([['a', 'complete'], ['b', 'cooking'], ['new', 'failed']], [['fee', 'decision']]);
  assert.deepEqual(news(null, before), []);
  assert.deepEqual(news(before, after).map((n) => [n.title, n.to]), [['pier is waiting on you', '#/decision/pier%3Afee'], ['a finished', '#/loop/a']], 'an unreadable status is no news');
  assert.deepEqual(news(after, after), []);
});

test('the app ships the observatory page, wired to chiefd before it loads', () => {
  const page = readFileSync(at('../dist/index.html'), 'utf8');
  assert.ok(page.indexOf('api.js') < page.indexOf('desktop.js') && page.indexOf('desktop.js') < page.indexOf('observatory.js'));
});
