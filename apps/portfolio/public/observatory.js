import { build, GROUPS } from './model.js';
import { ago, axis, badge, chart, DAY, empty, html, icon, judged, link, marks, meter, plural, sentence, short, shot, span, tally, ticks, timeline, when, WORDS } from './parts.js';

const $ = (selector) => document.querySelector(selector);
const page = { notice: '', snapshot: null, model: null, error: '', live: true, query: '', range: 1, pick: {} };
const to = (...parts) => `#/${parts.map(encodeURIComponent).join('/')}`;
const route = () => location.hash.replace(/^#\/?/, '').split('/').map(decodeURIComponent);
const found = (...values) => !page.query || values.join(' ').toLowerCase().includes(page.query);
const stagesOf = (loop) => loop.lanes.flatMap((lane) => lane.stages);
const unread = (m) => { const n = m.sources.filter((s) => !s.ok).length; return n ? html` <a class="unread" href="${to('sources')}">${icon('waiting')}${plural(n, 'source')} not fully read</a>` : ''; };
const head = (title, text, crumb, after) => html`<header class="head">${crumb ? html`<span class="crumb">${crumb}</span>` : ''}<h1>${title}</h1>${text || after ? html`<p>${text}${after}</p>` : ''}</header>${page.notice}`;
const title = (text, note, end) => html`<div class="title"><h2>${text}</h2>${note ? html`<span class="num">${note}</span>` : ''}${end ? html`<div class="end">${end}</div>` : ''}</div>`;
const nothing = (what) => (page.query ? empty(`Nothing matches “${page.query}”`, 'Try a loop, a project or a stage.') : what);
const PROVIDERS = { claude: 'Claude Code', codex: 'Codex', opencode: 'OpenCode', chief: 'Chief', cursor: 'Cursor', gemini: 'Gemini' };
const tool = (name) => PROVIDERS[name] || sentence(name);
const list = (kind, heads, rows) => html`<div class="panel list ${kind}"><header>${heads.map((h) => html`<span>${h}</span>`)}</header>${rows}</div>`;

/* Loops */
function loopRow(loop, scale, now) {
  const stage = stagesOf(loop).find((s) => s.id === loop.stage), step = loop.step || loop.phase;
  const turn = loop.round ? `Round ${loop.round}${loop.cap ? ` of ${loop.cap}` : ''}` : '';
  return html`<a class="loop" href="${to('loop', loop.id)}" data-row>
    <div class="clip"><h3 class="clip" title="${loop.title}">${loop.title}</h3><small class="clip">${loop.group === 'needs' && loop.status === 'running' ? html`<span class="also is-running">Still running</span> · ` : ''}${[loop.project || 'No project', tool(loop.harness), loop.machine].filter(Boolean).join(' · ')}</small></div>
    ${meter(loop.progress, stagesOf(loop), loop.unit)}
    <div class="clip"><span class="clip" style="display:block" title="${step}">${step ? sentence(step) : html`<span class="faint">No stage given</span>`}</span><small class="clip">${[loop.step && stage && loop.phase ? sentence(loop.phase) : '', turn].filter(Boolean).join(' · ')}</small></div>
    ${timeline(loop, scale)}
    <span class="num muted" data-tip="Last heard from ${when(loop.updated)}">${short(loop.updated, now)}</span></a>`;
}
function table(loops, now) {
  const scale = axis(now, page.range * DAY), groups = GROUPS.map(([id, name]) => [id, name, loops.filter((l) => l.group === id)]).filter(([, , all]) => all.length);
  const rows = (all) => all.map((loop) => loopRow(loop, scale, now));
  return html`<div class="panel loops"><header><span>Loop</span><span>Progress</span><span>Working on</span>${ticks(scale)}<span>Heard</span></header>
    ${groups.map(([id, name, all]) => (id === 'ended' && loops.length > all.length && !page.query
      ? html`<details class="more group-ended" id="ended"><summary>${plural(all.length, 'finished loop')}</summary>${rows(all.slice(0, 12))}${all.length > 12 ? html`<a class="group" href="${to('history')}">All ${all.length} in history</a>` : ''}</details>`
      : html`<div class="group">${badge(id, name)}<b class="num">${all.length}</b></div>${rows(all)}`))}</div>
    <div class="legend"><span><i class="dot hit"></i>Round met its bar</span><span><i class="dot"></i>Round fell short</span><span><i class="dot bad"></i>Round had a blocker</span><span><i class="wake"></i>Next wakeup</span><span><i class="heard"></i>Last heard</span>
      <span class="is-passed"><i class="swatch"></i>Closed</span><span class="is-running"><i class="swatch"></i>Running</span><span class="is-waiting"><i class="swatch"></i>Waiting on you</span><span class="is-blocked"><i class="swatch"></i>Blocked</span><span class="is-todo"><i class="swatch"></i>Not started</span></div>`;
}
const ask = (d, now) => html`<a class="panel ask" href="${d.loop ? to('loop', d.loop, d.stage || '') : to('project', d.project)}">
  <h3>${d.title}</h3>${d.question ? html`<p>${d.question}</p>` : ''}<footer><span class="clip">${d.project} · ${d.options.length ? plural(d.options.length, 'option') : d.kind === 'review' ? 'Accept it, or ask for another round' : 'Open question'}</span><span class="num">${d.at === null ? '' : ago(d.at, now)}</span></footer></a>`;
function loopsView(m, now) {
  const running = m.loops.filter((l) => l.status === 'running' && l.group !== 'quiet').length, quiet = m.loops.filter((l) => l.group === 'quiet').length, waits = m.decisions.length;
  const loops = m.loops.filter((l) => found(l.title, l.project, l.step, l.harness, l.phase, ...stagesOf(l).map((s) => s.title))), asks = m.decisions.filter((d) => found(d.title, d.project, d.question));
  const says = `${running ? `${plural(running, 'loop')} running` : 'Nothing is running'}${waits ? `, ${plural(waits, 'decision')} waiting on you` : running ? ', nothing waiting on you' : ''}`;
  const soon = m.loops.filter((l) => l.next !== null && !l.overdue).sort((a, b) => a.next - b.next)[0];
  return html`${head(says, [quiet ? `${plural(quiet, 'loop')} went quiet more than a day ago.` : '', soon ? `Next to wake: ${soon.title}, in ${span(Math.max(0, soon.next - now))}.` : ''].filter(Boolean).join(' '), '', unread(m))}
    ${asks.length ? html`<section>${title('Waiting on you', '', asks.length > 3 ? html`<a href="${to('decisions')}">All ${asks.length} decisions</a>` : '')}<div class="asks">${asks.slice(0, 3).map((d) => ask(d, now))}</div></section>` : ''}
    <section>${title('Loops', '', html`<div class="toggle" role="group" aria-label="Time shown">${[[1, '24 hours'], [7, '7 days']].map(([days, name]) => html`<button type="button" id="range-${days}" data-range="${days}" aria-pressed="${String(page.range === days)}">${name}</button>`)}</div>`)}
      ${loops.length ? table(loops, now) : nothing(empty('No loops yet', 'A loop appears here once a repository has a roadmap tracker, or a session sets itself a timer.'))}</section>`;
}

/* One loop */
function cell(stage, chosen) {
  const n = stage.rounds.length || stage.seen;
  return html`<button type="button" class="cell is-${stage.status}" id="s-${stage.key}" data-stage="${stage.key}" aria-pressed="${String(chosen === stage)}" data-tip="${stage.title}\n${WORDS[stage.status]}">
    <b>${icon(stage.status)}<span class="clip">${stage.id}</span></b><span class="name">${stage.title}</span><small class="clip">${stage.status === 'running' && stage.current ? `Round ${stage.current}${stage.cap ? `/${stage.cap}` : ''}` : n ? plural(n, 'round') : WORDS[stage.status]}</small></button>`;
}
const item = (stage, chosen) => html`<button type="button" class="item" id="s-${stage.key}" data-stage="${stage.key}" aria-pressed="${String(chosen === stage)}">${badge(stage.status, { todo: 'To do', passed: 'Done', waiting: 'Your call', paused: 'Parked' }[stage.status])}<span class="title-text clip" title="${stage.title}">${stage.title}</span>${stage.rounds.length ? marks(stage.rounds) : ''}</button>`;
function laneBlock(lane, chosen, items) {
  const live = lane.stages.some((s) => !['passed', 'capped', 'skipped', 'todo', 'paused'].includes(s.status)) || lane.stages.includes(chosen);
  const top = html`<header><h3>${lane.title}</h3>${lane.status ? badge(lane.status) : ''}<span class="end num">${lane.progress.done} of ${lane.progress.total}</span></header>`;
  if (!items && lane.stages.length <= 12) return html`<div class="lane">${top}<div class="track" style="--n:${Math.max(lane.stages.length, 5)}">${lane.stages.map((s) => cell(s, chosen))}</div></div>`;
  return html`<div class="lane">${top}<div class="steps" data-tip="${tally(lane.stages).map(([status, n]) => `${n} ${WORDS[status].toLowerCase()}`).join('\n')}">${lane.stages.map((s) => html`<i class="is-${s.status}"></i>`)}</div>
    <details class="more items" id="lane-${lane.id}" ${live ? html`open` : ''}><summary>${plural(lane.stages.length, 'item')}</summary>${lane.stages.map((s) => item(s, chosen))}</details></div>`;
}
function stagePanel(stage, now, unit) {
  if (!stage) return '';
  return html`<aside class="panel side" aria-label="Chosen ${unit === 'items' ? 'item' : 'stage'}"><div><span class="faint clip" style="display:block;font-size:12px">${stage.id}</span><h2>${stage.title}</h2></div><div>${badge(stage.status)}</div>
    ${stage.result ? html`<p>${stage.result}</p>` : ''}${chart(stage)}
    ${stage.rounds.length ? html`<ol class="rounds">${[...stage.rounds].reverse().map((r) => html`<li><b class="num">${r.number}</b><span>${judged(r)}</span><time title="${when(r.at)}">${r.at === null ? '' : ago(r.at, now)}</time>${r.summary ? html`<p>${r.summary}</p>` : ''}</li>`)}</ol>`
      : html`<p class="faint">${stage.seen ? `${plural(stage.seen, 'round')} counted, but not written up one by one.` : ['todo', 'queued'].includes(stage.status) ? 'No rounds yet.' : 'No rounds were recorded.'}</p>`}</aside>`;
}
function gantt(loop, now) {
  const rows = stagesOf(loop).map((s) => ({ ...s, rounds: s.rounds.filter((r) => r.at !== null) })).filter((s) => s.rounds.length);
  if (rows.length < 2) return '';
  const from = Math.min(...rows.flatMap((s) => s.rounds.map((r) => r.from ?? r.at))), scale = axis(now, Math.max(now - from, 3600e3) * 1.04);
  const day = (at) => new Date(at).toLocaleDateString(undefined, { day: 'numeric', month: 'short', ...(scale.range < 2 * DAY ? { hour: '2-digit', minute: '2-digit' } : {}) });
  return html`<section>${title('Timeline', `${span(now - from)} from the first round`)}<div class="panel gantt"><div class="row axisrow"><span></span><div class="axis"><span style="left:0">${day(scale.from)}</span><span style="left:${scale.at((scale.from + now) / 2)}%">${day((scale.from + now) / 2)}</span><span style="left:${scale.at(now)}%">Now</span></div></div>
    ${rows.slice(-14).map((s) => html`<div class="row is-${s.status}"><span class="clip" title="${s.title}">${s.title}</span><div class="time"><i class="now" style="left:${scale.at(now)}%"></i><i class="span" style="left:${scale.at(s.rounds[0].from ?? s.rounds[0].at)}%;right:${100 - scale.at(s.status === 'running' ? now : s.rounds.at(-1).at)}%"></i>
      ${s.rounds.map((r) => html`<i class="dot ${r.score === null && r.status !== 'passed' ? 'none' : (r.bar !== null ? r.score >= r.bar && !r.majors && !r.blockers : r.status === 'passed') ? 'hit' : ''}" style="left:${scale.at(r.at)}%" data-tip="Round ${r.number}: ${judged(r).toLowerCase()}\n${when(r.at)}"></i>`)}</div></div>`)}</div></section>`;
}
const call = (d) => html`<div class="panel call">${badge('needs')}<h3>${d.title}</h3>${d.question ? html`<p>${d.question}</p>` : ''}${d.options.length ? html`<ul class="options">${d.options.map((o) => html`<li><b>${o.label}</b><span>${o.description}</span></li>`)}</ul>` : ''}
  <p class="faint" style="font-size:12.5px">${d.answerIn ? 'Answer in the loop’s own session, or in its roadmap.' : 'Answer in the loop’s own session.'} Chief only shows the question.</p></div>`;
function loopView(m, now, [, id, wanted]) {
  const loop = m.loops.find((l) => l.id === id), back = html`<a href="${to('loops')}">Loops</a>`;
  if (!loop) return html`${head('This loop is no longer reported', 'It may have been renamed, or its source removed.', back)}`;
  const stages = stagesOf(loop); for (const lane of loop.lanes) for (const s of lane.stages) s.key = `${lane.id}.${s.id}`;
  const chosen = stages.find((s) => s.key === page.pick[id]) || stages.find((s) => s.id === wanted) || stages.find((s) => s.id === loop.stage) || stages.findLast((s) => s.rounds.length) || stages[0];
  const last = loop.rounds.filter((r) => r.score !== null).at(-1), url = link(loop.url);
  const facts = [['Progress', loop.progress ? `${loop.progress.percent}%` : 'Not reported', loop.progress?.total ? `${loop.progress.done} of ${loop.progress.total} ${loop.scope === 'roadmap' ? 'roadmap items' : loop.unit}` : loop.progress?.label],
    ['Round', loop.round ? `${loop.round}${loop.cap ? ` of ${loop.cap}` : ''}` : 'Not reported', sentence(loop.phase) || (loop.step ? loop.step : '')],
    ['Last score', last ? last.score : loop.rounds.length ? 'Unscored' : 'None yet', last ? [last.bar ? `Its bar is ${last.bar}` : '', last.at === null ? '' : ago(last.at, now)].filter(Boolean).join(' · ') : ''],
    ['Last heard', loop.updated === null ? 'Unknown' : ago(loop.updated, now), loop.group === 'quiet' ? 'It still says it is running' : loop.updated === null ? '' : when(loop.updated)],
    loop.next !== null ? ['Next wakeup', loop.overdue ? 'Overdue' : `In ${span(Math.max(0, loop.next - now))}`, when(loop.next)] : loop.active !== null ? ['Time at work', span(loop.active * 1000), 'About, without pauses'] : null].filter(Boolean);
  const lanes = loop.lanes.map((lane) => laneBlock(lane, chosen, loop.unit === 'items'));
  return html`${head(loop.title, loop.summary, html`${back} / ${loop.project ? html`<a href="${to('project', loop.project)}">${loop.project}</a>` : 'No project'}`)}
    <p style="margin:-10px 0 16px;display:flex;gap:14px;align-items:baseline">${badge(loop.group === 'ended' ? loop.status : loop.group)}<span class="muted">${[tool(loop.harness), loop.machine].filter(Boolean).join(' on ')}</span>${url ? html`<a class="link" href="${url}" target="_blank" rel="noreferrer">Open its page</a>` : ''}</p>
    <dl class="panel facts">${facts.map(([name, value, note]) => html`<div><dt>${name}</dt><dd class="num clip">${value}</dd><small class="clip" title="${note || ''}">${note || ' '}</small></div>`)}</dl>
    ${loop.decisions.map(call)}
    ${lanes.length ? html`<div class="split"><div><section>${title(loop.unit === 'items' ? 'Roadmap' : 'Stages', loop.unit === 'items' ? 'Everything planned in this repository' : '')}<div class="panel">${lanes}</div></section>${gantt(loop, now)}</div>${stagePanel(chosen, now, loop.unit)}</div>` : ''}
    ${loop.shots.length ? html`<section>${title('Before and after', plural(loop.shots.length, 'shot'))}<div class="shots">${[...loop.shots].sort((a, b) => (b.at ?? 0) - (a.at ?? 0)).slice(0, 6).map((s) => shot(s, now, ''))}</div></section>` : ''}
    ${loop.sessions.length ? html`<section>${title('Sessions', 'Proven to belong to this loop')}${sessionList(loop.sessions, now, m.loops)}</section>` : ''}
    ${loop.source ? html`<p class="faint" style="font-size:12.5px;overflow-wrap:anywhere">Read from ${loop.source}</p>` : ''}`;
}

/* The rest */
function decisionsView(m, now) {
  const all = m.decisions.filter((d) => found(d.title, d.project, d.question));
  return html`${head(m.decisions.length ? `${plural(m.decisions.length, 'decision')} waiting on you` : 'Nothing is waiting on you', 'Oldest first. Answer in the loop’s own session: Chief shows a question and never answers it.')}
    ${all.length ? html`<div class="stack">${all.map((d) => { const loop = m.loops.find((l) => l.id === d.loop); return html`<article class="panel ask"><h3 style="font-size:15px">${d.title}</h3>${d.question ? html`<p style="-webkit-line-clamp:6;max-width:86ch">${d.question}</p>` : ''}
      ${d.options.length ? html`<ul class="options">${d.options.map((o) => html`<li><b>${o.label}</b><span>${o.description}</span></li>`)}</ul>` : ''}
      <footer><span>${d.project}${loop ? html` · <a class="link" href="${to('loop', loop.id, d.stage || '')}">${loop.title}</a>` : ''}${d.scores.filter((s) => s !== null).length ? ` · Scored ${d.scores.filter((s) => s !== null).join(', ')}` : ''}</span><span>${d.at === null ? 'No date given' : `Asked ${ago(d.at, now)}`}</span></footer></article>`; })}</div>` : nothing(empty('All clear', 'Questions from every loop collect here as they are asked.'))}`;
}
const sessionList = (all, now, loops) => list('sessions', ['Session', 'State', 'Project', 'Loop', 'Active'], all.map((s) => html`<div class="row"><div class="clip"><h3 class="clip" title="${s.title}">${s.title}</h3><small class="clip">${[tool(s.provider), s.model].filter(Boolean).join(' · ')}</small></div>
  <div data-tip="${sentence(s.why)}">${badge(s.status, s.status === 'idle' ? 'Idle' : undefined)}${s.error ? html`<small class="clip" title="${s.error}">${sentence(s.error.replace(/_/g, ' '))}</small>` : ''}</div>
  <div class="clip"><span class="clip" style="display:block" title="${s.path}">${s.project || s.path.split('/').pop() || html`<span class="faint">Unknown</span>`}</span><small class="clip">${s.branch || (s.project ? 'Branch unknown' : 'Outside your projects')}</small></div>
  <div class="clip">${s.loop ? html`<a class="link clip" style="display:block" href="${to('loop', s.loop, s.stage || '')}">${loops.find((l) => l.id === s.loop)?.title || 'Open loop'}</a>` : html`<span class="faint">Not linked</span>`}<small class="clip">${[s.stage, s.next !== null ? `${s.overdue ? 'Was due' : 'Wakes'} ${ago(s.next, now)}` : ''].filter(Boolean).join(' · ')}</small></div>
  <span class="num muted" data-tip="Last wrote ${when(s.updated)}">${short(s.updated, now)}</span></div>`));
function sessionsView(m, now) {
  const rank = ['running', 'blocked', 'failed', 'idle', 'unknown', 'paused', 'stopped', 'done'], all = m.sessions.filter((s) => found(s.title, s.project, s.branch, s.provider, s.model)).sort((a, b) => rank.indexOf(a.status) - rank.indexOf(b.status) || (b.updated ?? 0) - (a.updated ?? 0));
  const n = m.sessions.filter((s) => s.status === 'running').length;
  return html`${head(n ? `${plural(n, 'session')} working now` : 'No session is working right now', `${plural(m.sessions.length, 'session')} found on this machine. One is tied to a loop only where a record proves it.`)}${all.length ? sessionList(all, now, m.loops) : nothing(empty('No sessions found', 'Claude Code, Codex and OpenCode sessions appear here when their folders are named in the configuration.'))}`;
}
function projectsView(m, now) {
  const all = m.projects.filter((p) => found(p.name, p.description, p.branch));
  return html`${head(plural(m.projects.length, 'project'), 'Every Git repository in the workspace, busiest first.')}${all.length ? list('projects', ['Project', 'Roadmap', 'Loops', 'Last commit', 'When'], all.map((p) => html`<a class="row" href="${to('project', p.id)}" data-row><div class="clip"><h3 class="clip">${p.name}</h3><small class="clip" title="${p.description}">${p.description || 'No description'}</small></div>
    ${p.issue ? html`<div class="meter" data-tip="${p.issue}"><small style="color:var(--waiting)">Tracker could not be read</small></div>` : p.progress ? meter(p.progress, p.items, 'items') : html`<small>No roadmap</small>`}
    <div>${p.open ? html`<span class="num">${p.open} open</span>` : html`<span class="faint">None open</span>`}${p.decisions.length ? html`<small class="num" style="color:var(--waiting)">${p.decisions.length} waiting on you</small>` : ''}</div>
    <div class="clip"><span class="clip" style="display:block" title="${p.commit}">${p.commit || 'No commits'}</span><small class="clip">${[p.branch, p.dirty ? plural(p.dirty, 'uncommitted file') : '', p.worktrees > 1 ? plural(p.worktrees, 'worktree') : ''].filter(Boolean).join(' · ')}</small></div>
    <span class="num muted">${short(p.committed, now)}</span></a>`)) : nothing(empty('No projects found', 'Point the workspace root at the folder that holds your repositories.'))}`;
}
function projectView(m, now, [, id]) {
  const p = m.projects.find((one) => one.id === id || one.name === id), back = html`<a href="${to('projects')}">Projects</a>`;
  const loops = p ? p.loops : m.loops.filter((l) => l.project === id);
  if (!p && !loops.length) return head('This project is not in the workspace', 'It may have moved.', back);
  for (const lane of p?.lanes || []) for (const s of lane.stages) s.key = `${lane.id}.${s.id}`;
  const stages = (p?.lanes || []).flatMap((l) => l.stages), chosen = stages.find((s) => s.key === page.pick[id]) || stages.find((s) => s.status === 'running') || stages.find((s) => s.rounds.length) || stages[0];
  const plain = p && !p.lanes.length ? p.roadmap : [];
  return html`${head(p?.name || id, p ? p.description : 'Reported by a loop, but not a repository in this workspace.', back)}
    ${p?.issue ? html`<p class="notice">${badge('waiting', 'Tracker not read')}<span>${sentence(p.issue)}</span></p>` : ''}
    ${p?.progress ? html`<section style="max-width:640px">${meter(p.progress, p.items, 'items done')}</section>` : ''}
    ${loops.length ? html`<section>${title('Loops')}${table(loops, now)}</section>` : ''}
    ${stages.length ? html`<div class="split"><section>${title('Roadmap')}<div class="panel">${p.lanes.map((lane) => laneBlock(lane, chosen, true))}</div></section>${stagePanel(chosen, now, 'items')}</div>` : ''}
    ${plain.length ? html`<section>${title('Roadmap', `${plain.length} goals`)}${list('plain', ['Goal', '', 'State', ''], plain.slice(0, 200).map((r) => html`<div class="row"><span>${r.title}</span><span></span>${badge(r.status === 'complete' ? 'passed' : r.status === 'active' ? 'running' : 'todo', r.status === 'complete' ? 'Done' : undefined)}<span></span></div>`))}</section>` : ''}`;
}
function shotsView(m, now) {
  const all = m.shots.filter((s) => found(s.caption, s.title, s.project));
  return html`${head('Before and after', 'What the loops changed on screen, newest first. Drag the divider, or use the arrow keys.')}${all.length ? html`<div class="shots">${all.slice(0, 40).map((s) => shot(s, now, html`${s.loop ? html`<a class="link" href="${to('loop', s.loop, s.stage || '')}">${s.title}</a>` : s.title} · ${s.project}`))}</div>` : nothing(empty('No shots yet', html`A loop adds one with <code>chief track shot</code>.`))}`;
}
function historyView(m, now) {
  const all = m.loops.filter((l) => l.group === 'ended' && found(l.title, l.project)), past = m.past.filter((g) => found(g.title, g.project, g.summary));
  return html`${head(plural(m.loops.filter((l) => l.group === 'ended').length, 'finished loop'), 'Newest first.')}${all.length ? list('plain', ['Loop', 'Project', 'Result', 'Ended'], all.map((l) => html`<a class="row" href="${to('loop', l.id)}" data-row><div class="clip"><h3 class="clip">${l.title}</h3><small class="clip">${l.summary}</small></div><span class="clip muted">${l.project}</span>${badge(l.status)}<span class="num muted">${short(l.updated, now)}</span></a>`)) : nothing(empty('Nothing has finished yet', 'A loop moves here when it completes or is stopped.'))}
    ${past.length ? html`<section style="margin-top:28px">${title('Earlier campaigns', String(past.length))}${list('plain', ['Campaign', 'Project', 'Result', ''], past.map((g) => html`<div class="row"><div class="clip"><h3 class="clip">${g.title}</h3><small class="clip">${g.summary}</small></div><span class="clip muted">${g.project}</span><span class="muted">${sentence(g.status)}</span><span></span></div>`))}</section>` : ''}`;
}
function libraryView(m) {
  const block = (name, note, rows) => (rows.length ? html`<section>${title(name, note)}${list('library', ['Title', 'Project', 'State'], rows.map((r) => { const url = link(r.url); return html`<div class="row"><div><h3>${url ? html`<a class="link" href="${url}" target="_blank" rel="noreferrer">${r.title || r.name}</a>` : r.title || r.name}</h3><small>${r.summary || r.description || ''}</small></div><span class="muted">${r.project || ''}</span><span class="muted">${sentence(String(r.proposalOutcome || r.status || '').replace(/-/g, ' '))}</span></div>`; }))}</section>` : '');
  const pick = (rows) => rows.filter((r) => found(r.title, r.name, r.project, r.summary));
  const parts = [block('Proposed loops', 'None starts without your approval', pick(m.proposed)), block('Research', '', pick(m.research)), block('Ideas', '', pick(m.ideas)), block('Alternatives', '', pick(m.competitors))].filter(Boolean);
  return html`${head('Library', 'Loops you could start next, and what was read along the way.')}${parts.length ? parts : nothing(empty('The library is empty', 'Proposed loops and research come from the private workspace named in the configuration.'))}`;
}
const SOURCES = { 'git-workspace': 'Git repositories', 'readme-tracker': 'Roadmap tracker', 'loop-run': 'Loop records', 'vibe-trackers': 'Loop pages' };
const sourceName = (s) => { const id = String(s.id || ''), who = Object.keys(PROVIDERS).find((p) => id.includes(p)); return s.kind === 'native-observer' && who ? `${PROVIDERS[who]} sessions` : SOURCES[s.kind] || sentence((id || s.kind).replace(/[-_:]/g, ' ')); };
function sourcesView(m, now) {
  const bad = m.sources.filter((s) => !s.ok), rows = (all) => list('sources', ['State', 'Source', 'What it said'], all.filter((s) => found(s.kind, s.location, s.message)).map((s) => html`<div class="row"><div>${s.ok ? badge('passed', 'Read') : badge(s.status === 'degraded' ? 'waiting' : 'failed', { degraded: 'Partly read', missing: 'Not found', unavailable: 'Not available' }[s.status] || sentence(s.status))}</div><div><h3>${sourceName(s)}</h3><small class="clip" title="${s.location}">${s.location}</small></div><small>${s.message || (s.ok ? 'Nothing to report' : 'No reason given')}</small></div>`));
  return html`${head(bad.length ? `${bad.length} of ${plural(m.sources.length, 'source')} not fully read` : 'Every source was read', `Chief reads these and writes to none of them. Last read ${ago(m.collected, now).toLowerCase()}.`)}${bad.length ? html`<section>${title('Needs a look')}${rows(bad)}</section>` : ''}<section>${bad.length ? title('Read in full') : ''}${rows(m.sources.filter((s) => s.ok))}</section>`;
}

const VIEWS = [['loops', 'Loops', loopsView, (m) => m.loops.filter((l) => l.group !== 'ended').length], ['decisions', 'Decisions', decisionsView, (m) => m.decisions.length], ['sessions', 'Sessions', sessionsView, (m) => m.sessions.length], ['projects', 'Projects', projectsView, (m) => m.projects.length], ['shots', 'Before and after', shotsView, (m) => m.shots.length], null,
  ['history', 'History', historyView, (m) => m.loops.filter((l) => l.group === 'ended').length], ['library', 'Library', libraryView, (m) => m.proposed.length + m.research.length], ['sources', 'Sources', sourcesView, (m) => m.sources.length]];
const INSIDE = { loop: ['loops', loopView], project: ['projects', projectView] };

/* Drawing. Focus, open lists and dividers outlive a refresh, which can come at any moment. */
function draw(moved) {
  const parts = route(), now = Date.now(), m = page.model, [at, view] = INSIDE[parts[0]] || [parts[0], null], chosen = VIEWS.find((v) => v?.[0] === at) || VIEWS[0], content = $('#content');
  $('#nav').innerHTML = VIEWS.map((v) => (v ? html`<a href="${to(v[0])}" ${v === chosen ? html`aria-current="page"` : ''}>${v[1]}${m && v[3](m) ? html`<b class="${v[0] === 'decisions' ? 'hot' : ''}">${v[3](m)}</b>` : ''}</a>` : html`<hr>`).markup).join('');
  $('#link').innerHTML = html`<i class="link-dot ${page.live && m ? '' : 'off'}"></i>${!m ? 'Not connected' : page.live ? `Read ${ago(m.collected, now).toLowerCase()}` : 'Reconnecting'}`.markup;
  if (!m) {
    content.innerHTML = (page.error ? html`${head('Chief is not answering', '')}${empty('The observer is not running', html`Start it from the chief folder with <code>npm run chiefd</code>. This page connects by itself.`)}` : html`<div aria-label="Loading" role="status">${head('Reading your workspace', '')}${Array(6).fill(html`<div class="ghost"></div>`)}</div>`).markup;
    return;
  }
  const old = m.collected !== null && now - m.collected > 10 * 60e3;
  page.notice = at === 'sources' ? '' : old ? html`<p class="notice">${badge('quiet', 'Out of date')}<span>Everything here was read ${ago(m.collected, now)}, on ${when(m.collected)}.</span></p>` : '';
  const next = (view || chosen[2])(m, now, parts).markup;
  document.title = `${m.decisions.length ? `(${m.decisions.length}) ` : ''}${chosen[1]} · Chief`;
  if (next === page.drawn && !moved) return;
  page.drawn = next;
  const focus = document.activeElement?.id, open = moved ? null : new Map([...content.querySelectorAll('details[id]')].map((d) => [d.id, d.open])), slid = moved ? [] : [...content.querySelectorAll('.frame input')].map((i) => i.value), side = content.querySelector('.side')?.scrollTop;
  content.innerHTML = next;
  content.querySelectorAll('details[id]').forEach((d) => { if (open?.has(d.id)) d.open = open.get(d.id); });
  content.querySelectorAll('.frame input').forEach((input, i) => { if (slid[i]) { input.value = slid[i]; input.parentElement.style.setProperty('--at', `${slid[i]}%`); } });
  if (!moved && side) content.querySelector('.side').scrollTop = side;
  if (focus && focus !== 'search') document.getElementById(focus)?.focus({ preventScroll: true });
}

async function load() {
  for (const url of ['api/v1/snapshot', 'snapshot.json']) {
    try {
      const answer = await fetch(url, { cache: 'no-store' });
      if (answer.ok) { page.snapshot = await answer.json(); page.error = ''; page.model = build(page.snapshot); return draw(); }
    } catch { /* the next address, then the message */ }
  }
  page.error = 'unavailable'; draw();
}
function listen() {
  if (!window.EventSource || !location.protocol.startsWith('http')) return;
  const events = new EventSource('api/v1/events');
  events.addEventListener('snapshot.updated', load);
  events.onopen = () => { page.live = true; draw(); };
  events.onerror = () => { page.live = events.readyState !== EventSource.CONNECTING; if (events.readyState === EventSource.CLOSED) setTimeout(load, 15e3); draw(); };
}
const theme = (name) => { document.documentElement.dataset.theme = name; $('#theme').textContent = name === 'dark' ? 'Use light theme' : 'Use dark theme'; };
const dark = matchMedia('(prefers-color-scheme: dark)'), kept = () => { try { return localStorage.getItem('theme'); } catch { return null; } };
theme(kept() || (dark.matches ? 'dark' : 'light'));
dark.addEventListener('change', () => { if (!kept()) theme(dark.matches ? 'dark' : 'light'); });
$('#theme').addEventListener('click', () => { const next = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark'; theme(next); try { localStorage.setItem('theme', next); } catch { /* only this visit then */ } });

$('#search').addEventListener('input', (event) => { page.query = event.target.value.trim().toLowerCase(); if (INSIDE[route()[0]]) location.hash = to('loops'); else draw(); });
addEventListener('hashchange', () => { draw(true); scrollTo(0, 0); if (document.activeElement?.id !== 'search') $('#content').focus({ preventScroll: true }); });
$('#content').addEventListener('click', (event) => {
  const range = event.target.closest('[data-range]'), stage = event.target.closest('[data-stage]');
  if (range) page.range = Number(range.dataset.range);
  if (stage) page.pick[route()[1]] = stage.dataset.stage;
  if (range || stage) draw();
});
$('#content').addEventListener('input', (event) => { if (event.target.type === 'range') event.target.parentElement.style.setProperty('--at', `${event.target.value}%`); });
$('#content').addEventListener('error', (event) => { if (event.target.tagName === 'IMG') event.target.closest('.frame').classList.add('missing'); }, true);
addEventListener('keydown', (event) => {
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  const typing = event.target.matches('input[type="search"]');
  if (event.key === 'Escape') { if (typing) { event.target.value = ''; page.query = ''; event.target.blur(); draw(); } else if (INSIDE[route()[0]]) location.hash = to(INSIDE[route()[0]][0]); }
  if (typing) return;
  if (event.key === '/') { event.preventDefault(); $('#search').focus(); }
  if (event.key === 'j' || event.key === 'k') {
    const rows = [...document.querySelectorAll('[data-row]')].filter((r) => r.offsetParent), i = rows.indexOf(document.activeElement);
    rows[event.key === 'j' ? Math.min(i + 1, rows.length - 1) : Math.max(i - 1, 0)]?.focus();
  }
});

/* One tooltip for the page: on a hover, and on focus for whoever has no pointer. */
const tip = $('#tip');
const show = (event) => {
  const on = event.target.closest?.('[data-tip]') || (event.type === 'focusin' ? event.target.querySelector?.('[data-tip]') : null);
  tip.hidden = !on?.dataset.tip;
  if (tip.hidden) return;
  tip.textContent = on.dataset.tip;
  const box = on.getBoundingClientRect(), size = tip.getBoundingClientRect(), above = box.top - size.height - 8;
  tip.style.left = `${Math.max(8, Math.min(innerWidth - size.width - 8, box.left + box.width / 2 - size.width / 2))}px`;
  tip.style.top = `${above < 8 ? box.bottom + 8 : above}px`;
};
addEventListener('pointerover', show); addEventListener('focusin', (event) => { if (event.target.matches(':focus-visible')) show(event); }); addEventListener('scroll', () => { tip.hidden = true; }, true);

draw(); load(); listen(); setInterval(() => page.snapshot && (page.model = build(page.snapshot), draw()), 30e3);
