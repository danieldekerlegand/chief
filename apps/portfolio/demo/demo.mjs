#!/usr/bin/env node
// A workspace that does not exist, so the observatory can be seen full without anybody's data.
// Every name, number and picture here is invented. Times are relative to now.
//   node apps/portfolio/demo/demo.mjs DIR     writes DIR/snapshot.json, and the pictures beside it
import { cpSync, mkdirSync, writeFileSync } from 'node:fs';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const out = resolve(process.argv[2] || '.'), here = dirname(fileURLToPath(import.meta.url)), root = join(out, 'harbour');
const NOW = Date.now(), H = 60, D = 24 * H;
const ago = (minutes) => new Date(NOW - minutes * 60e3).toISOString();
mkdirSync(out, { recursive: true });
mkdirSync(join(root, 'tidewater/evidence'), { recursive: true });
writeFileSync(join(root, 'tidewater/evidence/tests.log'), '48 passed, 0 failed\n'); writeFileSync(join(root, 'tidewater/evidence/critic.md'), 'Names overlap where boats cluster.\n');
for (const repo of ['orchard', 'lantern', 'tidewater']) cpSync(join(here, 'shots'), join(root, repo, 'shots'), { recursive: true });

const contract = (item, i, [minutes, score, blockers = 0, majors = 0, note = '']) => ({ schemaVersion: 'chief.round/v1', id: `${item.id}-r${i + 1}`, number: i + 1, phase: 'judged', startedAt: null, completedAt: ago(minutes),
  status: score >= (item.target ?? 9) && !blockers && !majors ? 'passed' : 'failed', summary: note, measurements: { score, scoreBar: item.target ?? 9, blockers, majors } });
function tracker(project, title, waves, items, loops) {
  const full = items.map(([id, wave, name, status, extra = {}]) => ({ id, wave, title: name, status, ...extra }));
  const rounds = Object.fromEntries(full.filter((i) => i.rounds).map((i) => [i.id, i.rounds.map((r, n) => contract(i, n, r))]));
  const state = { schemaVersion: 'chief.readme-tracker/v1', project, title, updated: ago(3), waves: waves.map((theme, i) => ({ id: i + 1, theme })), loops,
    items: full.map((i) => (i.rounds ? { ...i, rounds: i.rounds.map(([minutes, score, blockers = 0, majors = 0, note]) => ({ at: ago(minutes), score, blockers, majors, ...(note ? { note } : {}) })) } : i)) };
  const counts = {}; for (const i of full) counts[i.status] = (counts[i.status] || 0) + 1;
  return { project, path: join(root, project), source: join(root, project, '.github/roadmap/roadmap.json'), state, counts, rounds, renderer: 'identical', issue: null };
}

const trackers = [
  tracker('orchard', 'Orchard', ['Solid ground', 'Booking', 'A shop window worth stopping at'], [
    ['ci-green', 1, 'Tests pass on every machine', 'done', { rounds: [[6 * D, 7, 0, 1], [6 * D - 200, 9], [5 * D, 9]] }],
    ['typed-api', 1, 'Every endpoint has a typed contract', 'done', { rounds: [[5 * D, 8], [4 * D + 300, 9], [4 * D, 9]] }],
    ['slot-locks', 1, 'Two people can never book one slot', 'done', { rounds: [[4 * D, 6, 1, 1], [3 * D + 500, 8], [3 * D, 9], [3 * D - 90, 10]] }],
    ['calendar-sync', 2, 'Calendars sync both ways', 'done', { rounds: [[2 * D + 400, 8, 0, 0], [2 * D, 9], [2 * D - 100, 9]] }],
    ['reminders', 2, 'Reminders arrive in the guest’s own time zone', 'done', { rounds: [[1200, 9], [1100, 9]] }],
    ['checkout-redesign', 3, 'Redesign the booking page until it is a pleasure to use', 'in-progress', { target: 9, note: 'Done when: a first-time guest books in under a minute, in light and dark, on a phone and a laptop.',
      rounds: [[610, 5, 1, 2, 'The confirm button sits below the fold on a laptop. Prices are read twice before they make sense.'], [455, 7, 0, 1, 'Clear and calm now. The date picker still opens under the keyboard on a phone.'], [240, 8, 0, 0, 'Would ship. The empty calendar says nothing about when slots open.'], [38, 9, 0, 0, 'The price moves with your choice, and it is the first thing you notice. One more like this.']],
      shots: [{ at: ago(38), before: 'shots/booking-before.jpg', after: 'shots/booking-after.jpg', caption: 'the booking page, from a form to a week you can tap' }, { at: ago(240), before: 'shots/calendar-before.jpg', after: 'shots/calendar-after.jpg', caption: 'a full week, with the open slots first' }] }],
    ['gift-cards', 3, 'Gift cards can be bought and redeemed', 'todo'], ['waitlist', 3, 'A waitlist fills cancelled slots', 'todo'],
    ['refund-policy', 3, 'Which refund rule applies to late cancellations?', 'decision', { note: 'Within 24 hours of a booking: full refund, half, or none? The copy, the emails and the ledger all wait on this.', rounds: [[190, 8]] }],
    ['receipts', 3, 'Receipts carry the right tax lines', 'todo'],
  ], [{ id: 'orchard-main', title: 'Orchard booking', status: 'active', item: 'checkout-redesign', stage: 'critic', round: 5, harness: 'Claude Code', machine: 'studio', summary: 'Round 4 scored 9 with nothing to fix. A fresh critic is judging the same build for the second 9 it needs. Refund rules wait for an answer, so receipts have not started.', updatedAt: ago(6) }]),
  tracker('lantern', 'Lantern', ['Reading', 'Search', 'Offline'], [
    ...['Pages open in under 100 ms', 'Footnotes open in place', 'Highlights survive a new edition', 'Dark theme meets AA everywhere', 'Margins adapt to the screen'].map((name, i) => [`read-${i + 1}`, 1, name, 'done', { rounds: [[(9 - i) * D, 8], [(9 - i) * D - 300, 9], [(9 - i) * D - 500, 9]] }]),
    ['index-build', 2, 'The index builds while you read', 'done', { rounds: [[3 * D, 9], [3 * D - 60, 9]] }], ['typo-search', 2, 'A misspelt word still finds the page', 'in-progress', { note: 'Done when: one wrong letter still finds the right page in the first three results.', rounds: [[900, 6, 0, 2, 'Short words match almost anything.'], [320, 8, 0, 0, 'Good. Proper names still rank too low.']], shots: [{ at: ago(320), before: 'shots/search-before.jpg', after: 'shots/search-after.jpg', caption: 'search, from a list of files to the sentence you meant' }] }],
    ['search-ranking', 2, 'Results lead with the passage, not the file', 'review', { note: 'Five rounds: 7, 7, 8, 8, 8. The last critic would ship it. Accept it, or allow another round?', rounds: [[4 * D, 7, 0, 1, 'The passage is right, but the book’s name is missing.'], [3 * D + 200, 7, 0, 1, 'Long passages push the third result off the screen.'], [2 * D, 8, 0, 0, 'Three results fit. Two passages from one page look the same.'], [2 * D - 400, 8, 0, 0, 'Clear. The mark on the match is faint in the dark theme.'], [1500, 8, 0, 0, 'Would ship. Only the order of equal matches still feels random.']], shots: [{ at: ago(1500), before: 'shots/search-before.jpg', after: 'shots/search-after.jpg', caption: 'results, led by the passage' }] }],
    ['offline-packs', 3, 'Whole shelves download for a flight', 'todo'], ['sync-conflicts', 3, 'Two devices never lose a note', 'blocked'], ['storage-meter', 3, 'You can see what takes up space', 'todo'], ['old-reader', 3, 'Retire the old reader', 'parked'],
  ], [{ id: 'lantern-search', title: 'Lantern search', status: 'active', item: 'typo-search', stage: 'build', round: 3, harness: 'Codex', machine: 'studio', summary: 'Building a rank boost for proper names.', updatedAt: ago(21) },
    { id: 'lantern-offline', title: 'Lantern offline shelves', status: 'paused', item: 'offline-packs', harness: 'Codex', machine: 'garage', summary: 'Paused at the usage limit. Next: the download queue.', updatedAt: ago(9 * H) }]),
  { project: 'quill', path: join(root, 'quill'), source: join(root, 'quill/.github/roadmap/roadmap.json'), state: null, counts: null, rounds: {}, renderer: 'drifted', issue: 'invalid: items[3].status: "nearly" is not one of todo, in-progress, review, decision, blocked, parked, done' },
];

const stage = (id, title, status, rounds = [], more = {}) => ({ schemaVersion: 'chief.stage/v1', id, title, status, estimate: more.estimate ?? null, roundSummary: { observed: more.seen ?? rounds.length, void: 0, current: more.current ?? null, cap: more.cap ?? null },
  rounds: rounds.map(([minutes, score, blockers = 0, majors = 0, summary = '', from], i) => ({ schemaVersion: 'chief.round/v1', id: `${id}-r${i + 1}`, number: i + 1, status: score >= 8 && !blockers && !majors ? 'passed' : 'failed', phase: 'judged', startedAt: ago(from ?? minutes + 150), completedAt: ago(minutes), summary, measurements: { score, scoreBar: 8, blockers, majors } })),
  result: { summary: more.result || '', score: rounds.at(-1)?.[1] ?? null, scoreBar: 8 } });
const lane = (id, title, status, stages) => { const passed = stages.filter((s) => s.status === 'passed').length, capped = stages.filter((s) => s.status === 'capped').length;
  return { schemaVersion: 'chief.lane/v1', id, title, status, stages, progress: { metric: 'closed', completed: passed + capped, total: stages.length, percent: Math.round(((passed + capped) * 100) / stages.length), passed, capped } }; };
const native = (id, provider, title, status, started, updated, more = {}) => ({ schemaVersion: 'chief.native-session/v1', id: `${provider}:${id}`, provider, externalId: id, status, observedAt: ago(0), attribution: 'inferred', worktree: more.worktree ?? null, branch: more.branch ?? null, links: more.links || [],
  extensions: { title, projectPath: more.path ?? (more.correlation?.project ? join(root, more.correlation.project) : null), startedAt: started === null ? null : ago(started), endedAt: null, updatedAt: updated === null ? null : ago(updated), source: '', freshness: { state: 'fresh' }, native: { livenessReason: more.why || '', model: more.model, error: more.error, loop: more.loop, goalStatus: more.goal }, correlation: more.correlation || { project: null, branch: null, loopRunId: null, basis: null } } });
const run = {
  schemaVersion: 'chief.loop-run/v1', id: 'tidewater:harbour-map', definitionId: 'harbour-map', project: 'tidewater', title: 'Tidewater harbour map', status: 'active', observedAt: ago(12), startedAt: ago(3 * D), startedAtPrecision: 'minute',
  runtime: { activeSeconds: 118800, activeApproximate: true, pausedSeconds: null, pausedSecondsKnown: false, pauseReasons: ['usage limit'], summary: 'Two lanes redraw the harbour map: one lays the water and the quays, the other makes tides readable at a glance. The tide lane needs a ruling on units before its last two stages.' },
  lanes: [
    lane('water', 'Water and quays', 'active', [stage('W0', 'Coastline from open data', 'passed', [[2 * D + 900, 8]], { result: 'The coastline matches the survey to within two metres.' }), stage('W1', 'Quays and moorings', 'passed', [[2 * D + 300, 6, 0, 2], [2 * D, 8]], { result: 'Every mooring can be tapped.' }), stage('W2', 'Depth shading', 'capped', [[1900, 6, 0, 1], [1700, 7, 0, 1], [1440, 7, 0, 1]], { cap: 3, result: 'Closed at its cap. Shading bands are still visible at the harbour mouth.' }),
      stage('W3', 'Night palette', 'passed', [[700, 8]], { result: 'Readable on a dark bridge.' }), stage('W4', 'Boats in motion', 'running', [[330, 5, 1, 1, 'Boats jump when the feed drops a beat.'], [95, 7, 0, 1, 'Smooth now. Names overlap where boats cluster.']], { current: 3, cap: 5, result: 'Round 3 is spacing out the names.' }), stage('W5', 'Works on a slow phone', 'not-started', [], { estimate: 'half a day' })]),
    lane('tides', 'Tides you can read', 'blocked', [stage('T0', 'Tide curve', 'passed', [[2 * D - 200, 8]], {}), stage('T1', 'Safe hours for your draught', 'passed', [[1300, 7, 0, 1], [800, 9]], { result: 'The safe window is the first thing you see.' }), stage('T2', 'Alerts before the turn', 'blocked', [[210, 7, 0, 1, 'The alert is right, but nobody agrees whether to say feet or metres.']], { result: 'Waits on the ruling about units.' }), stage('T3', 'Printed tide card', 'not-started')]),
  ],
  nativeSessions: [native('b41', 'claude', 'Harbour map: water lane', 'active', 420, 4)], findings: [], events: [], followOnWork: [],
  operatorDecisions: [{ schemaVersion: 'chief.operator-decision/v1', id: 'units', status: 'pending', title: 'Feet or metres on the tide alerts?', question: 'Local skippers read feet, and the chart authority publishes metres. The alert has room for one.', requestedAt: ago(205), resolvedAt: null, links: { laneId: 'tides', stageId: 'T2' }, selectedOptionId: null,
    options: [{ id: 'metres', label: 'Metres', description: 'Matches the official charts. Skippers convert in their heads.' }, { id: 'feet', label: 'Feet', description: 'What the harbour says out loud. Differs from the chart.' }, { id: 'setting', label: 'Ask each skipper once', description: 'Right for everyone. Adds a step and half a day of work.' }] }],
  evidence: [{ schemaVersion: 'chief.evidence/v1', id: 'map', kind: 'image', uri: join(root, 'tidewater/shots/map-after.jpg'), title: 'Harbour map', caption: 'the harbour at dusk, with boats named', capturedAt: ago(95), source: 'loop', links: { laneId: 'water', stageId: 'W4' } },
    ...[['tests', 'log', 'tests.log', 'Tests of the motion code', '', 'W4', 'same', 97, 'W4-r2'], ['critic', 'report', 'critic.md', 'What the critic of round 2 wrote', 'Edited after its verdict', 'W4', 'changed', 94, 'W4-r2'], ['survey', 'document', 'survey.pdf', 'Survey the coastline was checked against', '', 'W0', 'missing', 2 * D + 910], ['full', 'video', 's3://tidewater-film/harbour/full-day.mp4', 'A whole day in the harbour', '2.1 GB, kept in the project’s own storage', 'W4', 'remote', 90]]
      .map(([id, kind, uri, title, caption, stageId, , at, roundId]) => ({ schemaVersion: 'chief.evidence/v1', id, kind, uri: uri.includes(':') ? uri : `evidence/${uri}`, title, caption, capturedAt: ago(at), source: 'loop', sha256: 'c0de'.repeat(16), links: { laneId: 'water', stageId, ...(roundId && { roundId }) } }))],
  sources: [{ kind: 'tracker', ref: 'harbour-map', observedAt: ago(12), authority: 'loop' }], extensions: { 'chief.portfolio': { source: join(root, 'tidewater/loop-run.json'), evidence: { map: 'same', tests: 'same', critic: 'changed', survey: 'missing', full: 'remote' } } },
};
const row = (id, project, title, status, progress, label, updated, summary, more = {}) => ({ id, project, title, status, progress, progressLabel: label, updated: updated === null ? '' : ago(updated), summary, source: join(root, 'site', id.replace('site:', ''), 'state.json'), url: '', media: [], ...more });
const runs = [
  row('site:kiln', 'kiln', 'Kiln import speed', 'active', 62, '31 of 50 checkpoints', 48, 'Imports are down from 40 seconds to 11.', { stage: 'Batching writes', round: 2 }),
  row('site:beacon', 'beacon', 'Beacon alert noise', 'active', 40, '4 of 10 milestones', 3 * D, 'Grouping repeat alerts by cause.', { stage: 'Grouping', round: 1 }),
  row('site:gull', 'gull', 'Gull migration to the new queue', 'unknown', null, '', null, '', { nativeStatus: 'cooking' }),
  ...[['Kiln schema clean-up', 'kiln', 2], ['Orchard accessibility pass', 'orchard', 4], ['Lantern first-run guide', 'lantern', 6], ['Beacon on-call handover', 'beacon', 9], ['Tidewater offline tiles', 'tidewater', 13]].map(([title, project, days], i) => row(`site:done-${i}`, project, title, 'complete', 100, '', days * D, ['Landed on main.', 'Every page passes AA.', 'New readers reach their first book in two taps.', 'Handover fits on one screen.', 'Maps load with no signal.'][i], { round: i + 2 })),
  row('site:done-9', 'gull', 'Gull chat assistant', 'cancelled', 30, '', 16 * D, 'Stopped: guests preferred the phone.'),
];
const linked = (runId, project, branch) => ({ correlation: { project, branch, loopRunId: runId, basis: 'worktree' } });
const nativeSessions = [
  native('b41', 'claude', 'Harbour map: water lane', 'active', 420, 4, { ...linked(run.id, 'tidewater', 'water-lane'), links: [{ laneId: 'water', stageId: 'W4' }], model: 'claude-opus', why: 'its process is running and reports this status', loop: { wakeups: 11, nextWakeupAt: ago(-26), overdue: false, reason: 'the boat-name round', schedules: [] } }),
  native('b42', 'claude', 'Harbour map: tide lane', 'waiting', 390, 204, { ...linked(run.id, 'tidewater', 'tide-lane'), links: [{ laneId: 'tides', stageId: 'T2' }], model: 'claude-opus', why: 'its process is running and reports this status' }),
  native('c07', 'claude', 'Orchard booking page', 'active', 640, 6, { correlation: { project: 'orchard', branch: 'booking', loopRunId: null, basis: 'directory' }, model: 'claude-opus', why: 'its process is running and reports this status' }),
  native('d19', 'codex', 'Lantern typo search', 'active', 330, 9, { correlation: { project: 'lantern', branch: 'typo-search', loopRunId: null, basis: 'directory' }, model: 'gpt-codex', why: 'a turn is open and wrote something recently' }),
  native('d20', 'codex', 'Lantern download queue', 'failed', 700, 9 * H, { correlation: { project: 'lantern', branch: 'offline', loopRunId: null, basis: 'directory' }, model: 'gpt-codex', error: 'usage_limit_exceeded', why: 'its last turn ended' }),
  native('e55', 'claude', 'Nightly dependency check', 'waiting', 5 * D, 7 * H, { correlation: { project: 'beacon', branch: 'main', loopRunId: null, basis: 'directory' }, model: 'claude-sonnet', why: 'its process is running and reports this status', loop: { wakeups: 5, nextWakeupAt: ago(-200), overdue: false, reason: 'tonight’s check', schedules: [{ cron: '0 2 * * *', recurring: true }] } }),
  native('f02', 'opencode', 'Sketch a tide widget', 'unknown', 2 * D, 2 * D - 40, { path: '/home/you/sketches/tide', why: 'a turn was left open, and nothing has been written since' }),
];
const project = (name, description, commit, minutes, dirty, worktrees, roadmap) => ({ id: name, name, path: join(root, name), description, tags: [], activity: { branch: 'main', lastCommitAt: ago(minutes), lastCommit: commit, dirtyFiles: dirty, activeTasklists: 0, worktrees, iterating: minutes < D }, roadmap: { source: null, total: 0, complete: 0, active: 0, planned: 0, ...roadmap } });
const goals = [['Imports finish in ten seconds', 'active'], ['Undo for every bulk edit', 'planned'], ['One schema for every client', 'complete'], ['Streaming exports', 'complete'], ['Retire the nightly job', 'planned']];
const snapshot = {
  schemaVersion: 'chief.portfolio/v1', generatedAt: ago(0), workspace: { name: 'Harbour', root }, trackers, loopRuns: [run], runs, nativeSessions,
  projects: [project('orchard', 'Bookings for small studios', 'Show the price beside the chosen slot', 40, 3, 2), project('lantern', 'A reading app that remembers where you were', 'Rank names above common words', 25, 0, 3), project('tidewater', 'A living map of the harbour', 'Space out boat names in a cluster', 14, 6, 3), project('quill', 'Letters, typeset properly', 'Kern the ampersand', 2 * D, 0, 1),
    project('kiln', 'Moves data between tools that never agreed on a format', 'Write rows in batches of 500', 50, 1, 1, { source: join(root, 'kiln/ROADMAP.md'), total: 5, complete: 2, active: 1, planned: 2 }), project('beacon', 'On-call without the noise', 'Group repeats by cause', 3 * D, 0, 1), project('gull', 'Messages between guests and hosts', 'Pin the queue client', 6 * D, 0, 1)],
  roadmap: goals.map(([title, status], i) => ({ id: `kiln-${i}`, project: 'kiln', status, title, source: join(root, `kiln/ROADMAP.md:${i + 4}`), evidence: '' })),
  competitors: [], ideas: [{ id: 'i1', source: join(root, 'orchard/IDEAS.md'), project: 'orchard', title: 'Let a guest hold two slots for ten minutes', status: 'proposed', summary: 'Groups compare times out loud before they choose.' }],
  research: [{ id: 'r1', source: join(root, 'research/r1.json'), lessons: ['Lead with the shape of the day.'], actions: [], title: 'How people read tide tables', status: 'reviewed', summary: 'Eleven skippers, one afternoon. Nobody read the numbers first: they looked for the shape.', url: 'https://example.org/tides' }, { id: 'r2', source: join(root, 'research/r2.json'), lessons: ['Show the price first.'], actions: [], title: 'Booking pages people finish', status: 'reviewed', summary: 'Showing the price early beat every other change.', url: 'https://example.org/booking' }],
  gauntlets: [{ id: 'g1', source: join(root, 'loops/g1.json'), project: 'quill', title: 'Quill print preview', status: 'proposed', kind: 'proposed', summary: 'What you see is what the press prints, down to the bleed.', approvalRequired: true, priority: 'high' }, { id: 'g2', source: join(root, 'loops/g2.json'), project: 'beacon', title: 'Beacon quiet hours', status: 'proposed', kind: 'proposed', summary: 'Nothing wakes you that can wait until morning.', approvalRequired: true, priority: 'medium' }],
  observations: [], events: [],
  sources: [{ id: 'workspace', kind: 'git-workspace', location: root, status: 'ok' }, { id: 'tracker-quill', kind: 'readme-tracker', location: join(root, 'quill/.github/roadmap/roadmap.json'), status: 'degraded', message: 'invalid: items[3].status: "nearly" is not one of todo, in-progress, review, decision, blocked, parked, done' },
    { id: 'loop-runs', kind: 'loop-run', location: 'portfolio/loop-runs/*.json', status: 'ok', message: '1 imported' }, { id: 'site', kind: 'vibe-trackers', location: join(root, 'site'), status: 'ok', message: '9 loops' }, { id: 'observer-claude-files', kind: 'native-observer', location: '~/.claude', status: 'ok', message: '4 sessions' }, { id: 'observer-codex', kind: 'native-observer', location: '~/.codex', status: 'ok', message: '2 sessions' }, { id: 'observer-opencode', kind: 'native-observer', location: '~/.local/share/opencode', status: 'ok', message: '1 session' }],
};
writeFileSync(join(out, 'snapshot.json'), JSON.stringify(snapshot, null, 2) + '\n');
console.log(`${join(out, 'snapshot.json')}: ${snapshot.projects.length} projects, all invented`);
