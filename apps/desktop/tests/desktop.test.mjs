// What the menu bar says and what earns a notification, from the page as the app ships it.
//   node --test apps/desktop/tests/desktop.test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const at = (path) => fileURLToPath(new URL(path, import.meta.url));
execFileSync('python3', [at('../scripts/build_web.py')]);
const { menu, teller, plain } = await import('../dist/news.js');
const { build } = await import('../dist/model.js');

const NOW = Date.UTC(2026, 11, 24, 12), stamp = new Date(NOW).toISOString();
const read = (runs, items = [], more = {}) => build({
  runs: runs.map(([id, status, progress = null]) => ({ id, project: 'pier', title: id, status, progress, updated: stamp })),
  trackers: items.length ? [{ project: 'pier', path: '/w/pier', source: '/w/pier/r.json', rounds: {}, state: { waves: [{ id: 1, theme: 'One' }], loops: [], items: items.map(([id, status]) => ({ id, wave: 1, title: `Is ${id} right?`, status })) } }] : [], ...more,
}, NOW);

test('the menu leads with what waits, and every line opens its own page', () => {
  const said = menu(read([['a', 'active', 40], ['b', 'paused'], ['c', 'active']], [['fee', 'decision']]));
  assert.equal(said.status, '2 loops running, 1 waiting on you');
  assert.deepEqual(said.decisions, [{ label: 'pier: Is fee right?', to: '#/decision/pier%3Afee' }]);
  assert.deepEqual(said.loops, [{ label: 'a · 40%', to: '#/loop/a' }, { label: 'c', to: '#/loop/c' }]);
});

test('the menu says what it leaves out, and when it is out of date', () => {
  const many = read(Array.from({ length: 11 }, (_, i) => [`l${i}`, 'active']), [], { generatedAt: stamp });
  assert.deepEqual(menu(many, NOW).loops.at(-1), { label: '3 more…', to: '#/loops' });
  assert.equal(menu(many, NOW + 25 * 60e3).status, 'Out of date: read 25m ago');
});

const titles = (notes) => notes.map((n) => n.title);
test('a change is told once, and a first reading tells nothing', () => {
  const news = teller(), after = read([['a', 'complete'], ['b', 'cooking'], ['new', 'failed']], [['fee', 'decision']]);
  assert.deepEqual(news(read([['a', 'active'], ['b', 'active'], ['gone', 'active']], [['fee', 'todo']])), []);
  assert.deepEqual(titles(news(after)), ['pier is waiting on you', 'a finished'], 'an unreadable status is no news');
  assert.deepEqual(news(after), []);
});

test('a reading that misses a source repeats nothing and hides nothing', () => {
  const news = teller(), broken = { trackers: [{ project: 'pier', path: '/w/pier', source: 's', state: null, rounds: {}, counts: {}, issue: 'half written' }] };
  news(read([['a', 'active'], ['b', 'complete']], [['fee', 'decision']]));
  assert.deepEqual(news(read([['a', 'cooking'], ['b', 'cooking']], [], broken)), []);
  assert.deepEqual(titles(news(read([['a', 'complete'], ['b', 'complete']], [['fee', 'decision']]))), ['a finished']);
  assert.deepEqual(news(read([['a', 'complete']], [['fee', 'done']])), []);
  assert.deepEqual(titles(news(read([['a', 'complete']], [['fee', 'decision']]))), ['pier is waiting on you'], 'asked again after an answer');
  const late = teller();
  late(read([], [], broken));
  assert.deepEqual(late(read([], [['fee', 'decision']])), [], 'an old question, first read late');
  const run = (minutes) => ({ id: 'r', title: 'R', project: 'pier', status: 'active', observedAt: stamp, runtime: { summary: '' }, nativeSessions: [], lanes: [], operatorDecisions: [{ id: 'q', title: 'Q?', question: '', status: 'pending', options: [], requestedAt: new Date(NOW + minutes * 60e3).toISOString() }] });
  const joins = (minutes) => { const one = teller(); one(read([]), NOW); return titles(one(read([], [], { loopRuns: [run(minutes)] }), NOW + 600e3)); };
  assert.deepEqual([joins(-5), joins(5)], [[], ['pier is waiting on you']], 'a loop first seen now: its old question, then a new one');
  const later = teller(); later(read([]), NOW);
  assert.deepEqual(titles(later(read([], [['fee', 'decision']]), NOW)), ['pier is waiting on you'], 'a repository that arrives with a question');
  assert.equal(plain(`Ship\nthe ${'🚀'.repeat(9)}`, 12), 'Ship the 🚀🚀…', 'one line, and no half of an emoji');
  assert.equal(plain('a \ud83d b 🚀', 9), 'a \ufffd b 🚀', 'half of one that arrives is replaced');
  assert.equal(plain(4, 9), '4');
});

test('what could not be read is said, not shown as no loops', () => {
  const said = (sources, trackers = []) => menu(read([], [], { generatedAt: stamp, trackers, sources }), NOW);
  const some = said([{ id: 'workspace', kind: 'git-workspace', status: 'missing' }, { id: 'readme-trackers', kind: 'readme-tracker', status: 'degraded' }, { id: 'observer-codex', kind: 'native-observer', status: 'failed', message: 'the adapter failed' },
    { id: 'observer-opencode', kind: 'native-observer', status: 'unavailable' }, { id: 'observer-git', kind: 'native-observer', status: 'degraded' }], [{ project: 'pier', path: '/w/pier', source: 's', state: null, rounds: {}, counts: {}, issue: 'invalid: status' }]);
  assert.equal(some.status, '0 loops running, 3 not read');
  assert.deepEqual(some.unread, [{ label: 'Workspace folder: not found', to: '#/sources' }, { label: 'Codex sessions: the adapter failed', to: '#/sources' }, { label: 'The roadmap of pier: invalid: status', to: '#/project/pier' }]);
  const none = said([{ id: 'reading', kind: 'reading', status: 'failed', message: 'portfolio.json could not be read' }]);
  assert.deepEqual([none.status, none.unread[0].label], ['The last reading failed', 'The last reading: portfolio.json could not be read']);
});

test('many changes at once are not many notifications', () => {
  const news = teller(), ids = Array.from({ length: 9 }, (_, i) => `l${i}`);
  news(read(ids.map((id) => [id, 'active'])));
  assert.deepEqual(titles(news(read(ids.map((id) => [id, 'complete'])))), ['l0 finished', 'l1 finished', 'l2 finished', '6 more changes']);
});

test('the app ships the observatory page, wired to chiefd before it loads', () => {
  const page = readFileSync(at('../dist/index.html'), 'utf8');
  assert.ok(page.indexOf('api.js') < page.indexOf('desktop.js') && page.indexOf('desktop.js') < page.indexOf('observatory.js'));
});
