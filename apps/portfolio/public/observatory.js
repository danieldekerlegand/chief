import { example } from './example.js';
import { build, changes, findings, stage, reached, STAGES, digest, readable, seenKey, time, GROUPS, PROVIDERS, VERDICTS } from './model.js';
import { ago, axis, badge, chart, climb, DAY, empty, hit, html, icon, judged, link, marks, MEANS, meter, plural, proofs, redraw, sentence, short, shot, span, tally, ticks, timeline, when, WORDS } from './parts.js';

// The desktop app serves this page itself, and listens for `chief:model` to keep its menu.
const API = window.CHIEF_API || '';
const $ = (selector) => document.querySelector(selector);
const page = { before: null, notice: '', snapshot: null, model: null, error: '', live: true, query: '', at: '', range: 1, pick: {} };
const to = (...parts) => `#/${parts.map(encodeURIComponent).join('/')}`;
const route = () => location.hash.replace(/^#\/?/, '').split('/').map((part) => { try { return decodeURIComponent(part); } catch { return part; } });
const stale = (m, now) => m.collected !== null && now - m.collected > 10 * 60e3;
const stagesOf = (loop) => loop.lanes.flatMap((lane) => lane.stages);
const judgedKey = html`<span><i class="pt hit"></i>Met its bar</span><span><i class="pt"></i>Fell short</span><span><i class="pt bad"></i>Had a blocker</span><span><i class="need"></i>Score it needs</span>`;
const key = html`<div class="legend"><b>Rounds</b>${judgedKey}<span><i class="span"></i>Session open</span><span><i class="heard"></i>Last heard</span><span><i class="wake"></i>Next wakeup</span></div>`;
const colours = (stages, name) => html`<div class="legend">${name ? html`<b>${name}</b>` : ''}${tally(stages).map(([status]) => html`<span class="is-${status}"><i class="swatch"></i>${WORDS[status]}</span>`)}</div>`;
const head = (title, text, crumb, after) => html`<header class="head">${crumb ? html`<span class="crumb">${crumb}</span>` : ''}<h1>${title}</h1>${text || after ? html`<p>${text}${after}</p>` : ''}</header>${page.notice}`;
const title = (text, note, end) => html`<div class="title"><h2>${text}</h2>${note?.markup ? note : note ? html`<span class="num">${note}</span>` : ''}${end ? html`<div class="end">${end}</div>` : ''}</div>`;
const PHASES = { critic: 'Being judged', judging: 'Being judged', build: 'Being built', building: 'Being built', fix: 'Being fixed' };
const doing = (phase) => PHASES[phase] || sentence(phase);
const tool = (name) => PROVIDERS[name] || sentence(name);
// Text for a shell that somebody else wrote is quoted, and a line break in it would end the command.
const quote = (text) => `'${String(text).replace(/[\x00-\x1f]/g, ' ').replace(/'/g, "'\\''")}'`;
const RESUME = { claude: 'claude --resume', codex: 'codex resume', opencode: 'opencode --session' };
const plain = (message) => html`It has a value the roadmap format does not allow.<small>${message.replace(/^invalid: */, '').replace(/items\[(\d+)\]\.(\w+)/, (_, n, field) => `Item ${Number(n) + 1} in the file, ${field}`)}</small>`;
const list = (kind, heads, rows) => html`<div class="panel list ${kind}"><header>${heads.map((h) => html`<span>${h}</span>`)}</header>${rows}</div>`;

/* Every screen, by the first word of its address */
const show = {};

/* Loops */
function table(loops, now) {
  const scale = axis(now, page.range * DAY), groups = GROUPS.map(([id, name]) => [id, name, loops.filter((l) => l.group === id)]).filter(([, , all]) => all.length);
  const rows = (all) => all.map((loop) => {
    const stage = stagesOf(loop).find((s) => s.id === loop.stage), step = loop.step || loop.phase;
    const turn = loop.round ? `Round ${loop.round}${loop.cap ? ` of ${loop.cap}` : ''}` : '', scored = (loop.at || stage)?.rounds.filter((r) => r.score !== null) || [], over = loop.group === 'ended';
    const live = loop.status === 'running' && loop.round > (scored.at(-1)?.number ?? Infinity) ? `Round ${loop.round}: ${(doing(loop.phase) || 'under way').toLowerCase()}` : '';
    return html`<a class="loop" href="${to('loop', loop.id)}" data-row>
      <div class="clip"><h3 class="clip" title="${loop.title}">${loop.title}</h3><small class="clip">${loop.decisions.length ? html`<span class="also is-waiting">${plural(loop.decisions.length, 'question')} for you</span> · ` : ''}${[loop.project || 'No project', ...(loop.decisions.length ? [] : [tool(loop.harness), loop.machine])].filter(Boolean).join(' · ')}</small></div>
      ${loop.part ? meter(loop.progress, loop.part.stages, `in ${loop.part.title}`, `\n${loop.part.title}, one phase of the ${loop.project} roadmap`) : meter(loop.progress, stagesOf(loop), loop.unit, loop.scope === 'roadmap' ? `\nThe whole ${loop.project} roadmap` : '')}
      <div><span class="two" title="${step}">${step && !over ? sentence(step) : over && loop.summary ? loop.summary : html`<span class="faint">No stage given</span>`}</span><small class="${loop.status === 'paused' ? 'two' : 'clip'}">${over ? '' : scored.length ? marks(scored, scored.at(-1).bar, live) : [loop.step && stage && loop.phase ? doing(loop.phase) : '', turn].filter(Boolean).join(' · ') || (loop.status === 'paused' ? loop.summary : '')}</small></div>
      ${timeline(loop, scale)}
      <span class="num muted" data-tip="Last heard from ${when(loop.updated)}">${short(loop.updated, now)}</span></a>`;
  });
  return html`<div class="panel loops"><header><span>Loop</span><span>Progress</span><span>Working on</span>${ticks(scale)}<span>Heard</span></header>
    ${groups.map(([id, name, all]) => (id === 'ended' && loops.length > all.length
      ? html`<details class="more group-ended" id="ended"><summary>${plural(all.length, 'finished loop')}</summary>${rows(all.slice(0, 12))}${all.length > 12 ? html`<a class="group" href="${to('history')}">All ${all.length} in history</a>` : ''}</details>`
      : html`<div class="group">${badge(id, name)}<b class="num">${all.length}</b></div>${rows(all)}`))}</div>
    `;
}
const ask = (d, now) => html`<a class="panel ask" href="${to('decision', d.id)}">
  <h3>${d.title}</h3>${d.question ? html`<p>${d.question}</p>` : ''}<footer><span class="clip">${d.project} · ${d.options.length ? plural(d.options.length, 'option') : d.kind === 'review' ? 'Review' : 'Open question'}</span><span class="num">${d.at === null ? '' : ago(d.at, now)}</span></footer></a>`;
/* What happened, by day */
const LOOKS = { true: ['passed', 'Met its bar'], false: ['idle', 'Fell short'], null: ['unknown', 'Not scored'] };
function feed(all, now, whole) {
  const day = (at) => { const start = (t) => new Date(t).setHours(0, 0, 0, 0), back = Math.round((start(now) - start(at)) / DAY); return back === 0 ? 'Today' : back === 1 ? 'Yesterday' : new Date(at).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long' }); };
  const row = (e) => {
    const r = e.round, [state, words] = !r ? [e.kind, WORDS[e.kind]] : r.blockers ? ['blocked', plural(r.blockers, 'blocker')] : LOOKS[hit(r)];
    return html`<a class="row" href="${e.loop ? to('loop', e.loop.id, e.stage) : to('project', e.project, e.stage)}" data-row><time class="num" title="${when(e.at)}">${new Date(e.at).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</time>${badge(state, words)}
      <div class="clip"><h3 class="two" style="white-space:normal">${e.title}</h3><small class="clip">${[e.project, r ? '' : e.loop?.title !== e.title && e.kind === 'done' ? 'Closed without a round' : 'Loop ended', e.loop && e.loop.title !== e.title ? e.loop.title : ''].filter(Boolean).join(' · ')}</small></div>
      <div>${r ? html`<span class="num">Round ${r.number}${r.score !== null ? html` scored <b>${r.score}</b>${r.bar ? html`<span class="faint">, needed ${r.bar}</span>` : ''}` : ''}</span><small class="two">${r.summary}</small>` : html`<small class="two">${e.loop?.group === 'ended' ? e.loop.summary : ''}</small>`}</div></a>`;
  };
  const shown = all.map((e) => ({ e, name: day(e.at) }));
  return html`<div class="panel list feed">${shown.map(({ e, name }, i) => html`${name !== shown[i - 1]?.name ? html`<div class="group"><strong role="heading" aria-level="2">${name}</strong>${whole ? html`<b class="num">${plural(shown.filter((one) => one.name === name).length, 'event')}</b>` : ''}</div>` : ''}${row(e)}`)}</div>`;
}
const tilde = (path) => String(path).replace(/(^|\s)\/(?:Users|home)\/[^/\s]+/g, '$1~');
/* Nothing has ever run here: the way to a first loop, with what is done ticked off as Chief sees it */
function start(m, now) {
  const ready = m.projects.find((p) => p.id === m.read[0]), repo = ready || m.projects[0], place = repo ? tilde(repo.path) : '', root = m.root ? tilde(m.root) : 'your workspace';
  const run = (id, words, copy = words) => html`<div class="run"><code>${words}</code><button type="button" id="${id}" data-copy="${copy}">Copy</button></div>`;
  const at = ready ? 2 : repo ? 1 : 0, just = (i) => at > i && page.first <= i;
  page.first ??= at;
  const steps = [
    ['A repository', repo ? html`<b>${repo.name}</b>${m.projects.length > 1 ? `, the latest of ${m.projects.length}` : ''} in ${root}${just(0) ? ', found just now' : ''}` : html`Clone one into ${root}, or create one there.${run('run-0', `git init ${root}/my-project`)}${/[/](chief-observatory|Chief Observatory)[/]portfolio[.]json$/.test(m.config) ? html`<p>Already have some in another folder? This has Chief follow it.</p>${run('run-3', 'chief track follow ~/your-folder')}` : ''}`, 'Chief finds it by itself'],
    ['A roadmap', ready ? (just(1) ? 'Added just now' : 'Added') : html`What to build, in order, and how each piece is judged. One command adds it.${run('run-1', repo && /^[\w~./-]+$/.test(place) ? `cd ${place} && chief track init` : 'chief track init', repo ? `cd ${quote(repo.path)} && chief track init` : 'chief track init')}`, 'What to build, in order. One command adds it.'],
    ['Your first loop', html`Claude Code fills the roadmap with you, then works through it by itself. Open it in ${repo ? html`<b>${place}</b>` : 'the repository'} and type this.${run('run-2', ready?.items.length ? '/loop Follow .github/roadmap/LOOP.md' : '/loop Plan the roadmap with me, then follow .github/roadmap/LOOP.md')}`, 'Claude Code works through the roadmap by itself.']];
  return html`${head('Start your first loop', 'This page only reads, and follows along as you go.', '', m.gaps.length ? html` <a class="unread" href="${to('sources')}">${icon('waiting')}${m.gaps.length === 1 ? m.gaps[0].title : plural(m.gaps.length, 'tool')} could not be read. See why →</a>` : '')}
    <section class="panel path"><ol>${steps.map(([name, what, later], i) => html`<li class="${i < at ? 'did' : i === at ? 'now' : 'later'}"><i>${i < at ? icon('passed') : i + 1}</i><div><h3>${name}</h3><div class="what">${i > at ? later : what}</div></div></li>`)}</ol>
      <footer><span class="listen"><i></i>${at === 2 ? 'Listening for your first loop' : at ? html`Watching ${repo.name} for a roadmap` : `Watching ${root} for a repository`}</span>${at === 2 ? html`<span>Only want a check that repeats? Type <code>/loop 30m check the build</code> in Claude Code.</span>` : ''}</footer></section>
    <section>${title('What it will look like', '', html`<span class="tag">Example</span>`)}<div class="example" inert aria-hidden="true">${table(build(example(now, repo?.name), now).loops, now)}</div>
      <p class="caption">Each item is worked on in rounds, and a fresh judge scores every round. The checkout got a 7, then an 8. It is done when it reaches 9.</p>
      <div class="legend"><span><i class="pt hit"></i>Reached its score</span><span><i class="pt"></i>Fell short</span><span><i class="need"></i>The score to reach</span><span><i class="heard"></i>Last heard from</span><span><i class="wake"></i>When it wakes next</span></div></section>
    <section>${title('Where Chief looks', '', html`<a href="${to('sources')}">All ${m.sources.length} sources →</a>`)}<div class="panel watched">${m.sources.map((s) => html`<div>${badge(bare(s, m) ? 'todo' : s.ok ? 'passed' : s.status === 'unavailable' ? 'todo' : 'failed', s.name)}<small>${bare(s, m) ? 'No repositories yet' : s.id === 'workspace' || s.id === 'observer-git' ? plural(m.projects.length, 'repository', 'repositories') : s.ok ? 'Read' : s.status === 'unavailable' ? 'Nothing yet' : 'Could not be read'}</small></div>`)}</div></section>`;
}
show.loops = (m, now) => {
  // One tool that cannot be read hides only its own sessions. A workspace or a roadmap may hide everything.
  if (!m.loops.length && m.gaps.every((g) => g.kind === 'native-observer') && !m.decisions.length && !m.happened.length) { page.began = true; return start(m, now); }
  const running = m.loops.filter((l) => l.status === 'running' && l.group !== 'quiet').length, quiet = m.loops.filter((l) => l.group === 'quiet').length, waits = m.decisions.length, unread = m.gaps.length;
  const today = m.happened.filter((e) => e.round && now - e.at < DAY);
  const says = !m.loops.length && m.gaps.length ? 'No loops could be read' : `${running ? `${plural(running, 'loop')} ${stale(m, now) ? 'were running' : 'running'}` : stale(m, now) ? 'Nothing was running' : 'Nothing is running'}${waits ? `, ${plural(waits, 'decision')} waiting on you` : running ? ', nothing waiting on you' : ''}`;
  const soon = !stale(m, now) && m.loops.filter((l) => l.next !== null && !l.overdue).sort((a, b) => a.next - b.next)[0];
  return html`${head(says, [quiet ? `${plural(quiet, 'loop')} went quiet more than a day ago.` : '', soon ? `Next to wake: ${soon.title}, in ${span(Math.max(0, soon.next - now))}.` : '', today.length ? `In the last 24 hours ${plural(today.length, 'round')} ran${today.some((e) => hit(e.round)) ? `, and ${today.filter((e) => hit(e.round)).length} met the bar` : ''}.` : ''].filter(Boolean).join(' '), '', unread && !m.failed ? html` <a class="unread" href="${to('sources')}">${icon('waiting')}${unread === 1 ? m.gaps[0].title : plural(unread, 'source')} not fully read</a>` : '')}
    ${waits ? html`<section>${title('Waiting on you', '', waits > 3 ? html`<a href="${to('decisions')}">All ${waits} decisions</a>` : '')}<div class="asks">${m.decisions.slice(0, 3).map((d) => ask(d, now))}</div></section>` : ''}
    <section>${title('Loops', '', html`<details class="key" id="key"><summary>Key</summary><div class="panel keys">${colours(m.loops.flatMap(stagesOf), 'Progress')}${key}</div></details><div class="toggle" role="group" aria-label="Time shown">${[[1, '24 hours'], [7, '7 days']].map(([days, name]) => html`<button type="button" id="range-${days}" data-range="${days}" aria-pressed="${String(page.range === days)}">${name}</button>`)}</div>`)}
      ${m.loops.length ? table(m.loops, now) : m.gaps.length ? empty('No loops to show', 'Some may be missing. Sources says what could not be read, and why.') : empty('No loops yet', 'A loop appears here once a repository has a roadmap tracker, or a session sets itself a timer.')}</section>
    ${m.happened.length ? html`<section>${title('Lately', '', html`<a href="${to('history')}">All activity</a>`)}${feed(m.happened.slice(0, 6), now)}</section>` : ''}`;
};

/* One loop */
function laneBlock(lane, chosen, items, wide) {
  const live = lane.stages.some((s) => !['passed', 'capped', 'skipped', 'todo', 'paused'].includes(s.status)) || lane.stages.includes(chosen);
  const top = html`<header><h3>${lane.title}</h3>${lane.status ? badge(lane.status) : ''}<span class="end num">${lane.progress.done} of ${lane.progress.total}</span></header>`;
  if (!items && lane.stages.length <= 12) return html`<div class="lane">${top}<div class="track" style="--n:${Math.max(wide, 5)}">${lane.stages.map((stage) => html`<button type="button" class="cell is-${stage.status}" id="s-${stage.key}" data-stage="${stage.key}" aria-pressed="${String(chosen === stage)}" data-tip="${stage.title}\n${WORDS[stage.status]}">
    <b>${icon(stage.status)}<span class="clip">${stage.id}</span></b><span class="name">${stage.title}</span><small class="clip">${stage.status === 'running' && stage.current ? `Round ${stage.current}${stage.cap ? `/${stage.cap}` : ''}` : stage.rounds.length || stage.seen ? plural(stage.rounds.length || stage.seen, 'round') : WORDS[stage.status]}</small></button>`)}</div></div>`;
  return html`<div class="lane">${top}<div class="steps">${lane.stages.map((s) => html`<i class="is-${s.status}"></i>`)}</div>
    <details class="more items" id="lane-${lane.id}" ${live ? html`open` : ''}><summary>${plural(lane.stages.length, 'item')}</summary>${lane.stages.map((stage) => html`<button type="button" class="item" id="s-${stage.key}" data-stage="${stage.key}" aria-pressed="${String(chosen === stage)}">${badge(stage.status)}<span class="title-text">${stage.title}</span>${stage.found?.length ? html`<span class="tag">From the market</span>` : ''}${stage.rounds.length ? marks(stage.rounds) : ''}</button>`)}</details></div>`;
}
function stagePanel(stage, now, unit, asked = false) {
  if (!stage) return '';
  return html`<aside tabindex="-1" class="panel side ${asked ? 'flush' : ''}" aria-label="Chosen ${unit === 'items' ? 'item' : 'stage'}">${asked ? html`<h2>How it scored</h2>` : html`${stage.place ? html`<small class="faint">${stage.place}</small>` : ''}<h2>${unit === 'items' ? '' : html`<span class="faint">${stage.id}</span> `}${stage.title}</h2><div class="now">${badge(stage.status)}${stage.question ? html`<a class="tool" href="${to('decision', stage.question)}">Go to the question</a>` : ''}</div>`}
    ${stage.result && !asked ? html`<p>${stage.result}</p>` : ''}${stage.found?.length ? html`<div class="because"><h3>Here because of this finding</h3>${stage.found.map((w) => html`<div><a class="link" href="${to('finding', w.id)}">${w.ask || w.title}</a><small>${w.why}</small></div>`)}</div>` : ''}${chart(stage)}
    ${stage.rounds.length ? html`<ol class="rounds">${[...stage.rounds].reverse().map((r) => html`<li><b class="num">${r.number}</b><span>${judged(r)}</span><time title="${when(r.at)}">${r.at === null ? '' : ago(r.at, now)}</time>${r.summary ? html`<p>${r.summary}</p>` : ''}</li>`)}</ol>`
      : ['blocked', 'waiting'].includes(stage.status) && !stage.seen ? '' : html`<p class="faint">${stage.seen ? `${plural(stage.seen, 'round')} counted, but not written up one by one.` : ['todo', 'queued'].includes(stage.status) ? 'No rounds yet.' : 'No rounds were recorded.'}</p>`}</aside>`;
}
function gantt(loop, now) {
  const rows = stagesOf(loop).map((s) => ({ ...s, rounds: s.rounds.filter((r) => r.at !== null) })).filter((s) => s.rounds.length);
  if (rows.length < 2) return '';
  const from = Math.min(...rows.flatMap((s) => s.rounds.map((r) => r.from ?? r.at))), scale = axis(now, Math.max(now - from, 3600e3) * 1.04);
  return html`<section class="late">${title('Timeline', html`<div class="legend">${judgedKey}</div>`)}<div class="panel gantt"><div class="row axisrow"><span></span>${ticks(scale, 8)}</div>
    ${rows.slice(-14).map((s) => html`<div class="row is-${s.status}"><span class="two" title="${s.title}">${s.title}</span><div class="time"><i class="now" style="left:${scale.at(now)}%"></i><i class="span" style="left:${scale.at(s.rounds[0].from ?? s.rounds[0].at)}%;right:${100 - scale.at(s.status === 'running' ? now : s.rounds.at(-1).at)}%"></i>
      ${climb(s.rounds, scale)}</div></div>`)}</div></section>`;
}
const call = (d) => html`<div class="panel call"><h3><span class="is-waiting also">${icon('waiting')}</span>${d.title}</h3>${d.question ? html`<p>${d.question}</p>` : ''}<p><a class="link" href="${to('decision', d.id)}">${d.options.length ? `See the ${d.options.length} options, and where to answer` : 'See where to answer'}</a></p></div>`;
show.loop = (m, now, [, id, wanted]) => {
  const loop = m.loops.find((l) => l.id === id), back = html`<a href="${to('loops')}">Loops</a>`;
  if (!loop) return html`${head('This loop is no longer reported', 'It may have been renamed, or its source removed.', back)}`;
  const stages = stagesOf(loop); for (const lane of loop.lanes) for (const s of lane.stages) s.key = `${lane.id}.${s.id}`;
  const chosen = stages.find((s) => s.key === page.pick[id]) || stages.find((s) => s.id === wanted) || stages.find((s) => s.id === loop.stage) || stages.findLast((s) => s.rounds.length) || stages[0];
  const last = loop.rounds.filter((r) => r.score !== null).at(-1), lanesOf = loop.lanes.length, wide = Math.max(...loop.lanes.map((lane) => lane.stages.length)), sessions = [...loop.sessions, ...m.sessions.filter((one) => one.likely === loop.id)], url = link(loop.url);
  const facts = [[{ roadmap: 'Roadmap done', phase: 'This phase' }[loop.scope] || 'Progress', loop.progress ? `${loop.progress.percent}%` : 'Not reported', loop.progress?.total ? `${loop.progress.done} of ${loop.progress.total} ${loop.scope === 'roadmap' ? 'items in the repository' : loop.part ? `in ${loop.part.title}` : loop.unit}` : loop.progress?.label],
    ['Round', loop.round ? `${loop.round}${loop.cap ? ` of ${loop.cap}` : ''}` : 'Not reported', doing(loop.phase) || (loop.step ? loop.step : '')],
    ['Last score', last ? last.score : loop.group === 'ended' || loop.rounds.length || !lanesOf ? 'Not scored' : 'None yet', last ? [last.bar ? `Its bar is ${last.bar}` : '', last.at === null ? '' : ago(last.at, now)].filter(Boolean).join(' · ') : ''],
    ['Last heard', loop.updated === null ? 'Unknown' : ago(loop.updated, now), loop.group === 'quiet' ? 'It still says it is running' : loop.updated === null ? '' : when(loop.updated)],
    loop.next !== null ? [loop.overdue ? 'Was due' : 'Next wakeup', loop.overdue ? ago(loop.next, now) : `In ${span(loop.next - now)}`, when(loop.next)] : loop.active !== null ? ['Time at work', span(loop.active * 1000), 'About, without pauses'] : loop.kind === 'run' ? ['Time at work', 'Unknown', 'The loop does not measure it'] : null].filter(Boolean);
  const lanes = loop.lanes.map((lane) => laneBlock(lane, chosen, loop.unit === 'items', wide));
  return html`${head(loop.title, loop.summary, html`${back} / ${loop.project ? html`<a href="${to('project', loop.project)}">${loop.project}</a>` : 'No project'}`)}
    <p class="under">${badge(loop.group === 'ended' ? loop.status : loop.group)}${loop.decisions.length ? badge('needs') : ''}<span class="muted">${[tool(loop.harness), loop.machine].filter(Boolean).join(' on ')}</span>${url ? html`<a class="link" href="${url}" target="_blank" rel="noreferrer">Open its page</a>` : ''}</p>
    <dl class="panel facts">${facts.map(([name, value, note]) => html`<div><dt>${name}</dt><dd class="num clip">${value}</dd><small class="clip" title="${note || ''}">${note || ' '}</small></div>`)}</dl>
    ${loop.decisions.map(call)}
    ${lanes.length ? html`<div class="split"><div><section>${title(loop.unit === 'items' ? 'Roadmap' : 'Stages')}<div class="panel">${colours(stages)}${lanes}</div></section></div>${stagePanel(chosen, now, loop.unit)}</div>${gantt(loop, now)}` : html`<div class="panel empty"><strong>That is all it reports</strong>${loop.kind === 'session' ? 'This is a session with a timer or a goal, not a tracked loop.' : loop.round ? 'It gives the number of its round, but no stages and no scores.' : 'It names no stages and no rounds.'}${loop.group === 'ended' ? '' : html` <code>chief track init</code> in its repository starts a roadmap, which would fill this page.`}</div>`}
    ${loop.shots.length ? html`<section>${title('Before and after', plural(loop.shots.length, 'shot'))}<div class="shots">${[...loop.shots].sort((a, b) => (b.at ?? 0) - (a.at ?? 0)).slice(0, 6).map((s) => shot(s, now, ''))}</div></section>` : ''}
    ${loop.proof?.length ? html`<section>${title('Evidence', plural(loop.proof.length, 'piece'))}${proofs([...loop.proof].sort((a, b) => (b.at ?? 0) - (a.at ?? 0)), now)}</section>` : ''}
    ${sessions.length ? html`<section>${title('Sessions', '')}${sessionList(sessions, now, m.loops)}</section>` : ''}
    ${loop.source ? html`<p class="faint" style="font-size:12.5px;overflow-wrap:anywhere;margin-top:20px">Read from ${loop.source}</p>` : ''}`;
};

/* The rest */
show.decisions = (m, now) => {
  const all = m.decisions;
  return html`${head(m.decisions.length ? `${plural(m.decisions.length, 'decision')} waiting on you` : 'Nothing is waiting on you', 'Oldest first. Each one says where to answer. Chief shows a question and never answers it.')}
    ${all.length ? html`<div class="stack">${all.map((d) => { const loop = m.loops.find((l) => l.id === d.loop); return html`<article class="panel ask"><h3 style="font-size:15px"><a class="cover" href="${to('decision', d.id)}" data-row>${d.title}</a></h3>${d.question ? html`<p style="-webkit-line-clamp:6;max-width:86ch">${d.question}</p>` : ''}
      ${d.options.length ? html`<ul class="options">${d.options.map((o) => html`<li><b>${o.label}</b><span>${o.description}</span></li>`)}</ul>` : ''}
      <footer><span>${d.project}${loop ? html` · <a class="link" href="${to('loop', loop.id, d.stage || '')}">${loop.title}</a>` : ''}${d.kind === 'review' && d.evidence?.rounds.length ? html` · ${marks(d.evidence.rounds, d.evidence.rounds.at(-1).bar)}` : ''}</span><span>${d.at === null ? 'No date given' : `Asked ${ago(d.at, now)}`}&nbsp;<span aria-hidden="true">›</span></span></footer></article>`; })}</div>` : empty('All clear', 'Questions from every loop collect here as they are asked.')}`;
};
show.decision = (m, now, [, id]) => {
  const d = m.decisions.find((one) => one.id === id), back = html`<a href="${to('decisions')}">Decisions</a>`, loop = d && m.loops.find((l) => l.id === d.loop), stage = d?.evidence;
  if (!d) return html`${head('This question is no longer open', 'It was answered, or its source removed.', back)}`;
  const where = loop ? html`<a class="link" href="${to('loop', loop.id, d.stage || '')}">${loop.title}</a>` : html`<a class="link" href="${to('project', d.project, d.stage || '')}">the ${d.project} roadmap</a>`;
  const near = loop ? [...loop.sessions, ...m.sessions.filter((one) => one.likely === loop.id)] : [], sessions = [...near.filter((one) => one.stage && one.stage === d.stage), ...near.filter((one) => !one.stage)].slice(0, 2);
  const after = d.path ? [] : loop?.lanes.filter((lane) => lane.stages.some((one) => one.id === d.stage)).flatMap((lane) => lane.stages.slice(lane.stages.findIndex((one) => one.id === d.stage) + 1)).filter((one) => one.status === 'todo') || [];
  const track = (words) => `cd ${quote(d.path)} && chief track set ${quote(d.stage)} ${words}`;
  const ways = [...sessions.map((one) => ({ name: one.title, note: [tool(one.provider), one.likely ? 'probably this loop’s session' : WORDS[one.status].toLowerCase()].join(', '), copy: RESUME[one.provider] && /^[\w-]+$/.test(one.external) ? `${one.path ? `cd ${quote(one.path)} && ` : ''}${RESUME[one.provider]} ${one.external}` : '' })),
    ...(d.path ? d.kind === 'review' ? [{ name: 'Accept it', note: 'in its roadmap', copy: track('done') }, { name: 'Ask for another round', note: 'in its roadmap', copy: track('in-progress') }] : [{ name: 'Answer in its roadmap', note: 'put your answer in the note', copy: track('todo --note "…"') }] : [])];
  return html`${head(d.title, '', html`${back} / <a href="${to('project', d.project)}">${d.project}</a>`)}<p class="under">${badge('needs')}<span class="muted">From ${where}${d.at === null ? '' : `, asked ${ago(d.at, now)}`}</span></p>
    <div class="split"><div><section class="panel call"><h3 class="ask-text">${d.question || d.title}</h3>${d.options.length ? html`<ul class="options">${d.options.map((o) => html`<li><b>${o.label}</b><span>${o.description}</span></li>`)}</ul>` : ''}
      ${after.length ? html`<p class="muted">Until you answer, ${after.map((one) => `“${one.title}”`).join(', ')} cannot start.</p>` : ''}</section>
      <section>${title('Where to answer')}<div class="panel ways">${ways.map((way, i) => html`<div><b>${way.name}</b><small>${sentence(way.note)}</small>${way.copy ? html`<code title="${way.copy}">${way.copy.split(' && ').at(-1)}</code><button type="button" id="copy-${i}" data-copy="${way.copy}">Copy</button>` : ''}</div>`)}${ways.length ? '' : html`<div><b>In the loop’s own session</b><small>Its source does not name one</small></div>`}<p>Nothing here runs by itself. What you copy also goes to the right folder first.</p></div></section>
      ${stage?.shots.length ? html`<section>${title('Before and after')}<div class="shots">${stage.shots.map((s) => shot(s, now, ''))}</div></section>` : ''}
      ${loop?.summary ? html`<section>${title('What the loop says')}<p class="prose">${loop.summary}</p></section>` : ''}</div>
      <div>${stage ? stagePanel(stage, now, loop?.unit || 'items', true) : ''}${m.decisions.length > 1 ? html`<section>${title('Also waiting on you')}<div class="panel list also">${m.decisions.filter((one) => one !== d).slice(0, 4).map((one) => html`<a class="row" href="${to('decision', one.id)}" data-row><h3 class="two">${one.title}</h3><small>${one.project}${one.at === null ? '' : ` · ${ago(one.at, now)}`}</small></a>`)}</div></section>` : ''}</div></div>`;
};

const sessionList = (all, now, loops) => list('sessions', ['Session', 'State', 'Project', 'Loop', 'Active'], all.map((s) => html`<div class="row"><div class="clip"><h3 class="clip" title="${s.title}">${s.title}</h3><small class="clip">${[tool(s.provider), s.model].filter(Boolean).join(' · ')}</small></div>
  <div data-tip="${sentence(s.why)}">${badge(s.status, s.status === 'idle' ? 'Idle' : undefined)}${s.error ? html`<small class="clip" title="${s.error}">${sentence(s.error.replace(/_/g, ' '))}</small>` : ''}</div>
  <div class="clip"><span class="clip" style="display:block" title="${s.path}">${s.project || s.path.split('/').pop() || html`<span class="faint">Unknown</span>`}</span><small class="clip">${s.branch || (s.project ? 'Branch unknown' : 'Outside your projects')}</small></div>
  <div class="clip">${s.loop || s.likely ? html`<a class="link clip" style="display:block" href="${to('loop', s.loop || s.likely, s.stage || '')}">${s.loop === `session/${s.id}` ? 'Its own loop' : loops.find((l) => l.id === (s.loop || s.likely))?.title || 'Open loop'}</a>` : html`<span class="faint">No open loop here</span>`}<small class="clip" ${s.likely ? html`data-tip="Guessed from its project and its branch"` : ''}>${[s.likely ? 'Likely match' : s.stage, s.next !== null ? `${s.overdue ? 'Was due' : 'Wakes'} ${ago(s.next, now)}` : ''].filter(Boolean).join(' · ')}</small></div>
  <span class="num muted" data-tip="Last wrote ${when(s.updated)}">${short(s.updated, now)}</span></div>`));
show.sessions = (m, now) => {
  const rank = ['failed', 'blocked', 'running', 'idle', 'unknown', 'paused', 'stopped', 'done'], all = [...m.sessions].sort((a, b) => rank.indexOf(a.status) - rank.indexOf(b.status) || (b.updated ?? 0) - (a.updated ?? 0));
  const n = m.sessions.filter((s) => s.status === 'running').length, lost = m.sessions.filter((s) => s.status === 'failed').length;
  return html`${head(n ? `${plural(n, 'session')} working now${lost ? `, ${lost} failed` : ''}` : 'No session is working right now', `${plural(m.sessions.length, 'session')} found on this machine. A session joins a loop by the worktree it runs in.`)}${all.length ? sessionList(all, now, m.loops) : empty('No sessions found', 'Claude Code, Codex and OpenCode sessions appear here when their folders are named in the configuration.')}`;
};
show.projects = (m, now) => {
  const all = m.projects, lead = (p) => p.loops.find((l) => l.progress?.total && l.group !== 'ended');
  return html`${head(plural(m.projects.length, 'project'), 'Every Git repository in the workspace, latest commit first.')}${colours(m.projects.flatMap((p) => (p.items.length || !lead(p) ? p.items : stagesOf(lead(p)))))}${all.length ? list('projects', ['Project', 'Roadmap', 'Loops', 'Last commit', 'When'], all.map((p) => html`<a class="row" href="${to('project', p.id)}" data-row><div><h3 class="clip">${p.name}</h3><small>${p.description || 'No description'}</small></div>
    ${p.issue ? html`<div class="meter" data-tip="${p.issue}"><small style="color:var(--waiting)">Tracker could not be read</small></div>` : p.progress ? meter(p.progress, p.items, 'items') : lead(p) ? meter(lead(p).progress, stagesOf(lead(p)), lead(p).unit || '') : html`<small>No roadmap</small>`}
    <div>${p.open ? html`<span class="num">${p.open} open</span>` : html`<span class="faint">None open</span>`}${p.decisions.length ? html`<small class="num" style="color:var(--waiting)">${p.decisions.length} waiting on you</small>` : ''}</div>
    <div><span class="two" title="${p.commit}">${p.commit || 'No commits'}</span><small class="clip">${[p.branch, p.dirty ? plural(p.dirty, 'uncommitted file') : '', p.worktrees > 1 ? plural(p.worktrees, 'worktree') : ''].filter(Boolean).join(' · ')}</small></div>
    <span class="num muted">${short(p.committed, now)}</span></a>`)) : empty('No projects found', 'Point the workspace root at the folder that holds your repositories.')}`;
};
show.project = (m, now, [, id, wanted]) => {
  const p = m.projects.find((one) => one.id === id || one.name === id), back = html`<a href="${to('projects')}">Projects</a>`;
  const loops = p ? p.loops : m.loops.filter((l) => l.project === id);
  const near = m.market?.rows.find((r) => r.id === (p?.id || id) && r.rivals.length + r.work.length);
  if (!p && !loops.length && !near) return head('This project is not in the workspace', 'It may have moved.', back);
  for (const lane of p?.lanes || []) for (const s of lane.stages) s.key = `${lane.id}.${s.id}`;
  const stages = (p?.lanes || []).flatMap((l) => l.stages), chosen = stages.find((s) => s.key === page.pick[id]) || stages.find((s) => s.id === wanted) || stages.find((s) => s.status === 'running') || stages.find((s) => s.rounds.length) || stages[0];
  const goals = p && !p.lanes.length ? p.roadmap : [];
  // An item that a finding touches says so, and leads back to it.
  for (const s of stages) s.place = `${p.name} / ${p.lanes.find((l) => l.stages.includes(s)).title}`, s.found = near?.work.filter((w) => w.items.some((i) => i.id === s.id)) || [], s.question = s.status === 'waiting' ? m.decisions.find((d) => d.project === p.name && d.title === s.title)?.id : '';
  return html`${head(p?.name || id, p ? p.description : loops.length ? 'Reported by a loop, but not a repository in this workspace.' : 'Not checked out on this machine, so its roadmap is not here. What the market record knows is.', back)}
    ${p ? html`<p class="under muted">${p.commit ? `Last commit ${ago(p.committed, now).toLowerCase()} on ${p.branch}: ${p.commit}` : 'No commits yet'}${p.dirty ? ` · ${plural(p.dirty, 'uncommitted file')}` : ''}</p>` : ''}
    ${p?.issue ? html`<p class="notice">${badge('waiting', 'Tracker not read')}<span>${plain(p.issue)}</span></p>` : ''}
    ${near ? html`<a class="panel near" href="${to('rivals', near.id)}"><div>${strip(near)}<small class="num"><b>${around(near)}</b></small></div><div class="clip"><h3 class="clip" aria-level="2">${near.work[0]?.title || idle(near)}</h3><small>${near.work.length > 1 ? `And ${near.work.length - 1} more to do about its rivals` : near.work.length ? 'What to do about its rivals' : 'Its rivals'}</small></div><span aria-hidden="true">›</span></a>` : ''}
    ${p ? p.decisions.map(call) : ''}
    ${p?.progress && !loops.length ? html`<section style="max-width:640px">${meter(p.progress, p.items, 'items done')}</section>` : ''}
    ${loops.length ? html`<section>${title('Loops')}${table(loops, now)}</section>` : ''}
    ${stages.length ? html`<div class="split"><section>${title('Roadmap')}<div class="panel">${colours(stages)}${p.lanes.map((lane) => laneBlock(lane, chosen, true))}</div></section>${stagePanel(chosen, now, 'items')}</div>` : ''}
    ${goals.length ? html`<section>${title('Roadmap', `${goals.length} goals`)}${list('plain', ['Goal', '', 'State', ''], goals.slice(0, 200).map((r) => html`<div class="row"><span>${r.title}</span><span></span>${badge(r.status === 'complete' ? 'passed' : r.status === 'active' ? 'running' : 'todo', r.status === 'complete' ? 'Done' : undefined)}<span></span></div>`))}</section>` : ''}`;
};
/* What changes around the projects, and what to do about it */
const LEVEL = { high: 'High priority', medium: 'Medium priority', low: 'Low priority' };
const BOARD = { away: 'Its roadmap is not on this machine', unread: 'Its roadmap could not be read', none: 'It has no roadmap', here: 'Its roadmap has no such item' };
const facts = (r) => [r.kind === 'company' ? 'Company' : r.owner.replace(/\/$/, ''), r.stars == null ? '' : `${r.stars.toLocaleString()} stars`, r.archived ? 'archived' : '', r.notFound ? 'not found at the last search' : ''].filter(Boolean).join(' · ');
const rivalRow = (r, project) => html`<div class="row"><div><h3><a class="link" href="${to('rivals', r.away || project, r.id)}">${r.name}</a>${link(r.url) ? html` <a class="out" href="${link(r.url)}" target="_blank" rel="noreferrer" aria-label="${r.name}, its own site" title="Opens its own site">↗</a>` : ''}</h3><small>${facts(r)}</small></div><span class="verdict is-${r.verdict}">${icon(r.verdict)}<span>${WORDS[r.verdict]}${r.away ? html`<small>for ${r.away}</small>` : ''}</span></span><div><span>${sentence(r.why) || 'No reason written down'}</span>${r.about ? html`<small class="two">It calls itself: ${r.about}</small>` : ''}</div></div>`;
// A job is told once, in the list. A claim and a rival carry its number, which opens it there.
const chip = (w, n, word = '') => html`<button type="button" class="no" data-jump="job-${w.id}" title="${w.ask || w.title}" aria-label="Job ${n}: ${w.ask || w.title}">${word}${n}</button>`;
// The answers to a question. Each copies the question with that answer; the suggested one comes with its reason.
const answers = (w) => (w.options?.length ? html`<p class="hint" id="hint-${w.id}">Pick an answer to copy it with the question, then paste it into a session.</p><ul class="picks" aria-labelledby="hint-${w.id}">${w.options.map((o, i) => { const best = !i && w.advice, more = best && (w.advice.startsWith(`${o.choice}.`) ? w.advice.slice(o.choice.length + 1).trim() : w.advice); return html`<li><button type="button" id="pick-${w.id}-${i}" data-copy="${asking(w, best && w.advice.startsWith(o.choice) ? w.advice : o.choice)}" data-done="Copied"><b>${o.choice}${best ? html` <span class="tag">Suggested</span>` : ''}</b><small data-say>Copy</small><span>${o.means}${more ? html`<i>${sentence(more)}</i>` : ''}</span></button></li>`; })}</ul>`
  : html`${w.advice ? html`<p><b>Suggested:</b> ${w.advice}</p>` : ''}<button type="button" class="tool" id="copy-${w.id}" data-copy="${asking(w)}" data-done="Copied. Paste it into a session">Copy question</button>`);
const jobCard = (w, n, all) => { const waits = (w.after || []).map((id) => all.findIndex((one) => one.id === id) + 1).filter(Boolean);
  return html`<details class="job" id="job-${w.id}" name="job" data-jobs="${n}" ${n === 1 ? html`open` : ''}><summary data-row><i class="no">${n}</i><span><b>${w.ask || w.title}</b><small>${w.operator ? badge('needs', 'Needs your answer') : LEVEL[w.impact]}${waits.length ? html`<span>Waits for ${waits.join(' and ')}</span>` : ''}${w.items.length || !all.some((one) => one.items.length) ? '' : html`<span>Not on the roadmap</span>`}</small></span></summary>
    <div class="story"><p>${w.why}</p>${w.operator ? answers(w) : ''}<a class="link" href="${to('finding', w.id)}">See what it affects</a></div></details>`; };
// What a project says of itself that a rival, or a missing test, has put in doubt: who did it, what still holds, what mends it.
const claimCard = (w, n) => html`<div class="panel claim" data-jobs="${n}"><div class="says ${w.claim.standing === 'broken' ? 'is-gone' : ''}"><q>${w.claim.says}</q>${badge(...STANDING[w.claim.standing])}</div>
  <dl>${w.rivals.length ? html`<div><dt>${{ broken: 'Broken by', contested: 'Contested by', unproven: 'Compare with' }[w.claim.standing]}</dt><dd>${w.rivals.map((r, i) => html`${i ? ', ' : ''}<button type="button" class="go" data-jump="rival-${r.id}">${r.name}</button>`)}</dd></div>` : ''}${w.claim.instead ? html`<div><dt>Still true</dt><dd>${w.claim.instead}</dd></div>` : ''}
  <div><dt>${w.claim.standing === 'broken' ? 'Corrected by' : 'Settled by'}</dt><dd>${chip(w, n, 'Job ')}</dd></div></dl></div>`;
// The same rival on its project's own page, where the verdict heads the group: why it matters, and what answers it.
const rivalCard = (r, fresh, jobs = []) => { const name = html`<h3>${fresh ? html`<i class="fresh-dot" title="New since your last reading"></i>` : ''}${link(r.url) ? html`<a class="link" href="${link(r.url)}" target="_blank" rel="noreferrer">${r.name}<i class="out" title="Opens its own site">↗</i></a>` : r.name}<small>${facts(r)}</small></h3>`, why = sentence(r.why) || (r.about ? `It calls itself: ${r.about}` : 'No reason written down');
  return html`<div class="rival" id="rival-${r.id}" tabindex="-1" data-row data-jobs="${jobs.map(([, n]) => n).join(' ')}">${name}${jobs.length ? html`<span class="chips"><small>${jobs.length === 1 ? 'Job' : 'Jobs'}</small>${jobs.map(([w, n]) => chip(w, n))}</span>` : ''}<p>${why}</p></div>`; };
const STANDING = { broken: ['failed', 'No longer true'], contested: ['needs', 'Contested'], unproven: ['unknown', 'Not proven'] };
// How far a project is, in three colours that match the words beside them: done, waiting on you, blocked.
const track = (ran, items, unit = '') => { const blocked = items.filter((one) => one.status === 'blocked').length; return html`<div data-tip="${items.length ? tally(items).map(([status, n]) => `${n} ${WORDS[status].toLowerCase()}`).join('\n') : `${ran.percent}% done`}"><div class="bar">${[['passed', ran.percent], ...['waiting', 'blocked'].map((status) => [status, (items.filter((one) => one.status === status).length * 100) / (items.length || 1)])].filter(([, wide]) => wide).map(([status, wide]) => html`<i class="is-${status}" style="width:${wide}%"></i>`)}</div><small class="num"><b>${ran.percent}%</b>${ran.total ? ` ${ran.done} of ${ran.total}${unit ? ` ${unit}` : ''}` : ''}${blocked ? html` · <span class="stuck">${blocked} blocked</span>` : ''}</small></div>`; };
// One mark a rival, told apart by height as well as shade: what threatens stands tallest, and what is new is blue.
const strip = (row, news) => html`<span class="strip" aria-hidden="true">${['threat', 'socket', 'ignore', 'unjudged'].flatMap((v) => row.rivals.filter((r) => r.verdict === v)).map((r) => html`<i class="is-${r.verdict} ${news?.threats.some((n) => n.id === r.id) ? 'fresh' : ''}"></i>`)}</span>`;
// Asked for while drawing, so a browser that keeps nothing still shows the screen: it then has nothing to compare with.
const seenMarket = (k, now, first = false) => { try { if (now) localStorage.setItem(k.key, JSON.stringify({ ...digest(k.record, now), first })); return JSON.parse(localStorage.getItem(k.key)); } catch { return null; } };
const onBoard = (w) => (!w.items.length ? 'Not on its roadmap yet' : w.items.some((i) => i.item) ? 'On its roadmap' : BOARD[w.board]);
// How many are around it. One nobody has judged is not said to be harmless.
const around = (r) => (!r.rivals.length ? 'No rivals known' : `${r.counts.threat ? plural(r.counts.threat, 'threat') : r.counts.unjudged ? 'No known threat' : 'No threats'} among ${plural(r.rivals.length, 'rival')}${r.counts.unjudged ? `, ${r.counts.unjudged} not judged` : ''}`);
// Why a project has no work, said the same way wherever it is said.
const idle = (r) => (r.counts.threat ? 'Threats known, nothing planned' : r.counts.unjudged ? 'Its rivals wait for a verdict' : r.scanned === null && !r.rivals.length ? 'Not searched yet' : 'Nothing to do');
// What is wrong with the newest market record, and the words that ask a session to mend it.
const breakage = (m) => {
  const source = m.sources.find((s) => s.kind === 'market-record' && !s.ok && (s.heldFrom || !m.market));
  if (!source) return null;
  const said = String(source.message || source.status), [, name = '', wrong = ''] = /^invalid: (?:([^$]+): )?\$?\.?(.*)$/s.exec(said) || [], rule = /\.verdict: /.test(wrong) ? 'Use threat, socket or ignore.' : '';
  const given = /\.verdict: '(.*)' is outside/.exec(wrong)?.[1];
  return { held: time(source.heldFrom), what: given ? `${name || 'One rival'}: “${given}” is not a verdict` : wrong ? `${name || 'One entry'} does not follow the format` : 'The file does not open', place: source.location, code: html`<code>${(wrong || said).split(/(?<=[.\]])/).map((part) => html`${part}<wbr>`)}</code>`, rule,
    repair: html`<button type="button" class="tool" data-copy="In ${source.location}, mend this: ${name ? `${name}, ` : ''}${wrong || said}. ${rule} Then read the workspace again." data-done="Copied. Paste it into a session">Copy the repair for a session</button>` };
};
const noRecord = (m) => { const broken = breakage(m), had = readable(seenMarket({ key: seenKey(page.snapshot.workspace) }));
  return broken ? html`${head('The market record could not be read', 'What it says of your projects is not shown, because part of it might be wrong.')}${empty(broken.what, html`${broken.rule || broken.code}<br>${broken.repair}${broken.rule ? html`<details id="broken-where"><summary>Where it is</summary><code>${broken.place}</code><br>${broken.code}</details>` : ''}<br><a class="link" href="${to('sources')}">See it under Sources</a>`)}`
    : had ? html`${head('The market record is missing', 'There was one when you last looked. What you read is kept for when it is back.')}${empty('It was not in the last reading', html`What was read, and from where, is under <a class="link" href="${to('sources')}">Sources</a>.`)}`
    : html`${head('Market', 'What changes around your projects, and what to do about it.')}${empty('No market record yet', html`Name one in the configuration, under <code>private</code>:<br><code>"market": "portfolio/market.json"</code><br><button type="button" class="tool" data-copy="${`In ${page.snapshot.workspace?.config || 'the configuration'}, under "private", add "market": "portfolio/market.json", and write that file in the chief.market/v1 format.`}" data-done="Copied. Paste it into a session">Copy the request</button>`)}`; };
// A question with its choices, ready to paste into a session.
const asking = (w, answer = '') => [`${w.project}: ${w.ask || w.title}`, w.why, ...(w.options || []).map((o) => `- ${o.choice}: ${o.means}`), w.advice ? `Suggested: ${w.advice}` : '', `My answer: ${answer}`].filter(Boolean).join('\n');
// What was found, by day. Its filters are in the address, so going back and a kept link bring them along.
const FED = { 'New threat': 'threat', 'New work': 'todo', 'New priority': 'todo', 'New question': 'needs', 'Question answered': 'passed', 'No longer a threat': 'ignore', 'Left the record': 'ignore' }, KIND = { 'open-source': 'Open source', company: 'Companies' };
// How far a piece of work is: yours to answer, or what its roadmap says of the first item that is not done.
const stand = (w) => { const items = w.items.map((i) => i.item).filter(Boolean), open = items.find((i) => i.status !== 'passed') || items[0]; return w.operator ? ['needs', 'Needs your answer'] : open ? [open.status, { todo: 'Planned', waiting: 'Needs your answer', passed: 'Done' }[open.status] || WORDS[open.status]] : ['todo', w.items.length ? BOARD[w.board] : 'Not on its roadmap yet']; };
// A question or a job can be about several rivals: it is counted once, and a threat without any is counted as such.
const tallyOf = (rows, s) => { const its = rows.filter((r) => reached(r, s)), n = s === 'none' ? its.length : new Set(its.flatMap((r) => r.work.filter((w) => stage(w) === s).map((w) => `${r.project}|${w.id}`))).size, one = n === 1; return [n, { asks: `${one ? 'question' : 'questions'} for you`, none: `${one ? 'threat' : 'threats'} with no response`, idea: `${one ? 'job' : 'jobs'} not on a roadmap`, planned: `${one ? 'job' : 'jobs'} planned`, begun: `${one ? 'job' : 'jobs'} begun or done` }[s]]; };
const finding = (r, { plain, again, about, same }) => html`<div class="row ${FED[r.turn] ? 'is-new' : ''}"><div><b class="${plain ? 'sr' : again ? 'again' : ''}">${r.project}</b>${r.verdict ? html`<span class="verdict is-${r.verdict}">${icon(r.verdict)}${/threat$/.test(r.turn) ? r.turn : WORDS[r.verdict]}</span>` : ''}${FED[r.turn] && !(r.verdict && /threat$/.test(r.turn)) ? html`<small class="turned">${r.turn}</small>` : ''}</div>
  <div><h3><a class="stretch" data-row href="${r.verdict ? to('rivals', r.project, r.id) : r.id ? to('finding', r.id) : to('rivals', r.project)}">${r.what}</a>${r.verdict ? html`<small>${r.kind === 'company' ? 'Company' : [r.owner?.slice(0, -1), Number.isFinite(r.stars) ? plural(r.stars.toLocaleString(), 'star') : ''].filter(Boolean).join(' · ')}</small>` : ''}</h3>${r.why ? html`<p>${sentence(r.why)}</p>` : ''}${about ? html`<p class="faint">${r.about}</p>` : r.why || r.kind === 'company' ? '' : html`<p>${r.about ? `It calls itself: ${r.about}` : 'No reason written down'}</p>`}</div>
  <div class="answer">${same ? html`<div>${icon(stand(r.work[0])[0])}<span><a class="again" href="${to('finding', r.work[0].id)}">${r.work[0].ask || r.work[0].title}</a><small>Same ${r.work[0].operator ? 'question' : 'job'} as ${same.what}</small></span></div>` : r.work.map((w) => { const [state, words] = stand(w); return html`<div>${icon(state)}<span><a href="${to('finding', w.id)}">${w.ask || w.title}</a><small class="${['needs', 'waiting'].includes(state) ? 'waits' : ''}">${words}</small></span></div>`; })}${r.work.length ? '' : r.verdict === 'threat' ? (FED[r.turn] ? html`<strong>No response yet</strong>` : html`<small>No response yet</small>`) : r.verdict === 'socket' ? html`<small class="faint">No work on it</small>` : ''}</div></div>`;
const feedView = (k, all, [project = 'all', verdict = 'all', kind = 'all', far = 'all']) => {
  const fits = (one, p, v, c) => (p === 'all' || one.project === p) && (v === 'all' || one.verdict === v) && (c === 'all' || one.kind === c) && (far === 'all' || (FED[one.turn] && reached(one, far))), shown = all.filter((one) => fits(one, project, verdict, kind)), here = (p, v, c, s = far) => to('market', 'feed', p, v, c, s), count = (...by) => all.filter((one) => fits(one, ...by)).length;
  const pick = (words, chosen, address, n, id) => html`<a id="feed-${id}" href="${address}" ${chosen ? html`aria-current="true"` : ''} ${n ? '' : html`class="none"`}>${words}${words.startsWith('Any') ? '' : html` <b class="num">${n}</b>`}</a>`, told = new Set(), row = (r, i, items) => { const about = r.kind === 'company' && r.about && !told.has(r.id); told.add(r.id);
    // Next to a rival of the same project the name is quieter, and a question both share is asked once.
    const same = r.work.length === 1 && items.slice(0, i).find((one) => one.project === r.project && one.work.includes(r.work[0])); return finding(r, { plain: project !== 'all', again: items[i - 1]?.project === r.project, about, same }); };
  const day = (at) => (at === null ? 'No date written down' : new Date(at).toLocaleDateString(undefined, { weekday: 'long', day: 'numeric', month: 'long', timeZone: 'UTC' })), many = { threat: (n) => plural(n, 'threat'), socket: (n) => plural(n, 'socket'), ignore: (n) => `${n} ignored`, unjudged: (n) => `${n} not judged` };
  // What waits on the reader comes first, then a threat nobody deals with.
  const urgent = (r) => STAGES.findIndex((s) => reached(r, s)) * 2 + (r.verdict ? (r.work[0]?.competitors[0] === r.id ? 0 : 1) : 1), fresh = shown.filter((r) => FED[r.turn]).sort((a, b) => urgent(a) - urgent(b)), order = [...new Set(fresh.map((r) => r.project))], others = far === 'all' ? shown.filter((r) => r.turn && !FED[r.turn]) : [], days = new Map(); for (const r of shown) if (!r.turn) days.set(r.at, [...(days.get(r.at) || []), r]);
  const block = (name, note, items, fold, words, id) => html`<div class="group"><strong role="heading" aria-level="2">${name}</strong>${typeof note === 'string' ? html`<small>${note}</small>` : note}</div>${name === 'New to you' ? brief : ''}${items.map(row)}${fold.length ? html`<details class="more" id="fed-${id}"><summary>${fold.length} ${words}</summary>${fold.map(row)}</details>` : ''}`, tallied = (items) => VERDICTS.map((v) => [v, items.filter((r) => r.verdict === v).length]).filter(([, n]) => n).map(([v, n]) => many[v](n)).join(', ');
  const names = [...new Set(all.map((r) => r.project))].sort(), due = k.rivals.filter((r) => r.nextReadAt).sort((a, b) => a.nextReadAt.localeCompare(b.nextReadAt))[0];
  fresh.sort((a, b) => order.indexOf(a.project) - order.indexOf(b.project));
  // Where the answers stand, each a way to see only those.
  const news = all.filter((r) => FED[r.turn] && (project === 'all' || r.project === project) && (verdict === 'all' || r.verdict === verdict) && (kind === 'all' || r.kind === kind)), stages = (rows, p) => STAGES.map((s) => [s, ...tallyOf(rows, s)]).filter(([, n]) => n).map(([s, n, words]) => html`<a id="feed-far-${p}-${s}" class="is-${s}" href="${here(p, verdict, kind, s)}" ${s === far && p === project ? html`aria-current="true"` : ''}><b class="num">${n}</b> ${words}</a>`);
  const tally = html`<nav aria-label="How far the answers are">${far === 'all' ? '' : html`<a id="feed-far" href="${here(project, verdict, kind, 'all')}">Show all</a>`}${news.length ? stages(news, project) : ''}</nav>`;
  // With news around more than one project, each gets a line first, so that none waits below the fold.
  const brief = order.length > 1 && far === 'all' ? html`<div class="brief">${order.map((p) => { const its = fresh.filter((r) => r.project === p), n = its.filter((r) => r.turn === 'New threat').length; return html`<div><a id="feed-only-${p}" href="${here(p, verdict, kind)}"><b>${p}</b></a><span>${n ? html`<b class="num">${n}</b> new ${n === 1 ? 'threat' : 'threats'}` : 'No new threat'}</span><nav aria-label="${p}">${stages(its, p)}</nav></div>`; })}</div>` : '';
  const wider = [[project !== 'all', 'Show any project', ['all', verdict, kind]], [verdict !== 'all', 'Show any verdict', [project, 'all', kind]], [kind !== 'all', 'Show any source', [project, verdict, 'all']]].filter(([on, , by]) => on && count(...by));
  if (!all.length) return empty('Nothing found yet', 'Every rival a search finds is listed here, with what it means for a project.');
  return html`<div class="filters"><select id="feed-project" aria-label="Project" data-go>${['all', ...names].map((p) => html`<option value="${here(p, verdict, kind)}" ${p === project ? html`selected` : ''}>${p === 'all' ? 'All projects' : p}</option>`)}</select>
      <nav aria-label="Verdict">${['all', ...VERDICTS].filter((v) => v === 'all' || v === verdict || all.some((r) => r.verdict === v)).map((v) => pick(v === 'all' ? 'Any verdict' : WORDS[v], v === verdict, here(project, v, kind), count(project, v, kind), v))}</nav>
      <nav aria-label="Source">${['all', ...Object.keys(KIND)].map((c) => pick(c === 'all' ? 'Any source' : KIND[c], c === kind, here(project, verdict, c), count(project, verdict, c), `kind-${c}`))}</nav></div>
    ${shown.length ? list('fed', [project === 'all' ? 'Project' : 'Verdict', html`What was found<small class="jk"><kbd>j</kbd> <kbd>k</kbd> to move</small>`, html`Response<small class="num">${shown.length < all.length ? `${shown.length} of ${plural(all.length, 'finding')}` : `${plural(all.length, 'finding')} on ${plural(k.tracked, 'rival')}`}</small>`], html`${fresh.length + others.length ? block('New to you', brief && far === 'all' ? `${plural(fresh.length, 'finding')} in ${order.length} projects, ${fresh.some((r) => r.kind === 'company') ? `${fresh.filter((r) => r.kind === 'company').length} from companies` : 'none from a company'}` : tally, [...fresh, ...(verdict === 'all' ? [] : others)], verdict === 'all' ? others : [], 'others judged, no threat', 'others') : ''}${[...days].map(([at, items]) => { const fold = verdict === 'all' ? items.filter((r) => r.verdict === 'ignore') : []; return block(day(at), tallied(items), items.filter((r) => !fold.includes(r)), fold, 'ignored', at); })}`)
      : html`<div class="panel empty"><strong>Nothing found</strong>No ${{ company: 'company', 'open-source': 'open-source project' }[kind] || 'finding'}${project === 'all' ? '' : ` around ${project}`} ${verdict === 'all' ? 'was found' : `is marked ${{ threat: 'as a threat', socket: 'as a socket', ignore: 'to ignore' }[verdict] || 'that way'}`}.<p class="loosen">${(wider.length ? wider : [[1, 'Show everything', ['all', 'all', 'all']]]).map(([, words, by]) => html`<a class="tool" href="${here(...by)}">${words} <b class="num">${count(...by)}</b></a> `)}</p></div>`}
    ${due && kind !== 'open-source' && shown.length ? html`<p class="muted foot">Company pages are read by hand. Next: ${due.name}, ${day(time(due.nextReadAt))}.</p>` : ''}`;
};
show.market = (m, now, [, view, ...by]) => {
  const k = m.market;
  if (!k) return noRecord(m);
  let seen = seenMarket(k);
  if (!readable(seen)) seen = seenMarket(k, now, true);
  const news = changes(k, seen), loud = news.filter((c) => c.loud), asks = k.work.filter((w) => w.operator), count = (key) => news.reduce((n, c) => n + (c[key].length ?? c[key]), 0);
  const turned = news.flatMap((c) => [...c.work, ...c.pressed]), turns = new Map(turned.map((w) => [`${w.project}|${w.id}`, w.turn])), turn = (w) => turns.get(`${w.project}|${w.id}`) || '', many = (name) => turned.filter((w) => w.turn === name).length;
  const told = [[count('threats'), (n) => plural(n, 'new threat'), ['feed', 'all', 'threat']], [many('New question'), (n) => plural(n, 'new question'), ['questions']], [count('gone'), (n) => `${n} no longer ${n === 1 ? 'a threat' : 'threats'}`, ['feed']], [many('New work'), (n) => `${n} new ${n === 1 ? 'thing' : 'things'} to do`, ['feed']]].filter(([n]) => n).map(([n, say, way]) => ({ words: say(n), way: to('market', ...way) }));
  const aside = [told.slice(2).length ? `${sentence(told.slice(2).map((one) => one.words).join(', '))}.` : '', count('others') ? `${plural(count('others'), 'other')} judged, no threat.` : '', count('waiting') ? `${plural(count('waiting'), 'rival')} not judged yet.` : '', many('Question answered') ? `${plural(many('Question answered'), 'question')} answered.` : '', many('New priority') ? `${plural(many('New priority'), 'priority', 'priorities')} changed.` : '', count('done') ? `${plural(count('done'), 'piece')} of work left the record.` : '', count('dropped') ? `${plural(count('dropped'), 'rival')} left ${count('done') ? 'it too' : 'the record'}.` : ''].filter(Boolean).join(' ');
  const wanted = view === 'feed' ? 'feed' : view === 'questions' ? 'questions' : '', still = (r) => !r.work.length && !r.counts.threat && !r.counts.unjudged && !r.partly && r.scanned !== null && now - r.scanned <= 7 * DAY;
  const tag = (w) => (turn(w) ? html`<span class="new">${turn(w)}</span> ` : ''), byNew = (a, b) => Boolean(turn(b)) - Boolean(turn(a));
  // One line a project, that opens in place: what it asks, with the suggested answer, and who is around it.
  const row = (r, i) => { const p = r.project, mine = news.find((c) => c.id === r.id), mineToAnswer = r.work.filter((w) => w.operator).sort(byNew), others = r.work.filter((w) => !w.operator).sort(byNew), top = mineToAnswer[0] || others[0], loop = p?.loops.find((l) => l.progress?.total && l.group !== 'ended');
    const never = r.scanned === null && !r.rivals.length, late = r.partly ? 'Last search did not finish' : r.scanned !== null && now - r.scanned > 7 * DAY ? `Searched ${ago(r.scanned, now)}` : '', ran = p?.progress || loop?.progress, items = p?.progress ? p.items : loop ? stagesOf(loop) : [], near = r.rivals.filter((one) => one.verdict === 'threat' && (!mine?.threats.length || mine.threats.some((n) => n.id === one.id)));
    // A rival, why it matters, and the work that answers it, as one story. What is told there is not told again below.
    const stories = near.slice(0, 2).map((one) => ({ ...one, answer: others.find((w) => w.competitors.includes(one.id)) })), rest = [...mineToAnswer.slice(1), ...others.filter((w) => !stories.some((one) => one.answer === w))];
    return html`<details class="line" id="line-${r.id}" ${loud.length && i === 0 ? html`open` : ''}><summary class="row" data-row><h3>${r.id}</h3>
      ${ran ? track(ran, items) : html`<small class="faint">${p?.issue ? 'Could not be read' : p ? 'No roadmap' : 'Not on this machine'}</small>`}
      ${never ? html`<small class="faint">${r.partly ? 'The last search did not finish' : 'Not searched yet'}</small>` : html`<div data-tip="${VERDICTS.filter((v) => r.counts[v]).map((v) => `${r.counts[v]} ${{ threat: r.counts[v] === 1 ? 'threat' : 'threats', socket: r.counts[v] === 1 ? 'socket' : 'sockets', ignore: 'ignored', unjudged: 'not judged' }[v]}`).join('\n')}">${strip(r, mine)}<small class="num"><b>${r.counts.threat ? plural(r.counts.threat, 'threat') : r.rivals.length ? 'No threats' : 'No rivals found'}</b>${mine?.threats.length ? html`, <span class="fresh">${mine.threats.length} new</span>` : r.counts.unjudged ? `, ${r.counts.unjudged} not judged` : ''}</small>${late ? html`<small class="waits">${late}</small>` : ''}</div>`}
      ${top ? html`<div><span class="next">${tag(top)}${top.ask || top.title}</span></div>` : html`<span class="faint">${never ? 'Search for its rivals first' : idle(r)}</span>`}
      <div class="due" data-tip="${[mineToAnswer.length ? 'Questions come from the market record' : '', p?.decisions.length ? 'Decisions come from its roadmap' : ''].filter(Boolean).join('\n')}">${mineToAnswer.length ? html`<b>${plural(mineToAnswer.length, 'question')}</b>` : ''}${p?.decisions.length ? html`<b>${plural(p.decisions.length, 'decision')}</b>` : ''}</div></summary>
      <div class="opened">${stories.length ? html`<section><small>${mine?.threats.length ? (near.length > 1 ? 'New threats' : 'New threat') : near.length > 1 ? 'Nearest threats' : 'Threat'}</small>${stories.map((one) => html`<div class="story"><a href="${to('rivals', r.id)}">${one.name}</a><p class="two">${sentence(one.why || one.about || 'No reason given')}</p>${one.answer ? html`<p>${tag(one.answer)}<a href="${to('finding', one.answer.id)}">${one.answer.title}</a></p>` : ''}</div>`)}${near.length > 2 ? html`<a href="${to('rivals', r.id)}">And ${plural(near.length - 2, 'more', 'more')}</a>` : ''}</section>` : ''}
        <section>${mineToAnswer.slice(0, 1).map((w) => html`<small>Your answer is needed</small><div class="story"><a href="${to('finding', w.id)}">${w.ask || w.title}</a><p>${w.advice ? html`<b>Suggested:</b> ${w.advice}` : w.why}</p><button type="button" class="tool" id="copy-${w.id}" data-copy="${asking(w)}" data-done="Copied. Paste it into a session">Copy question</button></div>`)}
        ${rest.length ? html`<small>${mineToAnswer.length ? 'Also' : 'To do'}</small><ul>${rest.slice(0, 3).map((w) => html`<li>${w.operator ? icon('needs') : icon('todo')}<a href="${to('finding', w.id)}">${w.ask || w.title}</a></li>`)}${rest.length > 3 ? html`<li><a href="${to('rivals', r.id)}">And ${rest.length - 3} more</a></li>` : ''}</ul>` : ''}${r.work.length ? '' : html`<p>${never ? 'Nobody has searched for its rivals yet. A session can do it, and the next record will show them.' : `${idle(r)}.`}</p>`}
        <p class="ways-on">${r.rivals.length ? html`<a href="${to('rivals', r.id)}">All ${plural(r.rivals.length, 'rival')}</a>` : ''}${p ? html`<a href="${to('project', r.id)}">${p.decisions.length ? 'Roadmap and decisions' : 'Roadmap'}</a>` : ''}</p></section></div></details>`; };
  const fed = findings(k, seen), fresh = fed.filter((r) => FED[r.turn]).length;
  const asksNew = (r) => r.work.filter((w) => turn(w) === 'New question').length, moved = k.rows.filter((r) => loud.some((c) => c.id === r.id)).sort((a, b) => asksNew(b) - asksNew(a)), rest = k.rows.filter((r) => !moved.includes(r)), calm = rest.filter((r) => !r.shared && still(r));
  const group = (name, all) => (all.length ? html`<div class="group"><strong role="heading" aria-level="2">${name}</strong><b class="num">${all.length}</b></div>${all.map((r) => row(r, moved.indexOf(r)))}` : ''), system = k.system || 'Shared system';
  const tab = (id, words, n) => html`<a href="${id ? to('market', id) : to('market')}" ${wanted === id ? html`aria-current="true"` : ''}>${words} <b class="num">${n}</b></a>`;
  return html`${head(told.length ? html`${told.slice(0, 2).map((one, i) => html`${i ? ', ' : ''}<a href="${one.way}">${i ? one.words : sentence(one.words)}</a>`)}` : aside ? 'No new threats' : asks.length ? `${plural(asks.length, 'question')} for you` : k.tracked ? 'Nothing new' : 'Nothing searched yet', `${told.length || aside ? `Since your ${seen.first ? 'first look' : 'last reading'}, ${ago(seen.at, now).toLowerCase()}. ${aside}` : `${!seen ? 'This browser keeps nothing, so changes cannot be marked.' : seen.first === false ? `Marked as read ${ago(seen.at, now).toLowerCase()}, and no verdict, priority or question is new since.` : now - seen.at < DAY ? '' : `Nothing has changed since your first look, ${ago(seen.at, now).toLowerCase()}.`} ${k.tracked ? `${plural(k.tracked, 'rival')} followed.` : 'No rivals are recorded.'}`}${k.updated !== null && now - k.updated > 7 * DAY ? ` The record itself is from ${ago(k.updated, now)}.` : ''}`)}
    <div class="tabs"><nav aria-label="What to show">${tab('', 'Every project', k.rows.length)}${fed.length || wanted === 'feed' ? tab('feed', 'Feed', fresh ? `${fresh} new` : fed.length) : ''}${asks.length || wanted === 'questions' ? tab('questions', html`<span>Questions<span class="wide"> for you</span></span>`, asks.length) : ''}</nav>
      ${wanted || !k.rivals.length ? '' : html`<span class="legend">${VERDICTS.slice(0, 3).map((v) => html`<span class="strip" data-tip="${sentence(MEANS[v])}"><i class="is-${v}"></i>${WORDS[v]}</span>`)}${count('threats') ? html`<span class="strip"><i class="fresh"></i>New</span>` : ''}</span>`}${news.length ? html`<button type="button" class="tool" id="market-read" data-read>Mark as read</button>` : page.before ? html`<button type="button" class="tool" id="market-undo" data-undo>Undo</button>` : ''}</div>
    ${wanted === 'questions' && !asks.length ? empty('No questions for you', 'What the market record needs you to decide is listed here.') : wanted === 'questions' ? list('asked', ['Question', 'Project', 'Suggested'], [...asks].sort(byNew).map((w) => html`<a class="row" href="${to('finding', w.id)}" data-row><div><h3 aria-level="2">${tag(w)}${w.ask || w.title}</h3><small class="two">${w.why}</small></div><span class="clip">${w.project}</span><small>${w.advice || 'Nothing yet'}</small></a>`))
      : wanted === 'feed' ? feedView(k, fed, by)
      : list('market', ['Project', 'Roadmap', 'Rivals', 'What comes first', 'Needs you'], html`${group('Changed since you last read', moved)}${group(moved.some((r) => r.shared) ? `The rest of ${system.toLowerCase()}` : system, rest.filter((r) => r.shared))}${group(moved.length ? 'Other projects' : 'Projects', rest.filter((r) => !r.shared && !calm.includes(r)))}${calm.length ? html`<details class="more" id="market-calm"><summary>${plural(calm.length, 'project')} with nothing to do: ${calm.map((r) => r.id).join(', ')}</summary>${calm.map((r) => row(r, -1))}</details>` : ''}`)}`;
};
/** Everything around one project: what to do about it, then who is there. */
show.rivals = (m, now, [, id]) => {
  if (!m.market) return noRecord(m);
  const row = m.market.rows.find((r) => r.id === id), back = html`<a href="${to('market')}">Market</a>`;
  if (!row) return html`${head('Nothing is known around this project', 'The market record does not name it. The address may be old, or the project was renamed.', back)}<p><a class="tool" href="${to('market')}">See every project</a></p>`;
  const mine = changes(m.market, seenMarket(m.market)).find((c) => c.id === id), fresh = (r) => Boolean(mine?.threats.some((n) => n.id === r.id)), by = (v) => row.rivals.filter((r) => r.verdict === v).sort((a, b) => (b.id === row.nearest?.id) - (a.id === row.nearest?.id) || fresh(b) - fresh(a));
  const p = row.project, loop = p?.loops.find((l) => l.group !== 'ended' && l.progress?.total), ran = p?.progress || loop?.progress, claims = row.work.filter((w) => w.claim).sort((a, b) => Object.keys(STANDING).indexOf(a.claim.standing) - Object.keys(STANDING).indexOf(b.claim.standing)), broken = claims.filter((w) => w.claim.standing === 'broken').length;
  const jobs = row.work, number = (w) => jobs.indexOf(w) + 1, homeless = jobs.filter((w) => !w.items.length).length, told = new Set(), planned = by('threat').map((r) => { const all = row.work.filter((w) => w.competitors.includes(r.id)), own = all.filter((w) => !told.has(w.id) && w.competitors[0] === r.id); (own.length ? own : all).forEach((w) => told.add(w.id)); return [r, (own.length ? own : all).map((w) => [w, number(w)])]; }), news = by('threat').filter(fresh).length, searched = `${ago(row.scanned, now)}${row.partly ? ', not finished' : ''}`;
  return html`${head(`${id}: ${[!row.rivals.length && row.scanned === null ? 'rivals never searched for' : around(row).split(' among')[0].replace(/^No/, 'no'), broken ? `${plural(broken, 'claim')} no longer true` : ''].filter(Boolean).join(', ')}`, p?.description || '', back)}
    <div class="panel stands"><div class="facts-row"><div class="far">${ran ? track(ran, p.progress ? p.items : stagesOf(loop), 'roadmap items') : html`<small>${p?.issue ? 'Roadmap could not be read' : p ? 'No roadmap' : 'Its roadmap is not on this machine'}</small>`}</div>
      ${ran && jobs.length ? html`<span class="${homeless ? 'gap' : ''}">${homeless ? homeless === jobs.length ? (homeless === 1 ? 'The job below is not on it yet' : `None of the ${homeless} jobs below is on it yet`) : `${homeless} of the ${jobs.length} jobs below ${homeless === 1 ? 'is' : 'are'} not on it yet` : 'Every job below is on it'}</span>` : ''}${loop ? html`<span class="clip">Now: <a class="link" href="${to('loop', loop.id)}">${loop.title}</a></span>` : ''}${p?.decisions.length ? html`<a class="link waits" href="${to('project', id)}">${plural(p.decisions.length, 'decision')} on its roadmap for you</a>` : ''}${!row.rivals.length && row.scanned !== null ? html`<span class="muted">Searched ${searched}</span>` : ''}</div>${p ? html`<a class="tool" href="${to('project', id)}">Open its roadmap</a>` : ''}</div>
    ${claims.length ? html`<section>${title(broken === claims.length ? 'Claims to correct' : 'Claims to check', String(claims.length))}<div class="claims">${claims.map((w) => claimCard(w, number(w)))}</div></section>` : ''}
    ${row.rivals.length + row.work.length ? html`<div class="pair ${row.rivals.length && jobs.length ? '' : 'is-one'}">${jobs.length ? html`<section class="stay">${title('What to do', String(jobs.length), jobs.some((w) => w.operator) ? html`<button type="button" class="go" data-jump="${jobs.filter((w) => w.operator).map((w) => `job-${w.id}`).join(' ')}">${plural(jobs.filter((w) => w.operator).length, 'question')} for you</button>` : '')}<div class="panel jobs">${jobs.map((w) => jobCard(w, number(w), jobs))}</div></section>` : ''}
      ${row.rivals.length ? html`<section>${title('Rivals', String(row.rivals.length), html`<small>${row.scanned === null ? (row.partly ? 'Last search did not finish' : 'Search date unknown') : `Searched ${searched}`}</small>`)}<div class="panel rivals">${planned.length ? html`<div class="group"><strong role="heading" aria-level="2">${plural(planned.length, 'threat')}</strong>${news ? html`<small class="fresh"><i class="fresh-dot"></i>${news} new to you</small>` : ''}<small>${sentence(MEANS.threat)}</small></div>` : ''}${planned.filter(([, work]) => work.length).map(([r, work]) => rivalCard(r, fresh(r), work))}${planned.some(([, work]) => !work.length) ? html`<div class="group is-sub"><strong role="heading" aria-level="2">Nothing here answers ${planned.every(([, work]) => !work.length) ? 'them' : `the other ${planned.filter(([, work]) => !work.length).length}`}</strong></div>${planned.filter(([, work]) => !work.length).map(([r]) => rivalCard(r, fresh(r)))}` : ''}
        ${VERDICTS.slice(1).filter((v) => by(v).length).map((v) => html`<details class="more band" id="rivals-${v}"><summary><strong>${{ socket: plural(by(v).length, 'socket'), ignore: `${by(v).length} ignored`, unjudged: `${by(v).length} not judged` }[v]}</strong><small>${sentence(MEANS[v])}</small></summary>${by(v).map((r) => rivalCard(r, false))}</details>`)}</div></section>` : ''}</div>` : row.scanned === null ? html`<div class="panel empty"><strong>Nobody has searched yet</strong>A session can do it, and the next record will show what it finds.<p><button type="button" class="tool is-main" id="copy-search" data-copy="Search for projects and companies that do the same job as ${id}${p?.description ? ` (${p.description})` : ''}. Give each a verdict, threat, socket or ignore, with the reason, and add them to the market record." data-done="Copied. Paste it into a session">Copy the request</button></p></div>` : empty('No rivals found', 'The last search found nobody who does this job.')}`;
};
show.finding = (m, now, [, id, project, rival]) => {
  if (!m.market) return noRecord(m);
  const w = m.market.work.find((one) => one.id === id), back = html`<a href="${to('market')}">Market</a>`;
  // A notification can be opened long after it was shown. Who it was about is still worth a look.
  const about = !w && m.market.rivals.find((r) => r.project === project && r.id === rival);
  if (!w) return html`${head('This finding is no longer in the record', about ? `${about.name} is ${about.verdict === 'threat' ? 'still a threat' : 'no longer a threat'} to ${project}.` : 'Its work may be done, or it may have been put in other words.', back)}<p>${about ? html`<a class="tool" href="${to('rivals', project, rival)}">Look at ${about.name}</a> ` : ''}<a class="tool" href="${to('market', 'feed')}">See everything that was found</a></p>`;
  const rivals = w.rivals.map((r) => m.market.rivals.find((one) => one.id === r.id && one.project === w.project) || { ...(m.market.rivals.find((one) => one.id === r.id) || { ...r, owner: '', verdict: 'unjudged', why: '' }), away: m.market.rivals.find((one) => one.id === r.id)?.project }).filter((r) => r.id), lost = w.competitors.filter((one) => !rivals.some((r) => r.id === one));
  // The same trail for every finding: what was found, what it puts in doubt, the work, and where that lands.
  const all = m.market.work, before = (w.after || []).map((one) => all.find((o) => o.id === one && o.project === w.project)).filter(Boolean), then = all.filter((o) => o.project === w.project && o.after?.includes(w.id)), go = (o) => html`<a class="link" href="${to('finding', o.id)}">${o.ask || o.title}</a>`;
  const shares = (o) => [...w.items.filter((i) => o.items.some((one) => one.id === i.id)).map((i) => i.item?.title || i.id), ...(w.plan && o.plan === w.plan ? [w.plan] : [])], near = all.filter((o) => o !== w && o.project === w.project && shares(o).length), few = rivals.length < 3, noted = !w.operator && w.detail && w.detail.length <= 320;
  // Work that cannot go on says what it waits for, with that step ready to paste.
  const stuck = (item) => ['blocked', 'waiting'].includes(item.status) && item.result, owed = (item) => item.status === 'waiting' && m.decisions.find((d) => d.project === w.project && d.title === item.title);
  const line = (r) => html`<li><span class="verdict is-${r.verdict}">${icon(r.verdict)}</span><span><a class="link" href="${to('rivals', r.away || w.project, r.id)}">${r.name}</a><small>${WORDS[r.verdict]}${r.away ? ` for ${r.away}` : ''}${facts(r) ? ` · ${facts(r)}` : ''}</small>${r.why ? html`<p>${sentence(r.why)}</p>` : ''}</span></li>`;
  // The finding itself comes first, as a plain fact; the rivals are its evidence, by project.
  const homes = [...new Set(rivals.map((r) => r.away || ''))].sort(), states = !w.operator && !w.claim;
  const strip = homes.map((away) => html`${homes.length > 1 ? html`<small>For ${away || w.project}</small>` : ''}<ul class="evidence">${rivals.filter((r) => (r.away || '') === away).map((r) => html`<li title="${WORDS[r.verdict]}"><span class="verdict is-${r.verdict}">${icon(r.verdict)}</span><a class="link" href="${to('rivals', r.away || w.project, r.id)}">${r.name}</a></li>`)}</ul>`);
  // A claim that another finding puts in doubt, by way of the same rival, is part of this one's story.
  const doubts = w.claim ? [] : all.filter((o) => o !== w && o.claim && o.project === w.project && o.rivals.some((r) => w.rivals.some((one) => one.id === r.id)));
  const found = html`${states ? html`<p class="fact">${w.why}</p>` : ''}${!rivals.length ? html`<p class="muted">It comes from the project itself, not from a rival.</p>` : few ? html`<ul>${rivals.map(line)}</ul>` : html`${strip}<button type="button" class="go" data-jump="behind">See why each one matters</button>`}
    ${w.claim ? '' : html`<div class="stake"><small>What it puts in doubt</small>${doubts.length ? doubts.map((o) => html`<p>“${o.claim.says}” <small>${STANDING[o.claim.standing][1]}. <a class="link" href="${to('finding', o.id)}">See that finding</a></small></p>`) : html`<p>None of the claims recorded for ${w.project}</p>`}</div>`}`;
  const held = w.items.every((i) => i.item && stuck(i.item)) ? w.items : [];
  const step = (name, inside, here) => html`<li class="${here ? 'is-here' : ''}"><h2>${name}${here ? html`<small>${LEVEL[w.impact]}</small>` : ''}</h2>${inside}</li>`;
  return html`${head(w.ask || w.title, states ? '' : w.why, html`${back} / <a href="${to('rivals', w.project)}">${w.project}</a>`)}
    ${w.operator ? html`<section class="panel answers"><h2>${icon('needs')}Your answer is needed</h2>${answers(w)}</section>` : ''}
    ${w.claim ? html`<section class="panel doubt is-${w.claim.standing}"><div><h2><span>${w.project} says</span>${badge(...STANDING[w.claim.standing])}</h2><p>${w.claim.says}</p>${w.claim.words?.length ? html`<ul>${w.claim.words.map((o) => html`<li><q>${o.text}</q><code>${o.file}</code></li>`)}</ul>` : ''}</div>
      <div class="found"><h2>What was found</h2>${found}</div>${w.claim.instead ? html`<div class="instead"><span><h2>Say this instead</h2><b>${w.claim.instead}</b></span><button type="button" class="tool" id="copy-instead" data-copy="${w.claim.instead}" data-done="Copied">Copy</button></div>` : ''}</section>` : ''}
    <ol class="panel trail${w.claim ? ' is-two' : ''}">
      ${w.claim ? '' : step('What was found', found)}
      ${step('What to do', html`${w.operator ? html`<b>${w.title}</b>` : ''}${held.map((i) => html`<div class="held"><b>First, to get it moving again</b><p>${i.item.result}</p><button type="button" class="tool" id="copy-step-${i.id}" data-copy="${`${w.project}: “${i.item.title}” is ${i.item.status === 'blocked' ? 'blocked' : 'waiting on me'}. ${i.item.result}\nHelp me get it going again. A finding needs it: ${w.title}. ${w.why}`}" data-done="Copied. Paste it into a session">Copy this step</button></div>`)}${held.length ? html`<b>Then</b>` : ''}${noted ? html`<p>${w.detail}</p>` : w.operator ? '' : html`<b>${w.title}</b>`}${before.length ? html`<p><small>Has to wait for</small>${before.map(go)}</p>` : ''}${then.length ? html`<p><small>Makes way for</small>${then.map(go)}</p>` : ''}`, true)}
      ${step('Where it lands', html`${w.items.length ? html`<small>On ${w.project}'s roadmap</small><ul class="lands">${w.items.map((i) => html`<li class="is-${i.item?.status}">${i.item ? html`${icon(i.item.status)}<span><a class="link" href="${to('project', w.project, i.id)}">${i.item.title}</a><small>${stand({ items: [i] })[1]}${!held.length && stuck(i.item) ? `. ${sentence(i.item.result)}` : ''}</small>${owed(i.item) ? html`<a class="tool" href="${to('decision', owed(i.item).id)}">Go to the question</a>` : ''}</span>` : html`${icon('unknown')}<span>${i.id}<small>${BOARD[w.board]}</small></span>`}</li>`)}</ul>` : html`<div class="unplanned">${icon('todo')}<span><b>On no roadmap yet</b><button type="button" class="tool" id="copy-item" data-copy="${[`Add this to the roadmap of ${w.project}: ${w.title}.`, `Why: ${w.why}`, w.detail && `What to do: ${w.detail}`, before.length && `It has to wait for: ${before.map((o) => o.title).join('; ')}.`, w.plan && `It changes ${[...new Set([w.plan, ...(w.claim?.words || []).map((o) => o.file)])].join(' and ')}.`].filter(Boolean).join('\n')}" data-done="Copied. Paste it into a session">Copy as a roadmap item</button></span></div>`}${w.plan ? html`<p><small>In the plan</small><button type="button" class="place" data-copy="${w.plan}" data-done="Copied"><code>${w.plan}</code> <small data-say>Copy</small></button>${[...new Set((w.claim?.words || []).map((o) => o.file))].filter((f) => f !== w.plan).map((f) => html`<small>Also says it</small><button type="button" class="place" data-copy="${f}" data-done="Copied"><code>${f}</code> <small data-say>Copy</small></button>`)}</p>` : ''}`)}</ol>
    ${rivals.length && !few ? html`<section id="behind" tabindex="-1">${title('The rivals behind it', String(rivals.length))}${list('rivalry', ['Rival', 'Verdict', 'Why'], rivals.map((r) => rivalRow(r, w.project)))}</section>` : ''}${lost.length ? html`<p class="notice">${icon('unknown')}<span>It also names ${lost.join(', ')}, of which the record says nothing more.</span></p>` : ''}
    ${near.length ? html`<section>${title(`Other findings on the same ${w.plan && near.some((o) => o.plan === w.plan) ? 'plan' : 'roadmap item'}`, String(near.length))}${list('beside', ['Finding', 'What they share', 'State'], near.map((o) => { const [state, words] = stand(o); return html`<a class="row" href="${to('finding', o.id)}" data-row><h3>${o.ask || o.title}</h3><small>${shares(o).join(', ')}</small><span class="state is-${state}">${icon(state)}${words}</span></a>`; }))}</section>` : ''}
    ${w.detail && !noted ? html`<section class="panel"><details class="more" id="finding-note"><summary>The full note, as it was written</summary><p class="prose">${w.detail}</p></details></section>` : ''}`;
};
show.shots = (m, now) => {
  const all = m.shots;
  return html`${head('Before and after', 'What the loops changed on screen, newest first. Drag the divider, or use the arrow keys.')}${all.length ? html`<div class="shots">${all.slice(0, 40).map((s) => shot(s, now, html`${s.loop ? html`<a class="link" href="${to('loop', s.loop, s.stage || '')}">${s.title}</a>` : s.title} · ${s.project}`))}</div>` : empty('No shots yet', html`A loop adds one with <code>chief track shot</code>.`)}`;
};
show.history = (m, now) => {
  const all = m.loops.filter((l) => l.group === 'ended'), past = m.past, scored = all.some((l) => l.rounds.some((r) => r.score !== null));
  const recent = m.happened.slice(0, 80), week = m.happened.filter((e) => now - e.at < 7 * DAY && e.round);
  return html`${head('What happened', week.length ? `${plural(week.length, 'round')} in the last 7 days. ${week.filter((e) => hit(e.round)).length} met the bar and ${week.filter((e) => e.round.blockers).length} found a blocker.` : 'Rounds and finished loops, latest first.')}${recent.length ? html`<section>${feed(recent, now, true)}${m.happened.length > 80 ? html`<p class="faint" style="margin-top:8px">The latest 80 of ${m.happened.length}.</p>` : ''}</section>` : ''}${all.length ? html`<section>${title('Finished loops', String(all.length))}${list(scored ? 'past scored' : 'past', ['Loop', 'Project', 'Rounds', ...(scored ? ['Last score'] : []), 'Result', 'Ended'], all.map((l) => html`<a class="row" href="${to('loop', l.id)}" data-row><div class="clip"><h3 class="clip">${l.title}</h3><small class="clip">${l.summary}</small></div><span class="clip muted">${l.project}</span><span class="num muted">${l.rounds.length || l.round ? plural(l.rounds.length || l.round, 'round') : 'Not given'}</span>${scored ? html`<span class="num muted">${l.rounds.findLast((r) => r.score !== null)?.score ?? 'Not scored'}</span>` : ''}${badge(l.status)}<span class="num muted">${short(l.updated, now)}</span></a>`))}</section>` : empty('Nothing has finished yet', 'A loop moves here when it completes or is stopped.')}
    ${past.length ? html`<section style="margin-top:28px">${title('Earlier campaigns', String(past.length))}${list('plain', ['Campaign', 'Project', 'Result', ''], past.map((g) => html`<div class="row"><div class="clip"><h3 class="clip">${g.title}</h3><small class="clip">${g.summary}</small></div><span class="clip muted">${g.project}</span><span class="muted">${sentence(g.status)}</span><span></span></div>`))}</section>` : ''}`;
};
show.library = (m) => {
  const block = (name, note, rows) => (rows.length ? html`<section>${title(name, note)}<div class="panel list library">${rows.map((r) => { const url = link(r.url); return html`<div class="row"><div><h3>${url ? html`<a class="link" href="${url}" target="_blank" rel="noreferrer">${r.title || r.name}</a>` : r.title || r.name}</h3><small>${r.summary || r.description || ''}</small></div><small>${[r.project, r.status === 'proposed' ? '' : sentence(String(r.proposalOutcome || r.status || '').replace(/-/g, ' '))].filter(Boolean).join(' · ')}</small></div>`; })}</div></section>` : '');
  const parts = [block('Proposed loops', 'None starts without your approval. To start one, name it in any session', m.proposed), block('Research', '', m.research), block('Ideas', '', m.ideas), block('Alternatives', '', m.competitors)].filter(Boolean);
  return html`${head('Library', 'Loops you could start next, and what was read along the way.')}${parts.length ? parts : empty('The library is empty', 'Proposed loops and research come from the private workspace named in the configuration.')}`;
};
const bare = (s, m) => s.ok && !m.projects.length && (s.kind === 'git-workspace' || s.id === 'observer-git');
const said = (s, m) => {
  if (bare(s, m)) return html`No repositories yet. <a class="link" href="${to('loops')}">Add one</a>`;
  const message = tilde(s.message || '').replace(/^the adapter failed: /, ''), place = message.match(/[~/]\S*[^\s:;,.']/)?.[0];
  // Only a path the message puts in quotes is whole for certain, and only a whole one goes into a command.
  const denied = /permission denied/i.test(message) && String(s.message).match(/'(\/[^']+)'/)?.[1];
  if (denied) return html`Permission denied on ${tilde(denied)}, so ${s.name} are missing here. If the folder is yours, this opens it to you again:<span class="fix"><code>chmod -R u+rX ${/^[\w./-]+$/.test(denied) ? tilde(denied) : quote(denied)}</code><button type="button" id="fix-${s.id}" data-copy="chmod -R u+rX ${quote(denied)}">Copy</button></span>`;
  if (s.status === 'unavailable' && place && /not found|^no /i.test(message)) return `Looked in ${place}`;
  return sentence(message) || (s.kind === 'git-workspace' || s.id === 'observer-git' ? plural(m.projects.length, 'repository', 'repositories') : s.ok ? 'Read in full' : 'No reason given');
};
show.sources = (m, now) => {
  // A tool that left nothing on this machine is not a source that failed.
  const none = m.sources.filter((s) => s.status === 'unavailable' || bare(s, m)), bad = m.sources.filter((s) => !s.ok && !none.includes(s)), good = m.sources.filter((s) => s.ok && !none.includes(s));
  const rows = (all) => all.map((s) => html`<div class="row"><div>${none.includes(s) ? badge('todo', 'Nothing yet') : s.ok ? badge('passed', 'Read') : badge(s.status === 'degraded' ? 'waiting' : 'failed', { degraded: 'Partly read', missing: 'Not found', failed: 'Could not be read' }[s.status] || sentence(s.status))}</div><div><h3>${s.name}</h3>${s.location.includes('/') ? html`<small class="clip" title="${s.location}">${tilde(s.location).split('/').length > 5 ? `…/${s.location.split('/').slice(-4).join('/')}` : tilde(s.location)}</small>` : ''}</div><div>${String(s.message).startsWith('invalid:') ? plain(s.message) : html`<small>${said(s, m)}</small>`}</div></div>`);
  const group = (name, all, note) => (all.length ? html`<div class="group"><strong role="heading" aria-level="2">${name}</strong><b class="num">${all.length}</b>${note ? html`<small>${note}</small>` : ''}</div>${rows(all)}` : '');
  const says = bad.length === 1 && bad[0].status !== 'degraded' ? `${bad[0].name} could not be read` : bad.length ? `${bad.length} of ${plural(m.sources.length, 'source')} not fully read` : !good.length ? 'Nothing to read yet' : none.length ? `${plural(good.length, 'source')} read, ${none.length} not used yet` : 'Every source was read';
  return html`${head(says, `Chief reads these and writes to none of them. Last read ${ago(m.collected, now).toLowerCase()}.`, '', m.loops.length ? '' : html` <a class="link" href="${to('loops')}">Set up a loop →</a>`)}${bad.length ? html`<section>${title('Needs a look', 'Chief keeps trying by itself.')}<div class="faults">${list('sources', ['State', 'Source', 'What Chief found'], rows(bad))}</div></section>` : ''}${good.length || none.length ? html`<section>${list('sources', ['State', 'Source', 'What Chief found'], html`${group('Read in full', good)}${group('Nothing there yet', none, 'A tool you do not use needs nothing. Each is picked up once you do.')}`)}</section>` : ''}`;
};

/* Everything a word matches, whatever screen it was typed on */
show.find = (m) => {
  const has = (...values) => values.join(' ').toLowerCase().includes(page.query), hits = (name, all) => (all.length ? html`<section>${title(name, String(all.length))}<div class="panel list found">${all.slice(0, 12).map(([href, text, note, state]) => html`<a class="row" href="${href}" data-row><h3 class="clip">${text}</h3><small class="clip">${note}</small>${state || html`<span></span>`}</a>`)}</div></section>` : '');
  const exact = m.projects.filter((p) => p.name.toLowerCase().startsWith(page.query)).map((p) => [to('project', p.id), p.name, p.description]);
  const parts = [
    hits('Projects', exact),
    hits('Rivals', (m.market?.rivals || []).filter((r) => has(r.name, r.owner, r.about)).map((r) => [to('rivals', r.project), r.name, `${r.project} · ${sentence(r.why)}`, html`<span class="verdict is-${r.verdict}">${icon(r.verdict)}${WORDS[r.verdict]}</span>`])),
    hits('Loops', m.loops.filter((l) => has(l.title, l.project, l.step, l.harness)).map((l) => [to('loop', l.id), l.title, [l.project, l.step].filter(Boolean).join(' · '), badge(l.group === 'ended' ? l.status : l.group)])),
    hits('Decisions', m.decisions.filter((d) => has(d.title, d.question, d.project)).map((d) => [to('decision', d.id), d.title, d.project, badge('needs')])),
    hits('Stages and roadmap items', [...m.loops.filter((l) => l.kind === 'run').flatMap((l) => stagesOf(l).map((s) => [to('loop', l.id, s.id), s, l.title])), ...m.projects.flatMap((p) => p.items.map((s) => [to('project', p.id, s.id), s, p.name]))].filter(([, s]) => has(s.id, s.title)).map(([href, s, from]) => [href, s.title, from, badge(s.status)])),
    hits('Projects', m.projects.filter((p) => !exact.length && has(p.name, p.description)).map((p) => [to('project', p.id), p.name, p.description])),
    hits('Sessions', m.sessions.filter((s) => has(s.title, s.project, s.branch, s.provider)).map((s) => [s.loop || s.likely ? to('loop', s.loop || s.likely) : to('sessions'), s.title, [tool(s.provider), s.project].filter(Boolean).join(' · '), badge(s.status)])),
    hits('Library and sources', [...[...m.proposed, ...m.research, ...m.ideas, ...(m.market ? [] : m.competitors)].filter((r) => has(r.title, r.name, r.project, r.summary)).map((r) => [to('library'), r.title || r.name, r.project || '']), ...m.sources.filter((s) => has(s.name, s.location)).map((s) => [to('sources'), s.name, s.location])]),
  ].filter(Boolean);
  return html`${head(`Results for “${page.query}”`, parts.length ? 'Enter opens the first one. Esc goes back.' : '')}${parts.length ? parts : empty('Nothing matches', 'Try part of a project, a rival, a roadmap item or a loop.')}`;
};

const VIEWS = [['loops', 'Loops', (m) => m.loops.filter((l) => l.group !== 'ended').length], ['decisions', 'Decisions', (m) => m.decisions.length], ['sessions', 'Sessions', (m) => m.sessions.length], ['projects', 'Projects', (m) => m.projects.length], ['market', 'Market', (m) => m.market?.work.filter((w) => w.operator).length || 0], ['shots', 'Before and after', (m) => m.shots.length], null,
  ['history', 'Activity', () => 0], ['library', 'Library', (m) => m.proposed.length + m.research.length + m.ideas.length + m.competitors.length], ['sources', 'Sources', (m) => m.gaps.length]];
const INSIDE = { loop: 'loops', project: 'projects', decision: 'decisions', finding: 'market', rivals: 'market' };

/* A refresh puts new elements in the place of old ones. Whoever had one of them keeps it, at the same height: the same
   link, or a control with the same words, or else what now stands where it stood. */
const STOPS = 'a[href], button, summary, input, select, [tabindex]';
const same = (e) => [e.id, e.tagName, e.getAttribute('href'), e.getAttribute('href') ? '' : `${e.closest('details[id]')?.id} ${(e.querySelector('[data-was]') || e).dataset.was || e.textContent}`].join('|');
function swap(box, markup, moved) {
  const all = () => [...box.querySelectorAll(STOPS)], old = moved ? [] : all(), focused = old.indexOf(document.activeElement), first = focused >= 0 ? focused : scrollY ? old.findIndex((e) => e.getBoundingClientRect().top >= 0) : -1, held = old[first], key = held && same(held), nth = held && old.filter((e) => same(e) === key).indexOf(held), top = held?.getBoundingClientRect().top, scrolled = scrollY;
  redraw(box, markup, !moved);
  return () => {
    if (!held) return;
    const now = all(), alike = now.filter((e) => same(e) === key), next = alike[nth] || alike[0] || now[Math.min(first, now.length - 1)];
    if (focused >= 0) (next || box).focus({ preventScroll: true });
    if (scrolled && alike.length) scrollBy({ top: next.getBoundingClientRect().top - top, behavior: 'instant' });
  };
}

const retry = html`<button type="button" class="tool" data-retry>Try now</button>`;

/* Drawing. Focus, open lists, dividers and a video that plays outlive a refresh, which can come at any moment. */
function draw(moved) {
  const parts = route(), now = Date.now(), m = page.model, at = INSIDE[parts[0]] || parts[0], chosen = VIEWS.find((v) => v?.[0] === at) || VIEWS[0], view = page.query ? 'find' : INSIDE[parts[0]] ? parts[0] : chosen[0], content = $('#content');
  const views = VIEWS.map((v) => (v ? html`<a href="${to(v[0])}" ${v === chosen && (m || parts[0]) ? html`aria-current="page"` : ''}>${v[1]}${m && v[2](m) ? html`<b class="${v[0] === 'decisions' || (v[0] === 'sources' && m.gaps.length) ? 'hot' : ''}">${v[2](m)}</b>` : ''}</a>` : html`<hr>`).markup).join('') + (m?.links.some((l) => link(l.url)) ? html`<hr>${m.links.filter((l) => link(l.url)).map((l) => html`<a href="${link(l.url)}" target="_blank" rel="noreferrer" title="${l.name}"><span class="clip">${l.name}</span><b aria-hidden="true">↗</b></a>`)}`.markup : '');
  if (views !== page.views) swap($('#nav'), page.views = views)();
  const line = lost(m, now).markup || '', news = line && !$('#lost').innerHTML;
  if (line !== page.line) swap($('#lost'), page.line = line)();
  if (news) setTimeout(() => { const at = document.activeElement; if (at.closest('#content') && at.id !== 'content') (at.closest('.row') || at).scrollIntoView({ block: 'nearest' }); });
  const nav = $('#nav'), here = $('#nav a[aria-current]');
  const edges = () => { nav.dataset.edge = `${nav.scrollLeft > 4 ? 'l' : ''}${nav.scrollLeft < nav.scrollWidth - nav.clientWidth - 4 ? 'r' : ''}`; };
  nav.onscroll = edges;
  if (here && page.shown !== here.hash) nav.scrollLeft = here.offsetLeft - nav.offsetLeft - (nav.clientWidth - here.offsetWidth) / 2;
  page.shown = m && here?.hash;
  edges();
  const broken = m && (at === 'market' || parts[0] === 'project') && breakage(m), held = broken?.held;
  $('#link').innerHTML = html`<i class="link-dot ${page.live && m && !held && !stale(m, now) ? '' : !m && !page.error ? 'idle' : 'off'}"></i>${!m ? (page.error ? 'Not connected' : 'Connecting') : !page.live ? 'Reconnecting' : held ? `Market from ${ago(held, now).toLowerCase()}` : `Read ${ago(m.collected, now).toLowerCase()}`}`.markup;
  if (!m) {
    const settle = swap(content, (page.error ? page.error !== 'unavailable' ? html`${head('Chief answered with an error', '')}${empty(page.error, html`It is running and could not give its last reading. This page asks again every 30 seconds.<br>${retry}`)}` : html`${head('Chief is not answering', '')}${empty('It is not running', API ? 'Chief starts it again by itself, which can take half a minute.' : html`Start it from the chief folder with <code>npm run chiefd</code>, and this page connects by itself.<br><button type="button" class="tool" data-copy="npm run chiefd">Copy the command</button> ${retry}`)}` : html`<div aria-label="Loading" role="status">${head('Reading your workspace', '')}${Array(6).fill(html`<div class="ghost"></div>`)}</div>`).markup);
    settle();
    return;
  }
  const old = stale(m, now);
  page.notice = at === 'sources' ? '' : page.began && m.loops.length ? html`<p class="notice is-good">${badge('passed', 'It is running')}<span>${m.loops[0].title} is your first loop. Open it to follow every round.</span></p>` : m.failed ? html`<p class="notice">${badge('failed', 'Not read')}<span>The last reading failed, so this may be out of date. ${m.failed}</span></p>` : old && page.live ? html`<p class="notice">${badge('quiet', 'Out of date')}<span>Everything here was read ${ago(m.collected, now)}, on ${when(m.collected)}.</span></p>` : '';
  if (held || (broken && parts[0] === 'project')) page.notice = html`${m.failed ? page.notice : ''}<div class="notice is-held">${badge('failed', held ? 'Newest market record not used' : 'Its rivals are not shown')}<div><b>${broken.what}.</b> ${broken.rule} ${held ? `Until then you see the record from ${ago(held, now).toLowerCase()}.` : 'The market record could not be read.'}${held && old && page.live && !m.failed ? ` All else was read ${ago(m.collected, now)}.` : ''}<div class="ways">${broken.repair}<details id="held-where"><summary>Where it is</summary><code>${broken.place}</code><br>${broken.code}</details></div></div></div>`;
  const next = show[view](m, now, parts).markup;
  document.title = `${m.decisions.length ? `(${m.decisions.length}) ` : ''}${parts[0] === 'rivals' && parts[1] ? `${parts[1]} · ` : parts[0] === 'finding' && m.market ? ((w) => (w ? `${w.ask || w.title} · ` : ''))(m.market.work.find((w) => w.id === parts[1])) : ''}${chosen[1]} · Chief`;
  if (!moved && (next === page.drawn || content.contains(document.fullscreenElement))) return;
  page.drawn = next;
  const open = moved ? null : new Map([...content.querySelectorAll('details[id]')].map((d) => [d.id, d.open])), slid = moved ? [] : [...content.querySelectorAll('.frame input')].map((i) => i.value), side = content.querySelector('.side')?.scrollTop;
  const settle = swap(content, next, moved);
  content.querySelectorAll('details[id]').forEach((d) => { if (open?.has(d.id)) d.open = open.get(d.id); });
  content.querySelectorAll('.frame input').forEach((input, i) => { if (slid[i]) { input.value = slid[i]; input.parentElement.style.setProperty('--at', `${slid[i]}%`); } });
  if (!moved && side) content.querySelector('.side').scrollTop = side;
  settle();
}

/* One line at the foot of every screen while Chief does not answer, and then what is new since. A moment's silence is none. */
const gone = () => { page.live = false; page.back = null; if (page.lost || !page.model) return; page.lost = Date.now(); page.had = page.model; setTimeout(draw, 4e3); };
const again = () => { page.live = true; if (page.lost && Date.now() - page.lost > 4e3) { page.back = page.had; setTimeout(leave, 30e3); } page.lost = 0; };
// Its news leaves by itself, but not from under a hand.
const leave = () => { if ($('#lost').matches(':hover, :focus-within')) setTimeout(leave, 5e3); else if (page.back) { page.back = null; draw(); } };
const lost = (m, now) => {
  const age = m ? ` What you see was read ${ago(m.collected, now).toLowerCase()}.` : '';
  if (!m) return html``;
  if (page.lost) return now - page.lost < 4e3 ? html`` : html`<i class="link-dot off"></i><span><b>Chief ${page.error.startsWith('Error') ? 'answers with an error' : 'stopped answering'} ${page.error.startsWith('Error') ? 'since' : 'at'} ${new Date(page.lost).toLocaleTimeString([], { hour: 'numeric', minute: '2-digit' })}.</b>${age}</span>${retry}`;
  if (!page.back) return html``;
  const ids = (one) => one.decisions.map((d) => d.id), less = (a, b) => a.filter((id) => !b.includes(id)).length, old = page.back.market, moved = m.market && old ? changes(m.market, digest(old.record, 0)) : [], count = (of) => moved.reduce((n, c) => n + of(c), 0);
  const told = [[count((c) => c.threats.length + c.work.length), (n) => html`<a href="${to('market', 'feed')}">${plural(n, 'finding')} new</a>`], [less(ids(m), ids(page.back)), (n) => html`<a href="${to('decisions')}">${plural(n, 'decision')} for you</a>`], [count((c) => c.gone), (n) => `${n} no longer a threat`], [count((c) => c.done), (n) => `${plural(n, 'finding')} gone`], [less(ids(page.back), ids(m)), (n) => `${plural(n, 'decision')} settled`], [count((c) => c.pressed.length + c.others + c.waiting + c.dropped), (n) => `${plural(n, 'other change')}`]].filter(([n]) => n).map(([n, say], i) => html`${i ? ', ' : ''}${say(n)}`);
  return html`<i class="link-dot"></i><span><b>Chief is back.</b> ${told.length ? html`Since it went: ${told}.` : `No finding or decision changed while it was away.`}</span><button type="button" class="tool" data-shut>Close</button>`;
};

// What is new counts from the first reading, whichever page is open then.
const refresh = () => { page.model = build(page.snapshot); const { market } = page.model; if (market && !readable(seenMarket(market))) seenMarket(market, Date.now(), true); dispatchEvent(new CustomEvent('chief:model', { detail: page.model })); draw(); };
async function load() {
  let said = 'unavailable';
  for (const url of [`${API}api/v1/snapshot`, 'snapshot.json']) {
    try {
      const answer = await fetch(url, { cache: 'no-store', signal: AbortSignal.timeout?.(10e3) });
      if (!answer.ok && answer.status >= 500) said = `Error ${answer.status}`;
      if (answer.ok) { page.snapshot = await answer.json(); page.error = ''; again(); return refresh(); }
    } catch { /* the next address, then the message */ }
  }
  // The app starts chiefd beside this page, so silence at first is a start and not a fault.
  if (API && !page.model && said === 'unavailable' && performance.now() < 40e3) { setTimeout(load, 600); return; }
  page.error = said; gone(); dispatchEvent(new CustomEvent('chief:offline', { detail: said })); draw();
}
// A stream the browser gave up on stays closed, so it is opened anew. The page also asks by itself, because an open one can hang.
let events = null, open = false;
const listen = () => {
  events = new EventSource(`${API}api/v1/events`);
  events.addEventListener('snapshot.updated', load);
  events.onopen = () => { open = true; load(); };
  // A stream that ends is a reason to ask, not proof that nobody answers.
  events.onerror = () => { if (open) load(); open = false; if (events.readyState === EventSource.CLOSED) setTimeout(listen, 5e3); };
};
if (window.EventSource && (API || location.protocol.startsWith('http'))) listen();
const theme = (name) => { document.documentElement.dataset.theme = name; $('#theme').textContent = name === 'dark' ? 'Use light theme' : 'Use dark theme'; };
const dark = matchMedia('(prefers-color-scheme: dark)'), kept = (name = 'theme') => { try { return localStorage.getItem(name); } catch { return null; } };
theme(kept() || (dark.matches ? 'dark' : 'light'));
dark.addEventListener('change', () => { if (!kept()) theme(dark.matches ? 'dark' : 'light'); });
$('#theme').addEventListener('click', () => { const next = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark'; theme(next); try { localStorage.setItem('theme', next); } catch { /* only this visit then */ } });

$('#search').addEventListener('input', (event) => { page.query = event.target.value.trim().toLowerCase(); draw(true); });
$('#search').addEventListener('keydown', (event) => { if (event.key === 'Enter') $('.found a')?.click(); });
// An address can name one rival on a project's page.
const land = () => { const [at, , id] = route(), item = at === 'project' && id && document.querySelector('.item[aria-pressed="true"]'); if (item) { item.closest('details').open = true; item.focus({ preventScroll: true }); item.scrollIntoView({ block: 'center' }); return; } const rival = at === 'rivals' && id && document.getElementById(`rival-${id}`); if (!rival) return; const group = rival.closest('details'); if (group) group.open = true; rival.focus({ preventScroll: true }); rival.scrollIntoView({ block: 'center' }); };
// A click goes somewhere new, at its top. Anything else goes back: to the same height, the same open groups and the link that was followed.
const places = new Map();
// The open job lights up the claim it corrects and the rivals behind it, until another is opened.
const tie = () => { const job = document.querySelector('.job[open]'), open = job?.dataset.jobs; document.querySelectorAll('#content .no[data-jump]').forEach((one) => one.classList.toggle('is-lit', one.dataset.jump === job?.id)); document.querySelectorAll('#content [data-jobs]').forEach((one) => one.classList.toggle('is-tied', one.dataset.jobs.split(' ').includes(open))); };
// The list of work stays in view beside the rivals. One taller than the window stops where its end shows.
const stay = () => { const list = document.querySelector('.stay'); if (list) list.style.top = `${Math.min(16, innerHeight - list.offsetHeight - 16)}px`; };
new ResizeObserver(stay).observe($('#content')); addEventListener('resize', stay); addEventListener('toggle', (event) => { if (event.target.matches?.('.job')) { tie(); stay(); } }, true);
addEventListener('click', (event) => { const link = event.target.closest('a[href^="#/"]'); if (link) { places.set(location.hash, { y: scrollY, open: [...document.querySelectorAll('#content details[open][id]')].map((d) => d.id), from: link.getAttribute('href'), nth: [...document.querySelectorAll('#content a')].filter((a) => a.getAttribute('href') === link.getAttribute('href')).indexOf(link) }); places.went = true; } }, true);
$('.skip').addEventListener('click', (event) => { event.preventDefault(); $('#content').focus(); });
addEventListener('click', (event) => { if (event.target.closest('[data-retry]')) load(); });
$('#lost').addEventListener('click', (event) => { if (event.target.closest('a, [data-shut]')) { page.back = null; draw(); if (event.target.closest('[data-shut]')) $('#content').focus({ preventScroll: true }); } });
addEventListener('hashchange', () => {
  const back = places.went ? null : places.get(location.hash), filter = document.activeElement?.id.startsWith('feed-') && document.activeElement.id; places.went = false;
  if (!back && route()[0] === 'project' && route()[2]) delete page.pick[route()[1]];
  page.query = ''; page.began = false; $('#search').value = ''; draw(true);
  if (back) document.querySelectorAll('#content details[id]').forEach((d) => { d.open = back.open.includes(d.id); });
  const from = back && ((all) => all[back.nth] || all[0])([...document.querySelectorAll('#content a')].filter((a) => a.getAttribute('href') === back.from));
  (from || (filter && document.getElementById(filter)) || $('#content')).focus({ preventScroll: true }); scrollTo(0, back?.y || 0); if (!back) land();
});
addEventListener('chief:model', () => setTimeout(land), { once: true });
$('#content').addEventListener('click', (event) => {
  const range = event.target.closest('[data-range]'), stage = event.target.closest('[data-stage]'), copy = event.target.closest('[data-copy]');
  if (event.target.closest('[data-read]')) { const { key } = page.model.market; page.before = kept(key); seenMarket(page.model.market, Date.now()); draw(); if (kept(key) === page.before && $('#market-read')) $('#market-read').textContent = 'Could not be saved'; dispatchEvent(new Event('chief:seen')); $('#content').focus({ preventScroll: true }); }
  if (event.target.closest('[data-undo]')) { try { localStorage.setItem(page.model.market.key, page.before); } catch { /* nothing was kept */ } page.before = null; draw(); dispatchEvent(new Event('chief:seen')); $('#content').focus({ preventScroll: true }); }
  const say = copy?.querySelector('[data-say]') || copy;
  if (copy) document.querySelectorAll('[data-was]').forEach((one) => { one.textContent = one.dataset.was; delete one.dataset.was; });
  if (copy) navigator.clipboard.writeText(copy.dataset.copy).then(() => { const was = say.textContent; say.setAttribute('aria-live', 'polite'); say.textContent = copy.dataset.done || 'Copied'; say.dataset.was = was; setTimeout(() => { if (say.dataset.was) { say.textContent = was; delete say.dataset.was; } }, 4e3); }, () => { say.textContent = 'Select it to copy'; });
  // One that leads to several goes on to the next each time.
  const ways = event.target.closest('[data-jump]'), stops = ways?.dataset.jump.split(' ') || [], at = Number(ways?.dataset.next || 0), jump = stops.length && document.getElementById(stops[at % stops.length]);
  if (ways) ways.dataset.next = at + 1;
  if (jump) { const group = jump.closest('details'); if (group) group.open = true; (jump.querySelector('summary, a') || jump).focus({ preventScroll: true }); jump.scrollIntoView({ block: 'center' }); }
  if (range) page.range = Number(range.dataset.range);
  if (stage) page.pick[route()[1]] = stage.dataset.stage;
  // Chosen by key, the item's panel is where to read on.
  if (stage && !event.detail) setTimeout(() => document.querySelector('.side')?.focus());
  if (range || stage) draw();
  if (event.target.closest('.found a')) { page.query = ''; $('#search').value = ''; draw(true); }
});
addEventListener('click', (event) => { if ($('#key[open]') && !event.target.closest('#key')) $('#key').open = false; });
$('#content').addEventListener('input', (event) => { if (event.target.type === 'range') event.target.parentElement.style.setProperty('--at', `${event.target.value}%`); });
$('#content').addEventListener('change', (event) => { if (event.target.matches('[data-go]')) { event.target.focus(); location.hash = event.target.value; } });
$('#content').addEventListener('error', (event) => { if (event.target.tagName === 'IMG') event.target.closest('.frame').classList.add('missing'); }, true);
addEventListener('keydown', (event) => {
  if (event.metaKey || event.ctrlKey || event.altKey) return;
  const typing = event.target.matches('input[type="search"]');
  if (event.key === 'Escape' && $('#key[open]')) { $('#key').open = false; $('#key summary').focus(); return; }
  if (event.key === 'Escape') { if (typing) { const empty = !event.target.value; event.target.value = ''; page.query = ''; draw(true); if (empty) $('#content').focus(); } else if (event.target.closest('#content details.line[open]')) { const line = event.target.closest('details.line'); line.open = false; line.querySelector('summary').focus(); } else if (INSIDE[route()[0]] && places.size) history.back(); else if (INSIDE[route()[0]]) location.hash = to(INSIDE[route()[0]]); }
  if (typing) return;
  if (event.key === '/') { event.preventDefault(); $('#search').focus(); }
  if (event.key === 'j' || event.key === 'k') {
    const rows = [...document.querySelectorAll('[data-row]')].filter((r) => r.checkVisibility()), i = rows.indexOf(document.activeElement), next = rows[event.key === 'j' ? Math.min(i + 1, rows.length - 1) : Math.max(i - 1, 0)];
    next?.focus(); next?.closest('.row')?.scrollIntoView({ block: 'nearest' });
  }
});

/* One tooltip for the page: on a hover, and on focus for whoever has no pointer. */
const tip = $('#tip');
const point = (event) => {
  const on = event.target.closest?.('[data-tip]') || (event.type === 'focusin' ? event.target.querySelector?.('[data-tip]') : null);
  tip.hidden = !on?.dataset.tip;
  if (tip.hidden) return;
  tip.textContent = on.dataset.tip;
  const box = on.getBoundingClientRect(), size = tip.getBoundingClientRect(), above = box.top - size.height - 8;
  tip.style.left = `${Math.max(8, Math.min(innerWidth - size.width - 8, box.left + box.width / 2 - size.width / 2))}px`;
  tip.style.top = `${above < 8 ? box.bottom + 8 : above}px`;
};
addEventListener('pointerover', point); addEventListener('focusin', (event) => { if (event.target.id !== 'content' && event.target.matches(':focus-visible')) point(event); }); addEventListener('scroll', () => { tip.hidden = true; }, true);

draw(); load(); setInterval(load, 30e3);
