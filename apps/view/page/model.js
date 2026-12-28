// What the page says, worked out from `/view` without touching the page, so that
// `apps/view/page-tests/model.test.mjs` can hold it to the design.

/** A loop that has not changed for this long is not called running. */
export const QUIET = 2 * 3600;
/** What a round needs to pass, unless its item sets another target. */
export const PASS = 9;

export const seconds = (text) => {
  const ms = Date.parse(text ?? "");
  return Number.isNaN(ms) ? null : Math.floor(ms / 1000);
};

/** `5 min ago`; a time that is ahead is never "ago". */
export function ago(at, now) {
  if (at === null || at === undefined) return "at an unknown time";
  const s = now - at;
  if (s < -300) return "in the future";
  if (s < 60) return "just now";
  return `${span(s)} ago`;
}

export function span(s) {
  if (s < 3600) return `${Math.max(1, Math.floor(s / 60))} min`;
  if (s < 48 * 3600) return `${Math.floor(s / 3600)} h`;
  return `${Math.floor(s / 86400)} days`;
}

/** A title that has to fit in a sentence. */
export const short = (text) => (text.length > 70 ? `${text.slice(0, 69).trimEnd()}…` : text);

/** The last part of a repo's key: what people call it. */
export const shortName = (key) => key.split("/").pop();

const ITEM = {
  done: { label: "Done", tone: "done" },
  "in-progress": { label: "In progress", tone: "active" },
  review: { label: "In review", tone: "active" },
  decision: { label: "Needs your decision", tone: "waiting" },
  blocked: { label: "Blocked", tone: "stuck" },
  parked: { label: "Parked", tone: "idle", set: "aside" },
  todo: { label: "To do", tone: "idle" },
};
export const itemState = (status) => ITEM[status] ?? { label: status ?? "No status", tone: "idle" };

const LOOP = {
  queued: { label: "Queued", tone: "idle" },
  active: { label: "Running", tone: "active" },
  paused: { label: "Paused", tone: "idle" },
  blocked: { label: "Blocked", tone: "stuck" },
  complete: { label: "Finished", tone: "done" },
  incomplete: { label: "Stopped unfinished", tone: "waiting" },
  cancelled: { label: "Cancelled", tone: "idle" },
};

/** A loop row's state. "active" is only what it last wrote: it may have died since. */
export function loopState(loop, now) {
  const at = seconds(loop.updatedAt ?? loop.observedAt);
  if (loop.status === "active") {
    if (loop.clockAhead) return { label: "Its clock is wrong", tone: "waiting" };
    if (at === null) return { label: "Running, last update unknown", tone: "waiting" };
    if (now - at >= QUIET) return { label: `No update for ${span(now - at)}`, tone: "waiting" };
  }
  return LOOP[loop.status] ?? { label: loop.status ?? "No status", tone: "idle" };
}

/** A loop run as chief's snapshot last saw it. */
export function runState(run, now) {
  const state = loopState(run, now);
  const old = now - (seconds(run.observedAt) ?? 0) >= 15 * 60;
  return state.tone === "active" && old ? { label: "Running when last seen", tone: "idle" } : state;
}

const STAGE = {
  "not-started": { label: "Not started", tone: "idle" }, queued: { label: "Queued", tone: "idle" }, blocked: { label: "Blocked", tone: "stuck" },
  running: { label: "Running", tone: "active" }, judging: { label: "Being judged", tone: "active" }, passed: { label: "Passed", tone: "done" },
  capped: { label: "Out of rounds", tone: "waiting" }, failed: { label: "Failed", tone: "stuck" }, paused: { label: "Paused", tone: "idle" }, skipped: { label: "Skipped", tone: "idle" },
};
export const stageState = (status) => STAGE[status] ?? { label: status ?? "No status", tone: "idle" };

const WORK = {
  active: { label: "Running", tone: "active" }, waiting: { label: "Waiting", tone: "waiting" }, paused: { label: "Paused", tone: "idle" },
  blocked: { label: "Blocked", tone: "stuck" }, complete: { label: "Finished", tone: "done" }, failed: { label: "Failed", tone: "stuck" },
  gone: { label: "Gone", tone: "idle" }, unknown: { label: "State unknown", tone: "idle" },
};
/** A session or chief run. It is running only by a snapshot that is still fresh. */
export function workState(record, machines) {
  const state = WORK[record.status] ?? WORK.unknown;
  const fresh = machines.find((m) => m.name === record.machine)?.observer?.current;
  const over = ["complete", "failed", "gone"].includes(record.status);
  return fresh || over ? state : { label: `${state.label} when last seen`, tone: "idle" };
}

/** Did this round pass? */
export const passed = (round, target = PASS) => round.score >= target && !round.blockers && !round.majors;

/** The parts of a roadmap's bar, with the words for them. */
export const PARTS = [["done", "Done"], ["active", "Under way"], ["waiting", "Needs you"], ["stuck", "Blocked"], ["idle", "To do"]];

/** How many items are in each part. Parked work is not left to do, so it is beside them. */
export function progress(items) {
  const count = { done: 0, active: 0, waiting: 0, stuck: 0, idle: 0 };
  const counted = items.filter((i) => i.status !== "parked");
  for (const item of counted) count[itemState(item.status).tone] += 1;
  return { ...count, total: counted.length, parked: items.length - counted.length };
}

/** Who has to act first, then what moves, then what is left; finished ones last. */
export function sorted(items) {
  const order = { waiting: 0, stuck: 1, active: 2, idle: 3, done: 4 };
  const rank = (i) => (i.status === "parked" ? 3.5 : order[itemState(i.status).tone]);
  return [...items].sort((a, b) => rank(a) - rank(b));
}

/** An item that passed a round, and then did not. */
export function fell(item) {
  const target = item.target ?? PASS;
  const all = item.rounds ?? [];
  const best = all.findLastIndex((r) => passed(r, target));
  if (item.status === "done" || best < 0 || best === all.length - 1) return null;
  return `Passed round ${best + 1}, then ${all.at(-1).score >= target ? "had something major left" : `fell to ${all.at(-1).score}`}`;
}

/** What a loop does now. Its round is left out once that round has its score. */
export function doing(loop, item) {
  const round = loop.round > (item?.rounds?.length ?? 0) ? `Round\u00a0${loop.round}` : null;
  const stage = loop.stage ? (round ? loop.stage : loop.stage[0].toUpperCase() + loop.stage.slice(1)) : null;
  return [round, stage].filter(Boolean).join(": ");
}

/** A finished item says when it was let through below its target. */
export function itemChip(item) {
  const state = itemState(item.status);
  const last = item.rounds?.at(-1);
  if (item.status !== "done" || !last || typeof last.score !== "number" || passed(last, item.target ?? PASS)) return state;
  return { ...state, label: `Accepted at ${last.score}` };
}

/** A roadmap's title without the repo's own name in front of it. */
export function subtitle(repo) {
  const title = repo.tracker?.title ?? "";
  const name = shortName(repo.key);
  const rest = title.toLowerCase().startsWith(name.toLowerCase()) ? title.slice(name.length).replace(/^\s*[—–:-]\s*/, "") : title;
  return rest ? rest[0].toUpperCase() + rest.slice(1) : null;
}

/** The machines that alone hold a repo, when none of them answers. */
export function silent(repo, machines) {
  const of = machines.filter((x) => repo.machines.includes(x.name));
  return of.length && of.every((x) => !x.live) ? of : [];
}

/** Items by wave, in the roadmap's order. One in an unnamed wave is still shown. */
export function waves(tracker) {
  const named = new Map((tracker?.waves ?? []).map((w) => [String(w.id), { ...w, items: [] }]));
  for (const item of tracker?.items ?? []) {
    const id = String(item.wave ?? "");
    if (!named.has(id)) named.set(id, { id, theme: id ? `Wave ${id}` : "No wave", items: [] });
    named.get(id).items.push(item);
  }
  return [...named.values()].filter((w) => w.items.length);
}

/** When anything in a repo last changed, by the clock that wrote it. */
export function changed(repo) {
  const times = [
    repo.clockAhead ? null : repo.tracker?.updated,
    ...repo.loops.filter((l) => !l.clockAhead).map((l) => l.updatedAt),
    ...repo.loopRuns.filter((l) => !l.clockAhead).map((l) => l.observedAt),
    ...repo.events.map((e) => e.updatedAt),
  ].map(seconds).filter((t) => t !== null);
  return times.length ? Math.max(...times) : null;
}

/** Every loop of every repo: the ones to look at first, then the ones that move. */
export function loops(view, now) {
  const order = { stuck: 0, waiting: 0, active: 1, idle: 2, done: 3 };
  return view.repos
    .flatMap((repo) => repo.loops.map((loop) => ({
      repo, loop, state: loopState(loop, now), at: seconds(loop.updatedAt),
      item: repo.tracker?.items?.find((i) => i.id === loop.item),
    })))
    .sort((a, b) => order[a.state.tone] - order[b.state.tone] || (b.at ?? 0) - (a.at ?? 0));
}

/** What cannot go on without a person, with where to answer it. */
export function waiting(view) {
  const out = [];
  for (const repo of view.repos) {
    for (const run of repo.loopRuns) {
      for (const d of run.operatorDecisions ?? []) {
        if (d.status === "pending") out.push({ repo, kind: "Decision", title: d.title ?? d.question, detail: d.question, at: seconds(d.requestedAt), where: `Answer in chief on ${run.machine}` });
      }
    }
    for (const item of repo.tracker?.items ?? []) {
      if (item.status === "decision") out.push({ repo, item, kind: "Decision", title: item.title ?? item.id, detail: item.note, at: null, where: "Answer in roadmap.json", copy: repo.source ? `On ${[repo.source.machine, ...(repo.source.branches ?? []).slice(0, 1)].join(", ")}` : null });
    }
    for (const loop of repo.loops) {
      if (loop.status === "blocked") out.push({ repo, item: { id: loop.item }, kind: "Blocked loop", title: loop.title ?? loop.id, detail: loop.summary, at: seconds(loop.updatedAt), where: `Unblock it on ${loop.machine ?? loop.source?.machine}` });
    }
  }
  return out;
}

/** Why an item is blocked, as its roadmap says it. */
export const reason = (item) => (item.note ? `Blocked: ${item.note}` : "Blocked. The roadmap gives no reason.");

/** Finished chief runs, newest first. The run's own record is gone by then. */
export function ended(repo) {
  const live = new Set(repo.runs.map((r) => r.id));
  return repo.events
    .filter((e) => e.event === "run.finished" && !live.has(`chief:${e.runId}`))
    .sort((a, b) => (seconds(b.updatedAt) ?? 0) - (seconds(a.updatedAt) ?? 0));
}

const REFUSED = {
  exhausted: "The account has nothing left to spend. Add credit, or use another account.",
  credential: "The provider did not accept the key. Replace it; adding credit will not help.",
  transient: "The provider stayed unavailable. Run it again later.",
};

/** Why the provider would not serve a run, for each tasklist that it still holds up. */
export function refused(repo, machine, runId) {
  const last = new Map();
  const mine = repo.events.filter((e) => e.runId === runId && e.machine === machine && e.tasklist);
  for (const e of mine.sort((a, b) => (seconds(a.updatedAt) ?? 0) - (seconds(b.updatedAt) ?? 0))) {
    // A retry also says why, and goes on: only a stop counts, until the tasklist moves again.
    if (e.event === "tasklist.provider-unavailable" && e.status === "blocked") last.set(e.tasklist, e.refusal ?? last.get(e.tasklist));
    else if (["active", "complete"].includes(e.status)) last.delete(e.tasklist);
  }
  return [...last].map(([tasklist, why]) => ({ tasklist, say: Object.hasOwn(REFUSED, why ?? "") ? REFUSED[why] : "The provider refused it, and chief did not say why." }));
}

const count = (n, one, many = `${one}s`) => `${n === 0 ? "No" : n} ${n === 1 ? one : many}`;
export { count };

/** A loop that says it runs, and has not been heard of for a while. */
export const wentQuiet = ({ loop, state }) => loop.status === "active" && state.tone === "waiting";

/** `2 running, 1 went quiet`, for one machine's loops. */
export function tally(loops) {
  const running = loops.filter((l) => l.state.tone === "active").length;
  const quiet = loops.filter(wentQuiet).length;
  return { running: running ? `${running} running` : quiet ? null : "No loop running", quiet: quiet ? `${quiet} went quiet` : null };
}

/** The first thing the page says: what runs, what went quiet, what waits. */
export function headline(view, now) {
  const all = loops(view, now);
  const running = all.filter((l) => l.state.tone === "active").length;
  const quiet = all.filter(wentQuiet).length;
  const asks = waiting(view).length;
  const says = [{ to: "loops", tone: "main", text: `${count(running, "loop")} running.` }];
  if (quiet) says.push({ to: "loops", tone: "main quiet", text: `${quiet} went quiet.` });
  says.push(asks ? { to: "waiting", tone: "ask", text: `${asks} ${asks === 1 ? "thing waits" : "things wait"} for you.` } : { to: null, tone: "calm", text: "Nothing waits for you." });
  return says;
}

/** Where a copy came from, in words. */
export function origin(source) {
  if (!source) return "";
  const branch = source.branches.length ? source.branches[0] : null;
  const others = source.branches.length - 1 + (source.moreBranches ?? 0);
  const more = others > 0 ? ` and ${others} more` : "";
  const where = branch ? `${branch}${more}` : "a folder with no branch";
  return `${source.machine}, ${where}`;
}

/** Only a repo on GitHub, at a commit's branch, has a picture to link to. */
export function shotUrl(repo, file) {
  const branch = repo.source?.branches?.map((b) => b.replace(/^origin\//, "")).find(Boolean);
  if (!repo.key.startsWith("github.com/") || !branch || !/^[\w./ -]+$/.test(file) || file.split("/").includes("..")) return null;
  return `https://${repo.key}/blob/${branch.split("/").map(encodeURIComponent).join("/")}/${file.split("/").map(encodeURIComponent).join("/")}`;
}

/** How a machine is, and what to do about it. */
export function machineState(m, now) {
  if (m.live) return { label: m.name === "GitHub" ? "Up to date" : "Answering", tone: "done", say: m.name === "GitHub" ? "Read about once a minute." : "Answered within the last minute." };
  const seen = m.heardAt ? `Last seen ${ago(m.heardAt, now)}.` : "Never heard from.";
  const why = m.problem ?? "";
  if (why === "it did not answer" && m.name !== "GitHub") return { label: "Not answering", tone: "waiting", say: `${seen} Check that it is awake and on your tailnet.` };
  return { label: m.heardAt ? "Not up to date" : "Not connected", tone: "waiting", say: `${seen} ${why && `${why[0].toUpperCase()}${why.slice(1)}.`}`.trim() };
}

/** Rounds newest first, each with its number, and why a high score did not pass. */
export function rounds(item) {
  const target = item.target ?? PASS;
  return (item.rounds ?? []).map((r, i) => {
    const faults = [r.blockers ? count(r.blockers, "blocker") : null, r.majors ? count(r.majors, "major") : null].filter(Boolean);
    return { ...r, number: i + 1, ok: passed(r, target), faults: faults.join(", ") };
  }).reverse();
}
