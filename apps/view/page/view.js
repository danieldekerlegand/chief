// The page: read-only, drawn from `/view` each time the host says that it changed.
import * as m from "./model.js";

const main = document.getElementById("main");
const link = document.getElementById("link");
let view = null;
let heard = null;
let problem = null;
/** Who the host took this reader for, when it refused. */
let login = null;
const NO_ANSWER = "the host did not answer";
/** The address whose item was opened. */
let arrived = null;
/** Which rows are open, so that news does not close them. */
const open = new Set();

/** An element. Text goes in as text: trackers are written by people and agents. */
function h(tag, props, ...children) {
  const svg = ["svg", "rect", "line", "text"].includes(tag);
  const node = svg ? document.createElementNS("http://www.w3.org/2000/svg", tag) : document.createElement(tag);
  for (const [key, value] of Object.entries(props ?? {})) {
    if (value === null || value === undefined || value === false) continue;
    if (key === "on") node.addEventListener(value[0], value[1]);
    else node.setAttribute(key, value === true ? "" : value);
  }
  node.append(...children.flat().filter((c) => c !== null && c !== undefined && c !== false));
  return node;
}

const now = () => Math.floor(Date.now() / 1000);
const time = (at) => h("time", at === null || at === undefined ? {} : { datetime: new Date(at * 1000).toISOString(), title: new Date(at * 1000).toLocaleString() }, m.ago(at, now()));
const chip = ({ label, tone, set }) => h("span", { class: `chip ${tone}${set ? ` ${set}` : ""}` }, label);
const repoHref = (repo, item) => `#/repo/${encodeURIComponent(repo.key)}${item?.id ? `/${encodeURIComponent(item.id)}` : ""}`;
/** A link that its whole row answers to. */
const opens = (repo, item, words) => h("a", { class: "whole", href: repoHref(repo, item) }, words);

/** Text that can be long: three lines of it, and the rest on asking. */
function long(text, id) {
  if (!text || text.length < 240) return text ? h("p", { class: "dim" }, text) : null;
  const all = open.has(id);
  const p = h("p", { class: `dim${all ? "" : " cut"}` }, text);
  return h("div", {}, p, h("button", { type: "button", "aria-expanded": String(all), on: ["click", () => { if (all) open.delete(id); else open.add(id); draw(); }] }, all ? "Show less" : "Show more"));
}

/** One bar for each round, as high as its score, against the score that passes. */
function track(item, words = false, round = 0) {
  const all = item?.rounds ?? [];
  if (!all.length) return words ? h("small", {}, round > 1 ? "Earlier scores not recorded" : "No score yet") : null;
  const rounds = all.slice(-8);
  const target = typeof item.target === "number" ? item.target : m.PASS;
  const [w, gap, high] = [7, 3, 26];
  const width = rounds.length * (w + gap) - gap;
  const y = (score) => high - (Math.max(0, Math.min(10, score ?? 0)) / 10) * high;
  const last = rounds.at(-1);
  const says = `Scores, oldest first: ${rounds.map((r) => r.score ?? "none").join(", ")}. ${target} passes.`;
  const why = `in round ${all.length}, ${m.passed(last, target) ? "passed" : last.score >= target ? "but not clean" : `needs ${target}`}`;
  return h("span", { class: "track" },
    h("svg", { viewBox: `0 0 ${width + 8} ${high}`, width: width + 8, height: high, role: "img", "aria-label": says },
      ...rounds.map((r, i) => h("rect", { x: 4 + i * (w + gap), y: Math.min(y(r.score), high - 2), width: w, height: Math.max(2, high - y(r.score)), rx: 2, class: m.passed(r, target) ? "pass" : r.score >= target ? "near" : "miss" })),
      h("line", { x1: 0, x2: width + 8, y1: y(target), y2: y(target) })),
    h("b", { "aria-hidden": "true" }, String(last.score ?? "–")),
    words ? h("small", {}, why) : null);
}

function meter(p) {
  if (!p.total) return null;
  const parts = m.PARTS.filter(([k]) => p[k]);
  const bar = h("div", { class: "meter", role: "img", "aria-label": parts.map(([k, word]) => `${word}: ${p[k]}`).join(", ") },
    ...parts.map(([k]) => h("i", { class: k })));
  // Set here because the page's policy allows no style attribute.
  [...bar.children].forEach((part, i) => { part.style.flexGrow = p[parts[i][0]]; });
  return bar;
}

const legend = () => h("p", { class: "legend" }, ...m.PARTS.map(([k, word]) => h("span", {}, h("i", { class: k }), word)));

function section(title, note, ...body) {
  return h("section", { id: title === "Waiting for you" ? "waiting" : title.toLowerCase().replaceAll(" ", "-") }, h("div", { class: "head" }, h("h2", {}, title), note ? h("p", {}, note) : null), ...body);
}

const askRow = (a, inRepo) => h("li", {},
  h("div", {}, inRepo && a.kind === "Decision" ? null : h("p", { class: "over" }, inRepo ? a.kind : `${m.shortName(a.repo.key)}${a.kind === "Decision" ? "" : `, ${a.kind.toLowerCase()}`}`), h("h3", {}, inRepo ? a.title : opens(a.repo, a.item, a.title)), a.detail && a.detail !== a.title ? h("p", { class: "dim" }, a.detail) : a.detail ? null : h("p", { class: "dim" }, "The roadmap gives no details.")),
  h("p", { class: "where" }, h("span", {}, a.where), inRepo && (a.item?.note || a.item?.rounds?.length) ? h("a", { href: repoHref(a.repo, a.item) }, "See it below") : null, a.at !== null ? h("span", { class: "dim" }, a.kind === "Decision" ? "Asked " : "Since ", time(a.at)) : a.copy ? h("span", { class: "dim" }, a.copy) : null));
const asked = (asks, inRepo) => (asks.length ? section("Waiting for you", null, h("ul", { class: inRepo ? "asks" : "asks linked" }, ...asks.map((a) => askRow(a, inRepo)))) : null);

function loopRow({ repo, loop, state, item, at }, inRepo) {
  const facts = m.doing(loop, item);
  return h("li", { class: "loop" },
    h("div", { class: "what" },
      h("p", { class: "over" }, inRepo ? loop.id : m.shortName(repo.key)),
      h("h3", {}, inRepo ? loop.title ?? loop.id : opens(repo, item, loop.title ?? loop.id)),
      item ? h("p", { class: "on" }, item.title ?? item.id) : null,
      item?.status === "blocked" ? h("p", { class: "held" }, m.reason(item)) : null,
      inRepo ? long(loop.summary, `${repo.key} loop ${loop.id}`) : loop.summary ? h("p", { class: "dim" }, loop.summary) : null),
    h("div", { class: "how" }, track(item, true, loop.round), facts ? h("p", {}, facts) : null),
    h("div", { class: "state" }, chip(state), h("p", { class: "dim by" }, state.label.startsWith("No update") ? null : h("span", {}, "Updated ", time(at)), " ", h("span", {}, [loop.harness, loop.machine].filter(Boolean).join(", ") || m.origin(loop.source)))));
}

function overview() {
  const t = now();
  const words = m.headline(view, t).map(({ to, tone, text }) => {
    const say = text.replace(" ", "\u00a0");
    if (!to) return h("span", { class: tone }, say);
    return h("a", { class: tone, href: "#/", on: ["click", (e) => {
      e.preventDefault();
      const at = document.getElementById(to);
      at.scrollIntoView();
      at.querySelector("a")?.focus({ preventScroll: true });
    }] }, say);
  });
  const asks = m.waiting(view);
  const all = m.loops(view, t);
  const current = all.filter((l) => l.state.tone !== "done" && l.loop.status !== "cancelled");
  const over = all.length - current.length;
  const repos = [...view.repos].sort((a, b) => (m.changed(b) ?? 0) - (m.changed(a) ?? 0));
  const away = view.machines.filter((x) => !x.live);
  const quiet = all.filter(m.wentQuiet);
  // Those of the quiet loops are named with them.
  const told = new Set(quiet.slice(0, 3).map((l) => l.item));
  const held = view.repos.map((r) => [r, (r.tracker?.items ?? []).filter((i) => i.status === "blocked" && !told.has(i)).length]).filter(([, k]) => k);
  const also = quiet.slice(0, 3).some((l) => l.item?.status === "blocked") ? "other " : "";
  const running = all.filter((l) => l.state.tone === "active");
  const names = [...running.slice(0, 3).map((l) => h("a", { href: repoHref(l.repo) }, m.short(l.loop.title ?? l.loop.id))), ...(running.length > 3 ? [`${running.length - 3} more`] : [])];
  const last = all.filter((l) => l.state.tone === "done").sort((a, b) => (b.at ?? 0) - (a.at ?? 0));
  const inRepo = (l) => h("a", { href: repoHref(l.repo) }, m.shortName(l.repo.key));
  return [
    h("h1", {}, ...words.flatMap((w) => [w, " "])),
    running.length || quiet.length || away.length || held.length ? h("ul", { class: "news" },
      names.length ? h("li", {}, ...names.flatMap((n, i) => [i ? (i === names.length - 1 ? " and " : ", ") : "", n]), names.length === 1 ? " is running" : " are running") : null,
      ...quiet.slice(0, 3).map((l) => h("li", {}, h("a", { href: repoHref(l.repo) }, m.short(l.loop.title ?? l.loop.id)), l.at === null ? " has not said when it last did anything" : ` went quiet ${m.ago(l.at, t)}`, l.item?.status === "blocked" ? ", and its item is blocked" : "")),
      ...away.map((x) => {
        const held = view.repos.filter((r) => m.silent(r, view.machines).includes(x)).map((r) => m.shortName(r.key));
        return h("li", {}, h("a", { href: "#/machines" }, x.name), ` is not answering${held.length ? `, so ${held.join(" and ")} may be out of date` : ""}`);
      }),
      held.length ? h("li", { class: "held" }, `${m.count(held.reduce((n, [, k]) => n + k, 0), `${also}item is`, `${also}items are`)} blocked, in `, ...held.flatMap(([repo, k], n) => [n ? (n === held.length - 1 ? " and " : ", ") : "", h("a", { href: repoHref(repo) }, m.shortName(repo.key))])) : null) : null,
    asked(asks),
    section("Loops", over && current.length ? [`${over} finished, in `, ...[...new Map(last.map((l) => [l.repo.key, l])).values()].flatMap((l, n) => [n ? ", " : "", inRepo(l)])] : null,
      current.length ? h("ul", { class: "loops brief" }, ...current.map((l) => loopRow(l))) : h("p", { class: "none" }, ...(last.length ? ["The last one to finish was ", h("b", {}, last[0].loop.title ?? last[0].loop.id), ", in ", inRepo(last[0]), ", ", time(last[0].at), "."] : ["A loop appears here when it first reports."]))),
    section("Repos", null, ...[legend(), h("ul", { class: "repos" }, ...repos.map((repo) => {
        const p = m.progress(repo.tracker?.items ?? []);
        return h("li", {}, h("a", { href: repoHref(repo) },
          h("span", { class: "name" }, h("b", {}, m.shortName(repo.key)), h("small", {}, repo.key.replace(/^github\.com\//, ""))),
          h("span", { class: "bar-cell" }, meter(p) ?? h("small", {}, "No roadmap yet")),
          h("span", { class: "num" }, p.total ? `${p.done} of ${p.total} done` : "", p.parked ? h("small", {}, `${p.parked} parked`) : null),
          h("small", { class: "when" }, time(m.changed(repo)), m.silent(repo, view.machines).length ? h("span", { class: "late" }, `${m.silent(repo, view.machines).map((x) => x.name).join(", ")} not answering`) : null)));
      }))]),
  ];
}

function roundRow(r, id) {
  const key = `${id} round ${r.number}`;
  return h("li", {}, h("b", {}, `Round ${r.number}`), h("span", { class: `score${r.ok ? " ok" : ""}` }, `Scored ${r.score ?? "–"}`, r.faults ? h("small", {}, r.faults) : r.ok ? h("small", {}, "passed") : null),
    long(r.note, key) ?? h("p", {}), h("small", { class: "when" }, time(m.seconds(r.at))));
}

/** A `details` that stays as the reader left it when the page is drawn again. */
function fold(id, cls, summary, ...body) {
  return h("details", { class: cls, open: open.has(id), on: ["toggle", (e) => { if (e.target === e.currentTarget) { if (e.target.open) open.add(id); else open.delete(id); } }] }, h("summary", {}, ...summary), ...body);
}

/** The round a loop is at, which has no score yet. */
function roundNow(repo, item) {
  const on = m.loops({ repos: [repo] }, now()).find((l) => l.item === item && l.loop.status === "active" && l.loop.round > (item.rounds?.length ?? 0));
  if (!on) return null;
  return h("li", {}, h("b", {}, `Round ${on.loop.round}`), h("span", { class: "score" }, on.state.tone === "active" ? "Under way" : on.state.label), h("p", {}, on.loop.stage ? on.loop.stage[0].toUpperCase() + on.loop.stage.slice(1) : ""), h("small", { class: "when" }, time(on.at)));
}

function itemRow(repo, item) {
  const id = `${repo.key} ${item.id}`;
  const rounds = m.rounds(item);
  const few = rounds.length > 4 ? 3 : 4; // a fold for one round is no help
  const fell = m.fell(item);
  const current = roundNow(repo, item);
  const head = [h("span", { class: "title" }, item.title ?? item.id, fell ? h("small", {}, fell) : null, item.status === "blocked" && !item.note ? h("small", {}, "The roadmap gives no reason") : null), track(item), chip(m.itemChip(item))];
  if (!(item.note || current || rounds.length || item.shots?.length || item.doneAt)) return h("li", { class: "item flat", "data-item": item.id, tabindex: "-1" }, ...head);
  const shots = (item.shots ?? []).map((s) => {
    const to = (file, word) => (file && m.shotUrl(repo, file) ? h("a", { href: m.shotUrl(repo, file), rel: "noreferrer", target: "_blank" }, word) : null);
    return h("p", {}, "Pictures on GitHub: ", to(s.before, "before"), " ", to(s.after, "after"), s.caption ? ` ${s.caption}` : "");
  });
  return h("li", { "data-item": item.id }, fold(id, "item", head,
    h("div", { class: "more" },
      long(item.note, `${id} note`),
      rounds.length > 8 || rounds.slice(0, 8).some((r) => !r.ok && r.score >= (item.target ?? m.PASS)) ? h("p", { class: "dim" }, rounds.length > 8 ? `The bars are the last 8 of ${rounds.length} rounds. ` : "", rounds.slice(0, 8).some((r) => !r.ok && r.score >= (item.target ?? m.PASS)) ? `An outlined bar reached ${item.target ?? m.PASS} with something major left.` : "") : null,
      rounds.length || current ? h("p", { class: "dim" }, `A round passes at ${item.target ?? m.PASS}, with no blockers and no majors.`) : null,
      rounds.length || current ? h("ol", { class: "rounds", reversed: true }, current, ...rounds.slice(0, few).map((r) => roundRow(r, id))) : null,
      rounds.length > few ? fold(`${id} rounds`, "earlier", [m.count(rounds.length - few, "earlier round")], h("ol", { class: "rounds" }, ...rounds.slice(few).map((r) => roundRow(r, id)))) : null,
      ...shots,
      item.doneAt ? h("p", { class: "dim" }, "Done ", time(m.seconds(item.doneAt))) : null)));
}

function stageTile(s) {
  const state = m.stageState(s.status);
  const round = s.roundSummary?.current ?? s.roundSummary?.observed;
  const cap = s.roundSummary?.cap;
  return h("li", { class: state.tone }, h("b", {}, s.id.length <= 5 ? h("span", { class: "code" }, s.id) : null, s.title ?? s.id), h("small", {}, state.label, round ? ", " : "", round ? h("span", { class: "whole-line" }, `round ${round}${cap ? ` of ${cap}` : ""}`) : null));
}

function loopRun(repo, run) {
  const findings = (run.findings ?? []).filter((f) => f.status === "open");
  return h("li", { class: "run" },
    h("div", { class: "run-head" }, h("h3", {}, run.title ?? run.id), chip(m.runState(run, now())), h("p", { class: "dim" }, `${run.machine}, seen `, time(m.seconds(run.observedAt)))),
    long(run.runtime?.summary, `${repo.key} run ${run.id}`),
    ...(run.lanes ?? []).map((lane) => {
      const stages = lane.stages ?? [];
      const moves = stages.filter((s) => ["active", "waiting", "stuck"].includes(m.stageState(s.status).tone));
      const rest = stages.filter((s) => !moves.includes(s));
      const passed = rest.filter((s) => s.status === "passed").length;
      const words = [passed ? `${passed} passed` : null, rest.length > passed ? `${rest.length - passed} not started or set aside` : null].filter(Boolean).join(", ");
      return h("div", { class: "lane" },
        h("h4", {}, lane.title ?? lane.id, lane.progress ? h("small", {}, `${lane.progress.completed} of ${lane.progress.total} stages`) : null),
        long(lane.summary, `${repo.key} lane ${run.id} ${lane.id}`),
        moves.length ? h("ol", { class: "stages" }, ...moves.map(stageTile)) : null,
        rest.length ? fold(`${repo.key} stages ${run.id} ${lane.id}`, "earlier", [words], h("ol", { class: "stages" }, ...rest.map(stageTile))) : null);
    }),
    findings.length ? h("div", { class: "lane" }, h("h4", {}, "Open findings"), h("ul", { class: "plain" }, ...findings.map((f) => h("li", {}, h("b", {}, f.title), h("small", {}, f.severity), h("p", {}, f.summary))))) : null);
}

/** A wave's items. Finished ones make way for the rest, everywhere alike. */
function rows(repo, wave) {
  const items = m.sorted(wave.items);
  const done = items.filter((i) => i.status === "done");
  if (!done.length || done.length === items.length) return items.map((i) => itemRow(repo, i));
  return [...items.filter((i) => i.status !== "done").map((i) => itemRow(repo, i)),
    h("li", {}, fold(`${repo.key} done ${wave.id}`, "past", [`${done.length} done`], h("ul", {}, ...done.map((i) => itemRow(repo, i)))))];
}

function repoPage(repo) {
  const t = now();
  const tracker = repo.tracker;
  const mine = m.loops({ repos: [repo] }, t);
  const groups = m.waves(tracker);
  const p = m.progress(tracker?.items ?? []);
  const work = [...repo.sessions.map((s) => ({ ...s, what: "Session" })), ...repo.runs.map((r) => ({ ...r, title: (r.tasklists ?? []).join(", ") || r.title, what: "chief run" }))];
  const ended = m.ended(repo).slice(0, 10);
  const why = (w, runId) => m.refused(repo, w.machine, runId).map((r) => h("small", { class: "why" }, `${r.tasklist}: ${r.say}`));
  const left = repo.leftOut + repo.recordsLeftOut + repo.loopsLeftOut;
  const states = [...work, ...ended].map((w) => m.workState(w, view.machines));
  const kinds = [...new Set(states.map((s) => s.label))].map((label) => `${states.filter((s) => s.label === label).length} ${label.toLowerCase()}`).join(", ");
  const stages = repo.loopRuns.flatMap((r) => r.lanes ?? []).flatMap((l) => l.stages ?? []);
  return [
    h("p", { class: "crumb" }, h("a", { href: "#/" }, "All loops")),
    h("h1", {}, m.shortName(repo.key)),
    tracker && !m.subtitle(repo) ? null : h("p", { class: "lead" }, tracker ? m.subtitle(repo) : "This repo has no roadmap that could be read."),
    tracker ? h("div", { class: "sum" }, meter(p), h("p", {}, h("b", {}, `${p.done} of ${p.total} done${p.parked ? `, ${p.parked} parked` : ""}.`), h("span", { class: "dim" }, " Read from ", m.origin(repo.source), ", written ", time(m.seconds(tracker.updated)))), legend()) : null,
    repo.clockAhead ? h("p", { class: "notice" }, "This roadmap is dated in the future, so the clock that wrote it is wrong.") : null,
    repo.defaultDiffers ? h("p", { class: "notice" }, `${repo.defaultBranch ?? "The default branch"} has a different roadmap. This is the newest one.`) : null,
    ...repo.unreadable.map((u) => h("p", { class: "notice" }, `A roadmap on ${u.machine} could not be read: ${u.branches.join(", ")}.`)),
    ...repo.notes.map((n) => h("p", { class: "notice" }, `${n}.`)),
    asked(m.waiting({ repos: [repo] }), true),
    mine.length ? section("Loops", null, h("ul", { class: "loops" }, ...mine.map((l) => loopRow(l, true)))) : null,
    groups.length ? section("Roadmap", null, ...groups.map((w) => {
      const q = m.progress(w.items);
      const id = `${repo.key} wave ${w.id}`;
      const over = q.total > 0 && q.done === q.total;
      const shown = open.has(id) || (!over && !open.has(`shut ${id}`));
      return h("details", { class: "wave", open: shown, on: ["toggle", (e) => {
        if (e.target !== e.currentTarget) return;
        open.delete(id); open.delete(`shut ${id}`);
        open.add(e.target.open ? id : `shut ${id}`);
      }] },
        h("summary", {}, h("h3", {}, w.theme ?? `Wave ${w.id}`), h("small", {}, [q.total ? `${q.done} of ${q.total} done` : null, q.parked ? `${q.parked} parked` : null].filter(Boolean).join(", "))),
        w.focus ? h("p", { class: "dim focus" }, w.focus) : null,
        h("ul", { class: "items" }, ...rows(repo, w)));
    })) : null,
    repo.loopRuns.length || states.length ? section("What chief recorded", "The work behind the loops, as chief last saw it",
      repo.loopRuns.length ? fold(`${repo.key} stages`, "wave", [h("h3", {}, "Stages"), h("small", {}, `${stages.filter((s) => s.status === "passed").length} of ${stages.length} passed`)], h("ul", { class: "runs" }, ...repo.loopRuns.map((r) => loopRun(repo, r)))) : null,
      states.length ? fold(`${repo.key} work`, "wave", [h("h3", {}, "Sessions and runs"), h("small", {}, kinds)], h("ul", { class: "work" },
        ...work.map((w) => h("li", {}, h("div", {}, h("b", {}, w.title ?? w.id), h("small", {}, `${w.what} on ${w.machine}${w.provider ? `, ${w.provider}` : ""}${w.model ? `, ${w.model}` : ""}`), ...(w.what === "chief run" ? why(w, w.id.replace(/^chief:/, "")) : [])), h("small", { class: "when" }, "Started ", time(m.seconds(w.startedAt))), chip(m.workState(w, view.machines)))),
        ...ended.map((e) => h("li", {}, h("div", {}, h("b", {}, `Run ${e.runId}`), h("small", {}, `chief run on ${e.machine}`), ...why(e, e.runId)), h("small", { class: "when" }, "Ended ", time(m.seconds(e.updatedAt))), chip(m.workState(e, view.machines)))))) : null) : null,
    left ? h("p", { class: "dim" }, `${left} older branch copies and records were left out to keep this short.`) : null,
  ];
}

function tally(loops) {
  const { running, quiet } = m.tally(loops);
  return [running, running && quiet ? ", " : "", quiet ? h("span", { class: "late" }, quiet) : null];
}

function machineRow(x, level = "h2") {
  const t = now();
  const state = m.machineState(x, t);
  const repos = view.repos.filter((r) => r.machines.includes(x.name));
  const loops = m.loops(view, t).filter((l) => l.loop.source?.machine === x.name);
  const o = x.observer;
  const left = o ? o.leftOut.sessions + o.leftOut.runs + o.leftOut.events + o.leftOut.loopRuns : 0;
  const say = (words) => h("p", {}, words);
  const programs = new Set(view.machines.filter((y) => y.name !== "GitHub" && y.program).map((y) => y.program));
  return h("li", {},
    h("div", { class: "run-head" }, h(level, {}, x.name), chip(state), x.program && x.name !== "GitHub" && programs.size > 1 ? h("small", { class: "end" }, `chief-view ${x.program}`) : null),
    state.say ? h("p", {}, state.say) : null,
    repos.length ? h("ul", { class: "holds" }, ...repos.map((r) => h("li", {}, h("a", { href: repoHref(r) }, m.shortName(r.key)), h("span", { class: "dim" }, ...tally(loops.filter((l) => l.repo === r)), x.live ? "" : " when last seen")))) : say("It shows no repo that you may read."),
    h("div", { class: "dim" },
      x.unreadRepos ? say(`${x.unreadRepos} listed ${x.unreadRepos === 1 ? "repo" : "repos"} could not be read. Run ~/.local/bin/chief-view check there to see why.`) : null,
      o?.problem ? say(`No sessions or runs: ${o.problem}.${o.problem.includes("not running") ? " Start chief's desktop app there to see them." : ""}`) : null,
      o && !o.problem && !o.current ? h("p", {}, "chief's observer there last wrote ", time(o.writtenAt), ", so what it calls running may not be.") : null,
      left ? say(`${m.count(left, "record is", "records are")} kept back, because ${left === 1 ? "its repo is" : "their repos are"} not in this machine's config.json. List a repo there to show its records.`) : null,
      o?.leftOut.unreadable ? say(`${o.leftOut.unreadable} of chief's records there could not be read.`) : null));
}

function machinesPage() {
  const all = [...view.machines].sort((a, b) => a.live - b.live);
  const [own, other] = [all.filter((x) => x.name !== "GitHub"), all.filter((x) => x.name === "GitHub")];
  return [
    h("h1", {}, "Machines"),
    h("p", { class: "lead" }, "What each one last said about itself. Nothing here can start or stop anything on them."),
    own.length ? h("ul", { class: "machines" }, ...own.map((x) => machineRow(x))) : null,
    other.length ? section("Also read from", null, h("ul", { class: "machines" }, ...other.map((x) => machineRow(x, "h3")))) : null,
  ];
}

function last() {
  try { return Number(localStorage.getItem("heard")) || null; } catch { return null; }
}
const steps = (...all) => h("ol", { class: "steps" }, ...all.map((parts) => h("li", {}, h("span", {}, ...parts))));
const code = (text) => h("code", {}, text);
const again = () => h("p", { class: "again" }, h("a", { href: "/" }, "Try again"));

function unavailable() {
  if (problem === NO_ANSWER) {
    return [h("h1", {}, "The host is not answering"), h("p", { class: "lead" }, ...(last() ? [`${location.hostname} last answered this device `, time(last()), ". "] : [`This device has never heard from ${location.hostname}. `]), "This page tries again every 10 seconds. No copy of your loops is kept on this device."),
      steps(["Is this device connected to your tailnet?"], ["Is the host on? If so, start its view again. On Linux: ", code("systemctl --user restart chief-view"), " On a Mac: ", code("launchctl kickstart -k gui/$(id -u)/com.chief.view")]), again()];
  }
  if (problem.includes("readers")) {
    return [h("h1", {}, "You are not on this view's list"), h("p", { class: "lead" }, "The host shows its loops only to the people named in its settings."),
      steps(["On the host, open ", code("~/.chief-view/config.json"), "."], ["Inside its outer braces, under ", code("readers"), ", add ", login ? code(login) : "your Tailscale login", " with the repos to show.", h("pre", {}, `"readers": {\n  "${login ?? "you@example.com"}": [\n    "github.com/you/your-repo"\n  ]\n}`)], ["Save the file and try again. Nothing needs a restart."]), again()];
  }
  return [h("h1", {}, "Nothing to show"), h("p", { class: "lead" }, `${problem[0].toUpperCase()}${problem.slice(1)}.`), again()];
}

const firstSteps = () => [h("h1", {}, "No repos yet"), h("p", { class: "lead" }, "A machine shows only the repos that you list on it. They appear here by themselves."),
  h("ol", { class: "steps" },
    h("li", {}, h("span", {}, "On the machine that serves this page, open ", code("~/.chief-view/config.json"), ". List its repos, and who may read them. Leave ", code("machines"), " out if this is your only one."),
      h("pre", {}, '{\n  "repos": ["/home/you/your-repo"],\n  "readers": {\n    "you@example.com": [\n      "github.com/you/your-repo"\n    ]\n  },\n  "machines": [{\n    "name": "laptop",\n    "url": "https://laptop.me.ts.net:8443"\n  }]\n}')),
    h("li", {}, h("span", {}, "On each other machine, list its repos and the id of this one, which ", code("~/.local/bin/chief-view check"), " prints here."),
      h("pre", {}, '{\n  "repos": ["/home/you/your-repo"],\n  "hosts": ["nABC123CNTRL"]\n}')),
    h("li", {}, h("span", {}, "Run ", code("~/.local/bin/chief-view check"), " on each. It says what the machine shows and what is missing.")))];

function draw() {
  const route = location.hash.slice(1) || "/";
  for (const a of document.querySelectorAll(".bar nav a")) {
    const here = a.getAttribute("href") === (route === "/machines" ? "#/machines" : "#/");
    if (here) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
  }
  arrived = route.startsWith("/repo/") ? arrived : null;
  let title = "Loops";
  let body;
  if (!view) {
    if (!problem) return; // index.html holds the look of a page that is still loading
    [title, body] = ["Nothing to show", unavailable()];
  } else if (route === "/machines") {
    [title, body] = ["Machines", machinesPage()];
  } else if (route.startsWith("/repo/")) {
    let [key, item] = ["", null];
    try { [key, item] = route.slice(6).split("/").map(decodeURIComponent); } catch { /* not a name that this page made */ }
    const repo = view.repos.find((r) => r.key === key);
    title = repo ? m.shortName(key) : "Not found";
    // Come to by a link to one item: it is opened, once.
    const found = repo && arrived !== route ? repo.tracker?.items?.find((i) => i.id === item) : null;
    arrived = route;
    if (found) {
      open.add(`${key} ${item}`);
      open.add(`${key} wave ${found.wave ?? ""}`);
      open.add(`${key} done ${found.wave ?? ""}`);
      queueMicrotask(() => {
        const row = main.querySelector(`[data-item="${CSS.escape(item)}"]`);
        row?.scrollIntoView({ block: "center" });
        (row?.querySelector("summary") ?? row)?.focus({ preventScroll: true });
      });
    }
    body = repo ? repoPage(repo) : [h("h1", {}, "That repo is not here"), h("p", { class: "lead" }, "It may have been taken off a machine's list, or off yours."), h("p", {}, h("a", { href: "#/" }, "All loops"))];
  } else {
    body = view.repos.length ? overview() : firstSteps();
  }
  document.title = `${title} · chief view`;
  const focused = document.activeElement?.closest?.("summary, a[href], [tabindex='0']");
  const nth = focused && main.contains(focused) ? [...main.querySelectorAll("summary, a[href], [tabindex='0']")].indexOf(focused) : -1;
  main.replaceChildren(...body.flat().filter(Boolean));
  if (nth >= 0) main.querySelectorAll("summary, a[href], [tabindex='0']")[nth]?.focus({ preventScroll: true });
}

function say(tone, words) {
  link.className = `link ${tone}`;
  if (link.textContent !== words) link.textContent = words;
}

async function load() {
  try {
    const answer = await fetch("/view");
    const body = await answer.json();
    if (!answer.ok) throw Object.assign(new Error(body.error), { told: true, login: body.login });
    [view, problem, heard] = [body, null, now()];
    say("live", "Live");
    try { localStorage.setItem("heard", heard); } catch { /* storage is turned off */ }
  } catch (e) {
    if (e.told) [view, problem, login] = [null, e.message, e.login];
    else problem = NO_ANSWER;
    say("off", view ? `Host not answering. Shown as of ${new Date(heard * 1000).toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })}` : e.told ? "No access" : "Not connected");
  }
  draw();
}

addEventListener("hashchange", () => { main.focus({ preventScroll: true }); scrollTo(0, 0); draw(); });
const news = new EventSource("/view/events");
news.addEventListener("changed", load);
news.addEventListener("error", () => load());
// "5 min ago" grows old by itself, and a loop goes quiet without any news.
setInterval(() => { if (view && !document.hidden) draw(); }, 60_000);
setInterval(() => { if (problem === NO_ANSWER) load(); }, 10_000);
draw();
load();
