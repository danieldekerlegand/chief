// The observatory's reading of a snapshot: what it calls running, waiting, done and unknown.
//   node --test apps/portfolio/tests/observatory.test.mjs
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';
import { build, loopStatus, stageStatus } from '../public/model.js';
import { axis, climb, html, link, meter, shot, proofs, redraw } from '../public/parts.js';

const NOW = Date.UTC(2026, 11, 24, 12), ago = (hours) => new Date(NOW - hours * 3600e3).toISOString();
const row = (id, status, more = {}) => ({ id, project: 'p', title: id, status, updated: ago(1), ...more });
const read = (snapshot) => build({ workspace: { name: 'w' }, ...snapshot }, NOW);

test('an empty snapshot is empty, not broken', () => {
  const m = build({}, NOW);
  assert.deepEqual([m.loops, m.decisions, m.sessions, m.projects, m.shots, m.sources], [[], [], [], [], [], []]);
});

test('a word nobody knows stays unknown', () => {
  assert.equal(loopStatus('cooking'), 'unknown');
  assert.equal(stageStatus('cooking'), 'unknown');
  const [loop] = read({ runs: [row('a', 'cooking', { progress: null })] }).loops;
  assert.equal(loop.group, 'unknown');
  assert.equal(loop.progress, null, 'progress nobody reported is not zero');
  assert.match(meter(loop.progress, [], '').markup, /Not reported/);
  assert.doesNotMatch(meter(loop.progress, [], '').markup, /0%/);
});

test('a loop that says it runs but went quiet is told apart from one that runs', () => {
  const m = read({ runs: [row('live', 'active'), row('quiet', 'active', { updated: ago(30) }), row('done', 'complete')] });
  assert.deepEqual(Object.fromEntries(m.loops.map((l) => [l.id, l.group])), { live: 'running', quiet: 'quiet', done: 'ended' });
});

test('a tracker gives its loops, its decisions and its rounds', () => {
  const state = { project: 'p', title: 'P', updated: ago(1), waves: [{ id: 1, theme: 'One' }], loops: [{ id: 'main', title: 'Main', status: 'active', item: 'b', stage: 'critic', round: 2, updatedAt: ago(1) }],
    items: [{ id: 'a', wave: 1, title: 'A', status: 'done' }, { id: 'b', wave: 1, title: 'B', status: 'in-progress' }, { id: 'c', wave: 1, title: 'C', status: 'decision', note: 'This or that?' }] };
  const rounds = { b: [{ number: 1, status: 'failed', completedAt: ago(2), summary: 'close', measurements: { score: 8, scoreBar: 9, blockers: 0, majors: 1 } }] };
  const m = read({ trackers: [{ project: 'p', path: '/w/p', source: '/w/p/roadmap.json', state, rounds, counts: {}, issue: null }] });
  const [loop] = m.loops;
  assert.equal(loop.project, 'p');
  assert.equal(loop.progress.percent, 33);
  assert.deepEqual([loop.rounds[0].score, loop.rounds[0].bar, loop.rounds[0].majors], [8, 9, 1]);
  assert.equal(m.decisions.length, 1);
  assert.equal(m.decisions[0].question, 'This or that?');
});

test('loops that share a roadmap each show their own phase, and what happened is told once', () => {
  const loop = (id, item) => ({ id, title: id, status: 'active', item, updatedAt: ago(1) });
  const state = { project: 'p', title: 'P', waves: [{ id: 1, theme: 'One' }, { id: 2, theme: 'Two' }], loops: [loop('x', 'b'), loop('y', 'c')],
    items: [{ id: 'a', wave: 1, title: 'A', status: 'done', doneAt: ago(5) }, { id: 'b', wave: 1, title: 'B', status: 'in-progress' }, { id: 'c', wave: 2, title: 'C', status: 'in-progress' }, { id: 'd', wave: 2, title: 'D', status: 'decision' }] };
  const rounds = { b: [{ number: 1, status: 'failed', completedAt: ago(2), measurements: { score: 8, scoreBar: 9 } }] };
  const m = read({ runs: [row('over', 'complete', { updated: ago(3) })], trackers: [{ project: 'p', path: '/w/p', source: 's', state, rounds, counts: {}, issue: null }] });
  assert.deepEqual(['p/x', 'p/y'].map((id) => m.loops.find((l) => l.id === id)).map((l) => [l.progress.percent, l.part.title]), [[50, 'One'], [0, 'Two']]);
  assert.equal(m.decisions[0].loop, 'p/y', 'a question waits on the only loop in its phase');
  assert.deepEqual(m.happened.map((e) => [e.kind, e.title]), [['round', 'B'], ['done', 'over'], ['done', 'A']]);
});

test('a round is drawn at its own time, however crowded', () => {
  const scale = axis(NOW, 7 * 24 * 3600e3), at = [30, 29.5, 29].map((hours) => NOW - hours * 3600e3);
  const drawn = climb(at.map((t, i) => ({ number: i + 1, at: t, score: 7 + i, bar: 9, stage: 'a', title: 'A', status: 'failed' })), scale).markup;
  assert.deepEqual([...drawn.matchAll(/class="pt [^"]*" style="left:([\d.]+)%/g)].map((m) => Number(m[1])), at.map(scale.at));
  assert.match(drawn, /3 rounds close together/);
});

test('a session is matched to a loop as a guess, or not at all', () => {
  const session = (id, project, branch, native = {}) => ({ id, externalId: id, provider: 'codex', status: 'active', extensions: { native, updatedAt: ago(0), correlation: { project, branch } } });
  const m = read({ runs: [row('one', 'active'), row('q-map', 'active', { project: 'q' }), row('q-tides', 'paused', { project: 'q' }), row('old', 'complete', { project: 'r' })],
    nativeSessions: [session('only', 'p', 'x'), session('named', 'q', 'tides'), session('either', 'q', 'x'), session('ended', 'r', 'x'), session('timer', 'p', 'x', { loop: { nextWakeupAt: ago(2), overdue: false } })] });
  assert.deepEqual(m.sessions.map((s) => [s.id, s.loop, s.likely]), [['only', null, 'one'], ['named', null, 'q-tides'], ['either', null, null], ['ended', null, null], ['timer', 'session/timer', null]]);
  assert.equal(m.loops.find((l) => l.id === 'session/timer').overdue, true, 'a wakeup that has passed is not still to come');
  assert.deepEqual(m.loops.find((l) => l.id === 'one').sessions, [], 'a guess never becomes a fact of the loop');
});

test('what a source wrote is never markup, and only the web is a link', () => {
  assert.equal(html`<b title="${'"><script>'}">${'<img onerror=x>'}</b>`.markup, '<b title="&quot;&gt;&lt;script&gt;">&lt;img onerror=x&gt;</b>');
  assert.equal(link('javascript:alert(1)'), null);
  assert.equal(link('https://example.org/a'), 'https://example.org/a');
  assert.doesNotMatch(shot({ before: null, after: 'javascript:alert(1)', caption: '<i>', at: null }, NOW, '').markup, /src="javascript:|<i>/);
});

test('evidence says where it belongs and whether it is still what was recorded', () => {
  const run = { id: 'r', title: 'R', project: 'p', status: 'active', observedAt: '2026-12-26T00:00:00Z', runtime: { summary: '', activeSeconds: null }, nativeSessions: [], operatorDecisions: [],
    lanes: [{ id: 'l', title: 'L', status: 'active', stages: [{ id: 's', title: 'Map', status: 'running', roundSummary: { observed: 1, void: 0, current: 1, cap: null }, rounds: [{ id: 's/r1', number: 1, status: 'passed' }] }] }],
    evidence: [{ id: 'a', kind: 'image', uri: 'r/a.png', title: 'A', links: { laneId: 'l', stageId: 's', roundId: 's/r1' } }, { id: 'b', kind: 'image', uri: 'r/b.png', title: 'B', links: { laneId: 'l', stageId: 's' } }, { id: 'f', kind: 'video', uri: 'https://x.org/f.mp4', title: 'F' }, { id: 'h', kind: 'image', uri: 'r/h.svg', title: 'H', links: { stageId: 's' } }, { id: 'g', kind: 'image', uri: 'https://x.org/g.png', title: 'G', links: { stageId: 's' } }, { id: 'c', kind: 'link', uri: 'javascript:alert(1)', title: '<C>', links: { laneId: 'l' } }],
    extensions: { 'chief.portfolio': { source: '/repo/loop-runs/r.json', evidence: { a: 'changed', b: 'missing', c: 'remote', f: 'remote', g: 'remote', h: 'same' } } } };
  const [loop] = build({ loopRuns: [run] }).loops;
  assert.deepEqual(loop.shots, []);   // a picture that changed is not what the loop saw
  run.extensions['chief.portfolio'].evidence.a = 'same'; assert.deepEqual(build({ loopRuns: [run] }).loops[0].shots.map((s) => s.after), ['/repo/loop-runs/r/a.png']);
  assert.deepEqual(loop.proof.map((e) => [e.stage, e.round, e.state]), [['Map', 1, 'changed'], ['Map', null, 'missing'], ['', null, 'remote'], ['Map', null, 'same'], ['Map', null, 'remote'], ['', null, 'remote']]);
  const { markup } = proofs(loop.proof, Date.now());
  assert.match(markup, /evidence\?run=r&amp;id=a/); assert.doesNotMatch(markup, /id=b"|href="javascript|<C>/); assert.match(markup, /The file is gone/); assert.doesNotMatch(markup, /src=/); assert.match(markup, /href="https:\/\/x.org\/f.mp4"/);
});
test('a video that stays on the page is the same element after a refresh', () => {
  const film = (src) => ({ getAttribute: () => src, replaceWith(was) { page.films[page.films.indexOf(this)] = was; } });
  const page = { films: [film('a'), film('b')], querySelectorAll: () => [...page.films], set innerHTML(next) { page.films = next.split(' ').map(film); } }, [a, b] = page.films;
  redraw(page, 'b c', true); assert.equal(page.films[0], b); assert.notEqual(page.films[1], a);
  redraw(page, 'b', false); assert.notEqual(page.films[0], b);
});
test('the demo workspace fills every screen', () => {
  const dir = mkdtempSync(join(tmpdir(), 'chief-demo-'));
  try {
    execFileSync(process.execPath, [fileURLToPath(new URL('../demo/demo.mjs', import.meta.url)), dir]);
    const m = build(JSON.parse(readFileSync(join(dir, 'snapshot.json'), 'utf8')));
    for (const part of ['loops', 'decisions', 'sessions', 'projects', 'shots', 'proposed', 'research', 'ideas', 'sources']) assert.ok(m[part].length, part);
    assert.ok(new Set(m.loops.map((l) => l.group)).size >= 6);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
