// One shape for every loop, whatever reported it. Nothing here touches the page, so it is tested in Node.
// A value its source did not give stays null, and the page says so: it never becomes a zero.

const HOUR = 3600e3, DAY = 24 * HOUR;
export const QUIET_AFTER = DAY;   // a loop that says it is running, but has said nothing for this long

export const time = (value) => { const at = value == null || value === '' ? NaN : Date.parse(value); return Number.isNaN(at) ? null : at; };

const LOOP = { active: 'running', running: 'running', 'in-progress': 'running', waiting: 'idle', paused: 'paused', blocked: 'blocked', queued: 'queued',
  complete: 'done', completed: 'done', done: 'done', incomplete: 'stopped', cancelled: 'stopped', stopped: 'stopped', failed: 'failed' };
const STAGE = { passed: 'passed', done: 'passed', complete: 'passed', capped: 'capped', running: 'running', judging: 'running', 'in-progress': 'running', active: 'running',
  decision: 'waiting', review: 'waiting', blocked: 'blocked', failed: 'failed', paused: 'paused', parked: 'paused', queued: 'todo', todo: 'todo', 'not-started': 'todo', skipped: 'skipped' };
export const loopStatus = (word) => LOOP[word] || 'unknown';
export const stageStatus = (word) => STAGE[word] || 'unknown';
export const ENDED = ['done', 'stopped', 'failed'];

// The order an operator wants them in: what moves, then what does not. What waits on them leads its group.
export const GROUPS = [
  ['running', 'Running'], ['quiet', 'Gone quiet'], ['blocked', 'Blocked'], ['paused', 'Paused'],
  ['idle', 'Idle'], ['queued', 'Queued'], ['unknown', 'Status unknown'], ['ended', 'Finished'],
];

const round = (r, i) => ({ number: r.number ?? i + 1, at: time(r.completedAt) ?? time(r.startedAt), from: time(r.startedAt), status: r.status || 'unknown', phase: r.phase || '',
  score: r.measurements?.score ?? null, bar: r.measurements?.scoreBar ?? null, blockers: r.measurements?.blockers ?? null, majors: r.measurements?.majors ?? null, summary: r.summary || '' });

const count = (stages) => {
  const closed = stages.filter((s) => ['passed', 'capped', 'failed', 'skipped'].includes(s.status)).length;
  return stages.length ? { done: closed, total: stages.length, percent: Math.round((closed * 100) / stages.length) } : null;
};

const only = (all) => (all.length === 1 ? all[0] : null);
const join = (root, path) => (path.startsWith('/') ? path : `${root.replace(/\/$/, '')}/${path}`);

function fromTracker(tracker) {
  const { state } = tracker;
  const items = state.items.map((item) => ({
    id: item.id, title: item.title, status: stageStatus(item.status), said: item.status, wave: String(item.wave), result: item.note || '', target: item.target ?? null,
    rounds: (tracker.rounds?.[item.id] || []).map(round), cap: null, doneAt: time(item.doneAt),
    shots: (item.shots || []).map((s) => ({ at: time(s.at), before: s.before ? join(tracker.path, s.before) : null, after: s.after ? join(tracker.path, s.after) : null, caption: s.caption || item.title, stage: item.id })),
  }));
  const lanes = state.waves.map((wave) => {
    const stages = items.filter((item) => item.wave === String(wave.id));
    return { id: String(wave.id), title: wave.theme, note: wave.focus || '', status: '', stages, progress: count(stages) };
  }).filter((lane) => lane.stages.length);
  const open = state.loops.filter((loop) => !ENDED.includes(loopStatus(loop.status)));
  const decisions = items.filter((item) => item.status === 'waiting').map((item) => {
    // It holds up the loop that names it. With only one loop at work in the repository, or in
    // its phase, that is the one.
    const loop = open.find((one) => one.item === item.id) || (open.length === 1 ? open[0] : null) || only(open.filter((one) => items.find((i) => i.id === one.item)?.wave === item.wave));
    return { id: `${tracker.project}:${item.id}`, title: item.said === 'review' ? `Accept “${item.title}”?` : item.title, question: item.result, path: tracker.path, kind: item.said === 'review' ? 'review' : 'choice', options: [], at: item.rounds.at(-1)?.at ?? null,
      project: tracker.project, loop: loop ? `${tracker.project}/${loop.id}` : null, stage: item.id, answerIn: tracker.source, evidence: item };
  });
  const loops = state.loops.map((loop) => {
    const current = items.find((item) => item.id === loop.item) || null;
    // Items do not say which loop judged them, so a round is the loop's own only when no other could have.
    const own = state.loops.length === 1 ? items : current ? [current] : [];
    // Nor is the whole roadmap this loop's progress when others share it: then it is the phase its item is in.
    const phase = state.loops.length > 1 && current ? lanes.find((lane) => lane.stages.includes(current)) : null;
    return {
      id: `${tracker.project}/${loop.id}`, kind: 'tracker', title: loop.title || loop.id, project: tracker.project, said: loop.status, status: loopStatus(loop.status),
      harness: loop.harness || '', machine: loop.machine || '', summary: loop.summary || '', updated: time(loop.updatedAt), stage: current?.id ?? loop.item ?? null, phase: loop.stage || '',
      step: current?.title || loop.item || '', round: loop.round ?? null, cap: null, lanes, unit: 'items', progress: phase ? phase.progress : count(items), scope: phase ? 'phase' : 'roadmap', part: phase, at: current,
      rounds: own.flatMap((item) => item.rounds.map((r) => ({ ...r, stage: item.id, title: item.title }))), shots: own.flatMap((item) => item.shots),
      decisions: decisions.filter((d) => d.loop === `${tracker.project}/${loop.id}`), sessions: [], next: null, overdue: false, source: tracker.source, url: '', active: null,
    };
  });
  return { loops, decisions, lanes, items };
}

function fromRun(run) {
  const asked = run.operatorDecisions.filter((d) => d.status === 'pending' && d.links?.stageId), held = (lane, s) => s.status === 'blocked' && asked.some((d) => d.links.stageId === s.id && (!d.links.laneId || d.links.laneId === lane.id));
  const shown = run.extensions?.['chief.portfolio'] || {}, source = shown.source || '', evidence = (run.evidence || []).filter((e) => e.kind === 'image' && !['missing', 'remote', 'changed', 'unread'].includes(shown.evidence?.[e.id]) && !/^[a-z][a-z0-9+.-]+:|\.svg$/i.test(e.uri));   // an SVG is served as its text; a picture is shown only while it is what the loop saw, and what lies elsewhere is only a link
  // A file beside the record is named from there.
  const placed = (uri) => (/^([a-z][a-z0-9+.-]+:|\/)/i.test(uri) || !source ? uri : `${source.replace(/\/[^/]*$/, '')}/${uri}`);
  const lanes = run.lanes.map((lane) => {
    const stages = lane.stages.map((s) => ({
      id: s.id, title: s.title, status: held(lane, s) ? 'waiting' : stageStatus(s.status), said: s.status, result: s.result?.summary || '', target: s.result?.scoreBar ?? null, rounds: s.rounds.map(round),
      seen: s.roundSummary.observed, current: s.roundSummary.current, cap: s.roundSummary.cap, score: s.result?.score ?? null, doneAt: null, estimate: s.estimate || '',
      shots: evidence.filter((e) => e.links?.stageId === s.id && (!e.links.laneId || e.links.laneId === lane.id)).map((e) => ({ at: time(e.capturedAt), before: null, after: placed(e.uri), caption: e.caption || e.title, stage: s.id })),
    }));
    return { id: lane.id, title: lane.title, note: lane.summary || '', status: lane.status === 'blocked' && stages.some((s) => s.status === 'waiting') ? 'needs' : loopStatus(lane.status), stages, progress: count(stages) };
  });
  const stages = lanes.flatMap((lane) => lane.stages.map((s) => ({ ...s, lane: lane.id })));
  const now = stages.find((s) => s.status === 'running') || stages.find((s) => ['waiting', 'blocked', 'paused'].includes(s.status)) || null;
  const decisions = run.operatorDecisions.filter((d) => d.status === 'pending').map((d) => ({ id: `${run.id}:${d.id}`, title: d.title, question: d.question, kind: 'choice', options: d.options, at: time(d.requestedAt),
    project: run.project, loop: run.id, stage: d.links?.stageId || null, answerIn: '', evidence: stages.find((s) => s.id === d.links?.stageId && (!d.links.laneId || s.lane === d.links.laneId)) || null }));
  const proof = (run.evidence || []).map((e) => { const s = stages.find((one) => one.id === e.links?.stageId && (!e.links.laneId || one.lane === e.links.laneId)), r = run.lanes.flatMap((lane) => lane.stages.flatMap((one) => one.rounds)).find((one) => one.id === e.links?.roundId);
    return { id: e.id, run: run.id, title: e.title, caption: e.caption || '', kind: e.kind, stage: s?.title || '', round: r?.number ?? null, at: time(e.capturedAt), uri: e.uri, state: shown.evidence?.[e.id] || 'unchecked', hash: e.sha256 || '' }; });
  return {
    id: run.id, kind: 'run', title: run.title, project: run.project, said: run.status, status: loopStatus(run.status), harness: [...new Set(run.nativeSessions.map((s) => s.provider))].join(', '), machine: '',
    summary: run.runtime.summary, updated: time(run.observedAt), stage: now?.id ?? null, phase: '', step: now?.title || '', round: now?.current ?? null, cap: now?.cap ?? null, lanes, unit: 'stages', progress: count(stages), scope: 'run',
    rounds: stages.flatMap((s) => s.rounds.map((r) => ({ ...r, stage: s.id, title: s.title }))), shots: stages.flatMap((s) => s.shots), proof, decisions, sessions: [], next: null, overdue: false, source, url: '',
    active: run.runtime.activeSeconds ?? null,
  };
}

const fromRow = (row) => ({
  id: row.id, kind: 'page', title: row.title || row.id, project: row.project || '', said: row.nativeStatus || row.status, status: loopStatus(row.status), harness: '', machine: '', summary: row.summary || '',
  updated: time(row.updated), stage: null, phase: '', step: row.stage || '', round: row.round ?? null, cap: null, lanes: [], unit: '', scope: 'run', lane: row.lane || '',
  progress: typeof row.progress === 'number' ? { done: null, total: null, percent: row.progress, label: row.progressLabel || '' } : null, rounds: [], decisions: [], sessions: [], next: null, overdue: false,
  shots: (row.media || []).filter((m) => m.kind === 'image').map((m) => ({ at: null, before: null, after: m.uri, caption: m.caption || '', stage: '' })), source: row.source || '', url: row.url || '', active: null,
});

function session(record, now) {
  // A reading can be older than the wakeup it announces, which has then passed.
  const more = record.extensions || {}, native = more.native || {}, link = more.correlation || {};
  return {
    id: record.id, external: record.externalId || '', title: more.title || record.externalId || record.id, provider: record.provider, status: loopStatus(record.status), said: native.nativeStatus || record.status, why: native.livenessReason || '',
    project: link.project || null, branch: link.branch || record.branch || null, path: record.worktree || more.projectPath || '', loop: link.loopRunId || null, likely: null, stage: record.links?.[0]?.stageId || null,
    started: time(more.startedAt), updated: time(more.updatedAt), model: native.model || '', error: native.error || '', tokens: native.tokensUsed ?? null, subagents: native.subagents ?? null, goal: native.goalStatus || '',
    next: time(native.loop?.nextWakeupAt), overdue: native.loop?.overdue || time(native.loop?.nextWakeupAt) <= now && Boolean(native.loop?.nextWakeupAt), reason: native.loop?.reason || '', wakeups: native.loop?.wakeups ?? 0, schedules: native.loop?.schedules || [],
  };
}

// A session that wakes itself or works towards a goal is a loop too, though no tracker follows it.
const fromSession = (s) => ({
  id: `session/${s.id}`, kind: 'session', title: s.title, project: s.project || '', said: s.said, status: s.status, harness: s.provider, machine: '', summary: s.next && s.reason ? `Wakes next for: ${s.reason}` : '', updated: s.updated,
  stage: null, phase: '', step: s.goal ? `Goal ${s.goal.replace(/_/g, ' ')}` : s.wakeups ? `Woken ${s.wakeups} ${s.wakeups === 1 ? 'time' : 'times'} by its own timer` : '', round: null, cap: null, lanes: [], unit: '', scope: 'run', progress: null, rounds: [], shots: [], decisions: [],
  sessions: [s], next: s.next, overdue: s.overdue, source: '', url: '', active: null,
});

export function group(loop, now) {
  if (ENDED.includes(loop.status)) return 'ended';
  if (loop.status === 'running' && loop.updated !== null && now - loop.updated > QUIET_AFTER) return 'quiet';
  return GROUPS.some(([id]) => id === loop.status) ? loop.status : 'unknown';
}

export const PROVIDERS = { claude: 'Claude Code', codex: 'Codex', opencode: 'OpenCode', chief: 'Chief', cursor: 'Cursor', gemini: 'Gemini' };
const SOURCES = { reading: 'The last reading', 'git-workspace': 'Workspace folder', 'private-workspace': 'Private workspace', 'market-record': 'Market record', 'workspace-system': 'Shared system', 'workspace-links': 'Links to other tools', 'readme-tracker': 'Roadmap tracker', 'loop-run': 'Loop records', 'loop-run-manifests': 'Loop records', 'external-runs': 'Other runs', 'vibe-trackers': 'Loop pages' };
const sourceName = (source) => {
  const id = String(source.id || ''), who = Object.keys(PROVIDERS).find((p) => id.includes(p)), words = (id || source.kind).replace(/[-_:]/g, ' ');
  if (id === 'observer-git') return 'Git branches';
  if (source.kind === 'native-observer' && who === 'chief') return 'Chief runs';
  return source.kind === 'native-observer' && who ? `${PROVIDERS[who]} sessions` : SOURCES[source.kind] || words.charAt(0).toUpperCase() + words.slice(1);
};

// What the market record says of each project. The shared system, where the configuration names one, comes first.
export const VERDICTS = ['threat', 'socket', 'ignore', 'unjudged'];
const WEIGHT = { high: 0, medium: 1, low: 2 };
function market(record, projects, workspace) {
  const system = workspace?.system;
  if (!record) return null;
  const shared = Array.isArray(system?.projects) ? system.projects : [];
  // A repository is known by its owner too: a name alone is often a common word.
  const rivals = [...new Map(record.competitors.flatMap((c) => c.projects.map((j) => ({ ...c, owner: c.kind === 'open-source' && c.id.includes('/') ? c.id.slice(0, c.id.lastIndexOf('/') + 1) : '', project: j.project, verdict: j.verdict, why: j.why, judged: time(j.judgedAt) }))).map((r) => [`${r.project}|${r.id}`, r])).values()];
  const work = record.impacts.map((i) => ({ ...i, rivals: i.competitors.map((id) => record.competitors.find((c) => c.id === id)).filter(Boolean),
    items: i.items.map((id) => ({ id, item: projects.find((p) => p.id === i.project)?.items.find((one) => one.id === id) || null })), board: ((p) => (!p ? 'away' : p.issue ? 'unread' : p.items.length ? 'here' : 'none'))(projects.find((p) => p.id === i.project)) })).sort((a, b) => WEIGHT[a.impact] - WEIGHT[b.impact]);
  // What has to wait stands below what it waits for. Two that wait for each other keep their order.
  for (const w of [...work]) { const last = Math.max(-1, ...(w.after || []).map((id) => work.findIndex((one) => one.id === id))); if (last > work.indexOf(w) && !work[last].after?.includes(w.id)) { work.splice(last + 1, 0, w); work.splice(work.indexOf(w), 1); } }
  const names = [...new Set([...rivals.map((r) => r.project), ...work.map((w) => w.project), ...shared, ...projects.map((p) => p.id), ...(record.scans || []).map((s) => s.project)])];
  const rows = names.map((name) => {
    const theirs = rivals.filter((r) => r.project === name), scan = record.scans?.find((s) => s.project === name);
    // The threat that asks for the most urgent work leads, then the latest one judged.
    const asks = work.filter((w) => w.project === name), urgent = (r) => { const at = asks.findIndex((w) => w.competitors.includes(r.id)); return at < 0 ? asks.length : at; };
    const nearest = theirs.filter((r) => r.verdict === 'threat').sort((a, b) => urgent(a) - urgent(b) || (b.judged ?? 0) - (a.judged ?? 0) || (b.stars ?? 0) - (a.stars ?? 0));
    return { id: name, project: projects.find((p) => p.id === name || p.name === name) || null, rivals: [...nearest, ...theirs.filter((r) => r.verdict !== 'threat')], work: asks, nearest: nearest[0] || null,
      counts: Object.fromEntries(VERDICTS.map((v) => [v, theirs.filter((r) => r.verdict === v).length])), scanned: scan ? time(scan.at) : null, partly: scan ? !scan.complete : false, shared: shared.includes(name) };
  }).sort((a, b) => b.work.filter((w) => w.impact === 'high').length - a.work.filter((w) => w.impact === 'high').length || b.work.length - a.work.length || b.counts.threat - a.counts.threat || a.id.localeCompare(b.id));
  return { key: seenKey(workspace), record, rows, work, rivals, system: system?.name || '', updated: time(record.updated), tracked: new Set(record.competitors.map((c) => c.id)).size };
}

// What a reader has seen, small enough to keep in the browser, and what is different since. Anything else kept there is a first visit.
/** Where a browser keeps what was read of a workspace's market. */
export const seenKey = (workspace) => `market-seen:${[workspace?.config, workspace?.root].filter(Boolean).join('|')}`;
export const readable = (seen) => typeof seen?.at === 'number' && [seen.verdicts, seen.work].every((part) => part && typeof part === 'object' && !Array.isArray(part) && Object.values(part).every((said) => typeof said === 'string'));
const pressing = (i) => `${i.impact}${i.operator ? ', asks' : ''}`;
export const digest = (record, now) => ({ at: now, verdicts: Object.fromEntries(record.competitors.flatMap((c) => c.projects.map((j) => [`${j.project}|${c.id}`, j.verdict]))), work: Object.fromEntries(record.impacts.map((i) => [`${i.project}|${i.id}`, pressing(i)])) });
export function changes(market, seen) {
  if (!market || !readable(seen)) return [];
  const left = (kept, here, id) => Object.keys(kept).filter((key) => key.startsWith(`${id}|`) && !here.some((one) => key === `${id}|${one.id}`));
  // A project can leave the record altogether, and what it had is then news too.
  const absent = [...new Set([...Object.keys(seen.verdicts), ...Object.keys(seen.work)].map((key) => key.split('|')[0]))].filter((id) => !market.rows.some((row) => row.id === id));
  return [...market.rows, ...absent.map((id) => ({ id, rivals: [], work: [] }))].map((row) => {
    const moved = row.rivals.map((r) => ({ ...r, was: seen.verdicts[`${row.id}|${r.id}`] })).filter((r) => r.was !== r.verdict);
    const threats = moved.filter((r) => r.verdict === 'threat'), work = row.work.filter((w) => !seen.work[`${row.id}|${w.id}`]).map((w) => ({ ...w, turn: w.operator ? 'New question' : 'New work' })), pressed = row.work.map((w) => ({ ...w, was: seen.work[`${row.id}|${w.id}`] })).filter((w) => w.was && w.was !== pressing(w)).map((w) => ({ ...w, turn: w.operator && !w.was.endsWith('asks') ? 'New question' : !w.operator && w.was.endsWith('asks') ? 'Question answered' : 'New priority' }));
    const lost = left(seen.verdicts, row.rivals, row.id), ended = left(seen.work, row.work, row.id).map((key) => key.slice(row.id.length + 1)), done = ended.length;
    const eased = [...moved.filter((r) => r.was === 'threat').map((r) => ({ name: r.name, why: r.why })), ...lost.filter((key) => seen.verdicts[key] === 'threat').map((key) => ({ name: key.slice(row.id.length + 1), why: 'It left the record.' }))], gone = eased.length;
    return { id: row.id, threats, eased, gone, work, ended, pressed, done, dropped: lost.filter((key) => seen.verdicts[key] !== 'threat').length, others: moved.filter((r) => !['threat', 'unjudged'].includes(r.verdict) && r.was !== 'threat').length, waiting: moved.filter((r) => r.verdict === 'unjudged').length, loud: threats.length + gone + work.length + pressed.length + done };
  }).filter((c) => c.loud || c.others || c.waiting || c.dropped).sort((a, b) => b.loud - a.loud);
}

/** How far a piece of work is: waiting on the reader, on no roadmap yet, planned there, or begun. */
export const STAGES = ['asks', 'none', 'idea', 'planned', 'begun'];
export const stage = (w) => { const items = w.items.map((i) => i.item).filter(Boolean); return w.operator ? 'asks' : items.some((i) => i.status !== 'todo') ? 'begun' : items.length ? 'planned' : 'idea'; };
/** Whether a finding has work that far along, or, for 'none', is a threat nobody answers. */
export const reached = (one, s) => (s === 'none' ? one.verdict === 'threat' && !one.work.length : one.work.some((w) => stage(w) === s));

/** Work that is first of all about this rival stands for it; what only mentions it is told where there is no such work. */
export const about = (market, r) => { const named = market.work.filter((w) => w.project === r.project && w.competitors.includes(r.id)), own = named.filter((w) => w.competitors[0] === r.id); return own.length ? own : named; };

/** Every verdict with its day, and what is new since a reading: one list, newest first, of what matters most first within a day. */
export function findings(market, seen) {
  const news = changes(market, seen), moved = news.flatMap((c) => [...c.work, ...c.pressed]), work = news.flatMap((c) => [...c.work, ...c.pressed].map((w) => ({ project: c.id, id: w.id, what: w.rivals.map((r) => r.name).join(', ') || w.title, why: w.why, turn: w.turn, at: null, verdict: '', kind: '', work: [w] })));
  const left = news.flatMap((c) => [...c.eased.filter((r) => !market.rivals.some((one) => one.project === c.id && one.name === r.name)).map((r) => [r.name, r.why, 'No longer a threat']), ...c.ended.map((id) => [id, 'Its work is done, or was renamed.', 'Left the record'])].map(([what, why, turn]) => ({ project: c.id, id: '', what, why, turn, at: null, verdict: '', kind: '', work: [] })));
  const judgement = (r) => { const was = readable(seen) ? seen.verdicts[`${r.project}|${r.id}`] : r.verdict; return was === r.verdict ? '' : r.verdict === 'threat' ? 'New threat' : was === 'threat' ? 'No longer a threat' : 'New verdict'; };
  // A rival has one row. Where its verdict is not the news, new work that is first of all about it can be.
  const turn = (r) => { const said = judgement(r), mine = ['', 'New verdict'].includes(said) && moved.filter((w) => w.project === r.project && w.competitors[0] === r.id); return (mine && (mine.find((w) => w.turn === 'New question') || mine[0])?.turn) || said; };
  const judged = market.rivals.map((r) => ({ project: r.project, id: r.id, what: r.name, why: r.why, about: r.about, turn: turn(r), at: r.judged, verdict: r.verdict, kind: r.kind, owner: r.owner, stars: r.stars, url: r.url, work: about(market, r) }));
  // What a rival's row tells already is not told again on its own.
  const own = work.filter((w) => !judged.some((r) => !['', 'New verdict'].includes(r.turn) && r.work.some((one) => one.id === w.id && one.project === w.project)));
  const rank = (one) => VERDICTS.indexOf(one.verdict) * 2 - (one.work.length ? 1 : 0);
  return [...own, ...left, ...judged].sort((a, b) => (b.at || 0) - (a.at || 0) || rank(a) - rank(b) || a.project.localeCompare(b.project));
}

export function build(snapshot, now = Date.now()) {
  const trackers = (snapshot.trackers || []).filter((t) => t.state).map((t) => ({ project: t.project, ...fromTracker(t) }));
  const runs = (snapshot.loopRuns || []).map(fromRun);
  // A tracker site's page repeats what its own rows say, so the rows stand for it, with the page's shots.
  const rows = snapshot.runs || [], followed = new Set(rows.map((r) => r.page).filter(Boolean));
  const pages = rows.filter((r) => !followed.has(r.id)).map(fromRow);
  const sessions = (snapshot.nativeSessions || []).map((record) => session(record, now));
  const loops = [...trackers.flatMap((t) => t.loops), ...runs, ...pages];
  for (const s of sessions) {
    const loop = s.loop && loops.find((one) => one.id === s.loop);
    if (loop) {
      loop.sessions.push(s);
      if (s.next !== null && (loop.next === null || s.next < loop.next)) Object.assign(loop, { next: s.next, overdue: s.overdue });
    } else if (s.next !== null || s.goal || s.schedules.length) { loops.push(fromSession(s)); s.loop = `session/${s.id}`; }
  }
  // A tracker does not name its sessions. One in the same project, with the same tool, very likely works for the
  // only open loop there, or for the one whose item its branch is named after. It is shown as a guess.
  for (const s of sessions.filter((one) => one.project && !one.loop)) {
    const near = loops.filter((l) => l.kind !== 'session' && l.project === s.project && !ENDED.includes(l.status) && (!l.harness || l.harness.toLowerCase().includes(s.provider)));
    const named = near.filter((l) => s.branch && (l.stage === s.branch || l.id.endsWith(s.branch)));
    const guess = (near.length === 1 ? near : named.length === 1 ? named : [])[0];
    s.likely = guess?.id ?? null;
    if (guess) (guess.near ||= []).push(s);
  }
  for (const loop of loops) {
    loop.group = group(loop, now);
    loop.rounds.sort((a, b) => (a.at ?? 0) - (b.at ?? 0));
  }
  const order = GROUPS.map(([id]) => id);
  loops.sort((a, b) => order.indexOf(a.group) - order.indexOf(b.group) || Boolean(b.decisions.length) - Boolean(a.decisions.length) || (b.updated ?? 0) - (a.updated ?? 0) || a.title.localeCompare(b.title));
  const decisions = [...trackers.flatMap((t) => t.decisions), ...runs.flatMap((r) => r.decisions)].sort((a, b) => (a.at ?? Infinity) - (b.at ?? Infinity));
  const unread = (snapshot.trackers || []).filter((t) => !t.state);
  const projects = (snapshot.projects || []).map((p) => {
    const tracker = trackers.find((t) => t.project === p.id), theirs = loops.filter((l) => l.project === p.id || l.project === p.name);
    // Counting nothing is not the same as a roadmap that could not be read.
    const progress = tracker ? count(tracker.items) : p.roadmap?.total ? { done: p.roadmap.complete, total: p.roadmap.total, percent: Math.round((p.roadmap.complete * 100) / p.roadmap.total) } : null;
    return { id: p.id, name: p.name, path: p.path, description: p.description || '', branch: p.activity?.branch || '', commit: p.activity?.lastCommit || '', committed: time(p.activity?.lastCommitAt), dirty: p.activity?.dirtyFiles ?? null,
      worktrees: p.activity?.worktrees ?? null, lanes: tracker?.lanes || [], items: tracker?.items || [], progress, issue: unread.find((t) => t.project === p.id)?.issue || '', loops: theirs,
      open: theirs.filter((l) => l.group !== 'ended').length, decisions: decisions.filter((d) => d.project === p.id || d.project === p.name), roadmap: (snapshot.roadmap || []).filter((r) => r.project === p.id || r.project === p.name) };
  }).sort((a, b) => (b.committed ?? 0) - (a.committed ?? 0));
  const shots = loops.flatMap((l) => l.shots.map((s) => ({ ...s, loop: l.id, title: l.title, project: l.project })))
    .concat(trackers.filter((t) => t.loops.length !== 1).flatMap((t) => t.items.flatMap((i) => i.shots.map((s) => ({ ...s, loop: null, title: i.title, project: t.project })))));
  // What happened, latest first: every round that was judged, every item closed without one, every loop that ended.
  const happened = [
    ...trackers.flatMap((t) => t.items.flatMap((i) => [...i.rounds.map((r) => ({ kind: 'round', at: r.at, round: r, title: i.title, stage: i.id, project: t.project, loop: t.loops.length === 1 ? t.loops[0] : null })),
      ...(i.rounds.length || i.doneAt === null ? [] : [{ kind: 'done', at: i.doneAt, title: i.title, stage: i.id, project: t.project, loop: t.loops.length === 1 ? t.loops[0] : null }])])),
    ...runs.flatMap((l) => l.rounds.map((r) => ({ kind: 'round', at: r.at, round: r, title: r.title, stage: r.stage, project: l.project, loop: l }))),
    ...loops.filter((l) => l.group === 'ended').map((l) => ({ kind: l.status, at: l.updated, title: l.title, stage: '', project: l.project, loop: l })),
  ].filter((e) => e.at !== null && e.at <= now).sort((a, b) => b.at - a.at);
  const seen = new Set(), sources = (snapshot.sources || []).map((s) => ({ ...s, name: sourceName(s), ok: s.status === 'ok' }));
  // What may hide a loop or a question, so nobody takes silence for an idle workspace. A tool that is not installed hides nothing, and nor do branches.
  const gaps = [...sources.filter((s) => !s.ok && s.status !== 'unavailable' && s.kind !== 'readme-tracker' && s.id !== 'observer-git').map((s) => ({ kind: s.kind, title: s.name, why: String(s.message || (s.status === 'missing' ? 'not found' : '')), project: null })),
    ...unread.map((t) => ({ kind: 'readme-tracker', title: `The roadmap of ${t.project}`, why: t.issue || '', project: t.project }))];
  return {
    happened, read: trackers.map((t) => t.project), failed: gaps.find((g) => g.kind === 'reading')?.why || '',
    workspace: snapshot.workspace?.name || 'Workspace', root: snapshot.workspace?.root || '', config: snapshot.workspace?.config || '', links: snapshot.workspace?.links || [], collected: time(snapshot.generatedAt), loops, decisions, sessions, projects,
    shots: shots.filter((s) => { const key = `${s.before}|${s.after}`; return !seen.has(key) && seen.add(key); }).sort((a, b) => (b.at ?? 0) - (a.at ?? 0)),
    proposed: (snapshot.gauntlets || []).filter((g) => g.kind === 'proposed'), past: (snapshot.gauntlets || []).filter((g) => g.kind !== 'proposed'), research: snapshot.research || [], ideas: snapshot.ideas || [], competitors: snapshot.competitors || [],
    sources, gaps, market: market(snapshot.market, projects, snapshot.workspace),
  };
}
