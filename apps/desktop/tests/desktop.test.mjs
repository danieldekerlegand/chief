// What the menu bar says and what earns a notification, from the page as the app ships it.
//   node --test apps/desktop/tests/desktop.test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const at = (path) => fileURLToPath(new URL(path, import.meta.url));
execFileSync('python3', [at('../scripts/build_web.py')]);
const { menu, teller, plain, threats } = await import('../dist/news.js');
const { build, changes, digest } = await import('../dist/model.js');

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

test('a new threat is told once, and opens its finding', () => {
  const rival = (id, verdict, project = 'pier') => ({ id, name: id.split('/')[1], kind: 'open-source', url: '', projects: [{ project, verdict, why: 'It does the same', judgedAt: null }] });
  const around = (...competitors) => read([], [], { market: { schemaVersion: 'chief.market/v1', updated: stamp, competitors, scans: [], impacts: [{ id: 'hold', project: 'pier', title: 'Hold it', why: '', detail: '', impact: 'high', category: 'fix', operator: false, competitors: ['a/keeper'], items: [], plan: null }] } });
  const old = around(rival('a/keeper', 'ignore'), rival('b/quiet', 'socket')), first = threats(old.market, null), now = around(rival('a/keeper', 'threat'), rival('c/new', 'threat'));
  assert.deepEqual(first.notes, [], 'a first reading tells nothing');
  const next = threats(now.market, JSON.parse(JSON.stringify(first.known)));
  assert.deepEqual(next.notes, [{ title: 'New threat to pier', body: 'keeper: It does the same', to: '#/finding/hold/pier/a%2Fkeeper', about: ['pier|a/keeper'] }, { title: 'New threat to pier', body: 'new: It does the same', to: '#/rivals/pier/c%2Fnew', about: ['pier|c/new'] }]);
  assert.deepEqual(threats(now.market, next.known).notes, []);
  assert.deepEqual(threats(now.market, threats(around().market, next.known).known).notes, [], 'one that was gone for a reading');
  assert.deepEqual(threats(null, next.known), { notes: [], known: next.known }, 'no record');
  const three = threats(around(...['a/x', 'b/y'].map((id) => rival(id, 'threat')), rival('c/z', 'threat', 'quay')).market, first.known).notes;
  assert.deepEqual([three.length, three[0].title, three[0].body, three[0].to], [1, '3 new threats', 'pier: x, y; quay: z', '#/market/feed']);
  assert.deepEqual(menu(now, NOW, changes(now.market, digest(old.market.record, NOW))).threats, [{ label: 'pier: keeper', to: '#/finding/hold/pier/a%2Fkeeper' }, { label: 'pier: new', to: '#/rivals/pier/c%2Fnew' }]);
  assert.deepEqual(menu(now, NOW).threats, []);
});

test('the finding that is about a rival comes before one that only names it, and many are counted by project', () => {
  const rival = (id, project) => ({ id, name: id, kind: 'open-source', url: '', projects: [{ project, verdict: 'threat', why: '', judgedAt: null }] }), work = (id, impact, competitors) => ({ id, project: 'pier', title: id, why: '', detail: '', impact, category: 'fix', operator: false, competitors, items: [], plan: null });
  const market = (competitors, impacts = []) => read([], [], { market: { schemaVersion: 'chief.market/v1', updated: stamp, competitors, scans: [], impacts } }).market;
  assert.equal(threats(market([rival('own', 'pier')], [work('wide', 'high', ['other', 'own']), work('mine', 'low', ['own'])]), {}).notes[0].to, '#/finding/mine/pier/own');
  const many = [...Array.from({ length: 28 }, (_, i) => rival(`r${i}`, 'gull')), rival('s', 'constructor')];
  assert.deepEqual(threats(market(many), {}).notes.map((n) => [n.title, n.body]), [['29 new threats', '28 to gull, 1 to constructor']]);
});

test('the page opens on the market, keeps the menu true, and tells a threat once', async () => {
  const market = (verdict) => ({ market: { schemaVersion: 'chief.market/v1', updated: stamp, competitors: [{ id: 'a/keeper', name: 'keeper', kind: 'open-source', url: '', projects: [{ project: 'pier', verdict, why: 'So', judgedAt: null }] }], scans: [], impacts: [] } });
  const start = async (tag, store, full = false) => {
    const calls = [], on = new Map(), place = { hash: '' };
    Object.assign(globalThis, { window: { __TAURI__: { core: { invoke: async (name, what) => { calls.push([name, what]); if (name === 'notify' && (typeof store.mute === 'function' ? store.mute(what) : store.mute)) throw new Error('nobody shows it'); } }, event: { listen: async () => {} } } }, document: { getElementById: () => ({ value: '' }) }, location: place, history: { replaceState: (a, b, to) => { place.hash = to; } },
      addEventListener: (name, act) => on.set(name, act), localStorage: { getItem: (key) => store.get(key) ?? null, setItem: (key, value) => { if (full) throw new Error('full'); store.set(key, value); } } });
    await import(`../dist/desktop.js?${tag}`);
    const say = async (name, detail) => { await on.get(name)({ detail }); return calls.splice(0); };
    return { place, say, notes: async (model) => (await say('chief:model', model)).filter(([name]) => name === 'notify').map(([, note]) => note.to) };
  };
  const store = new Map(), calm = read([], [], market('ignore')), threat = read([], [], market('threat')), one = await start('one', store);
  assert.deepEqual([await one.notes(calm), one.place.hash], [[], '#/market']);
  store.set(calm.market.key, JSON.stringify(digest(calm.market.record, NOW)));
  const two = await start('two', store), said = await two.say('chief:model', threat);
  assert.deepEqual(said.filter(([name]) => name !== 'wanted').map(([name, what]) => [name, name === 'notify' ? what.to : what.menu.threats.length]), [['set_menu', 1], ['notify', '#/rivals/pier/a%2Fkeeper']], 'found while it was closed');
  assert.deepEqual(await two.notes(threat), []);
  store.set(calm.market.key, JSON.stringify(digest(threat.market.record, NOW)));
  assert.equal((await two.say('chief:seen')).find(([name]) => name === 'set_menu')[1].menu.threats.length, 0, 'marked as read');
  const early = new Map(); await (await start('early', early)).notes(calm); early.mute = true;
  const mute = await start('mute', early); await Promise.all([mute.notes(threat), mute.notes(threat)]); early.mute = false;
  assert.deepEqual(await (await start('heard', early)).notes(threat), ['#/rivals/pier/a%2Fkeeper'], 'what nobody could show is told later');
  const both = await start('both', new Map([...early].filter(([key]) => !key.startsWith('told:'))));
  await both.notes(calm);
  assert.equal((await Promise.all([both.notes(threat), both.notes(threat)])).flat().length, 1, 'two readings at once');
  assert.equal((await two.say('chief:offline', 'unavailable'))[0][1].menu.decisions.length, 0);
  // Of two, only the one that was not shown is told again; the same goes for a loop that ended.
  const pair = (verdict) => read([], [], { market: { schemaVersion: 'chief.market/v1', updated: stamp, competitors: ['a/x', 'a/keeper'].map((id) => ({ id, name: id, kind: 'open-source', url: '', projects: [{ project: 'pier', verdict, why: '', judgedAt: null }] })), scans: [], impacts: [] } }), half = new Map(), some = await start('half', half);
  await some.notes(pair('ignore')); half.mute = (note) => note.to.endsWith('keeper');
  assert.equal((await some.notes(pair('threat'))).length, 2);
  half.mute = false;
  assert.deepEqual(await some.notes(pair('threat')), ['#/rivals/pier/a%2Fkeeper'], 'only what was not shown');
  assert.deepEqual([await some.notes(pair('ignore')), await some.notes(pair('threat'))], [[], []], 'gone and back before it was read');
  await some.notes(pair('ignore'));
  half.set(calm.market.key, JSON.stringify(digest(pair('ignore').market.record, NOW + 1)));
  await some.notes(pair('ignore'));
  assert.equal((await some.notes(pair('threat'))).length, 2, 'back after it was read');
  const run = (status) => read([['a', status]]), ends = await start('ends', half);
  await ends.notes(run('active')); half.mute = true; await ends.notes(run('done')); half.mute = false;
  assert.equal((await ends.notes(run('done'))).length, 1, 'a loop that ended is told later too');
  await ends.notes(run('active')); half.mute = true; await ends.notes(run('done')); half.mute = false;
  assert.deepEqual(await ends.notes(run('active')), [], 'what no longer holds is not told late');
  half.mute = true; half.set(`told:${calm.market.key}`, JSON.stringify({ version: 1, read: NOW + 1, verdicts: digest(pair('ignore').market.record, NOW).verdicts }));
  const unread = await start('unread', half); await unread.notes(pair('threat')); half.mute = false;
  half.set(calm.market.key, JSON.stringify(digest(pair('threat').market.record, NOW + 2)));
  assert.deepEqual(await unread.notes(pair('threat')), [], 'nor what was read meanwhile');
  half.set(calm.market.key, JSON.stringify(digest(pair('ignore').market.record, NOW + 3))); half.set(`told:${calm.market.key}`, 'half');
  assert.equal((await (await start('lost', half)).notes(pair('threat'))).length, 2, 'what was told is lost: it goes on from what was read');
  // What was marked as read is where news starts from: also for a rival that had left, or came back within one reading.
  const only = (id, verdict) => ({ ...pair(verdict), market: { ...pair(verdict).market, rivals: pair(verdict).market.rivals.filter((one) => one.id === id) } }), left = new Map(), mark = (model, at) => { const { verdicts, work } = digest(model.market.record, at); left.set(calm.market.key, JSON.stringify({ at, work, verdicts })); };
  mark(pair('ignore'), NOW); const back = await start('back', left); await back.notes(pair('ignore'));
  assert.equal((await back.notes(pair('threat'))).length, 2);
  left.set(calm.market.key, JSON.stringify({ at: NOW + 1, work: {}, verdicts: { 'pier|a/x': 'threat' } }));
  assert.deepEqual([await back.notes(only('a/x', 'threat')), await back.notes(pair('threat'))], [[], ['#/rivals/pier/a%2Fkeeper']], 'left, marked, and back');
  mark(pair('ignore'), NOW + 2);
  assert.equal((await back.notes(pair('threat'))).length, 2, 'eased, marked, and back at once');
  mark(pair('ignore'), NOW + 1);
  assert.deepEqual(await back.notes(pair('threat')), [], 'undoing the mark tells nothing again');
  left.set(calm.market.key, JSON.stringify({ ...digest(pair('threat').market.record, NOW + 9), first: true })); left.set(`told:${calm.market.key}`, JSON.stringify({ version: 1, read: NOW, verdicts: { 'pier|a/x': 'ignore', 'pier|a/keeper': 'threat' } }));
  assert.deepEqual(await (await start('anew', left)).notes(pair('threat')), ['#/rivals/pier/a%2Fx'], 'what was read is lost: it goes on from what was told');
  const still = await start('still', left); await still.notes(pair('threat')); await still.say('chief:offline', 'unavailable');
  assert.equal((await still.say('chief:seen')).at(-1)[1].menu.status, 'The observer is not answering');
  const late = await start('late', new Map());
  await late.notes(read([])); await late.notes(calm);
  assert.equal(late.place.hash, '', 'a record that comes later moves nobody');
  const full = await start('full', new Map(), true);
  assert.deepEqual([await full.notes(calm), await full.notes(threat), await full.notes(threat)], [[], ['#/rivals/pier/a%2Fkeeper'], []], 'nothing can be kept');
  for (const [i, broken] of ['{}', '[]', '5', 'half'].entries()) assert.deepEqual(await (await start(`broken${i}`, new Map([[`told:${threat.market.key}`, broken]]))).notes(threat), [], broken);
});

test('the menu names the first new threat of every project before the second of any', () => {
  const news = [{ threats: ['a', 'b', 'c', 'd', 'e'].map((id) => ({ project: 'gull', id, name: id })) }, { threats: [{ project: 'pier', id: 'z', name: 'z' }] }];
  const said = menu({ ...read([]), market: { work: [] } }, NOW, news).threats;
  assert.deepEqual([said[0].label, said[1].label, said.at(-1)], ['gull: a', 'pier: z', { label: '1 more…', to: '#/market/feed' }]);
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
