import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
// node --test view/page-tests/model.test.mjs
import test from "node:test";
import assert from "node:assert/strict";
import * as m from "../page/model.js";

const NOW = m.seconds("2026-12-25T12:00:00Z");
const at = (s) => new Date((NOW + s) * 1000).toISOString();
const repo = (over = {}) => ({ key: "github.com/me/alpha", machines: ["mini"], tracker: null, loops: [], sessions: [], runs: [], events: [], loopRuns: [], unreadable: [], notes: [], ...over });

test("a loop is running only while it writes", () => {
  const state = (over) => m.loopState({ status: "active", updatedAt: at(-60), ...over }, NOW);
  assert.deepEqual(state({}), { label: "Running", tone: "active" });
  assert.equal(state({ updatedAt: at(-m.QUIET) }).label, "No update for 2 h");
  assert.equal(state({ updatedAt: null }).tone, "waiting");
  assert.equal(state({ clockAhead: true }).label, "Its clock is wrong");
  assert.equal(state({ status: "complete", updatedAt: at(-900_000) }).tone, "done");
  assert.equal(state({ status: "new-word" }).label, "new-word");
});

test("a session is running only by a fresh snapshot", () => {
  const on = (current) => [{ name: "mini", observer: { current } }];
  assert.equal(m.workState({ status: "active", machine: "mini" }, on(true)).label, "Running");
  assert.deepEqual(m.workState({ status: "active", machine: "mini" }, on(false)), { label: "Running when last seen", tone: "idle" });
  assert.equal(m.workState({ status: "complete", machine: "mini" }, on(false)).label, "Finished");
  assert.equal(m.workState({ status: "active", machine: "gone" }, []).tone, "idle");
});

test("a round passes on score, blockers and majors together", () => {
  assert.ok(m.passed({ score: 9, blockers: 0, majors: 0 }));
  assert.ok(!m.passed({ score: 9, blockers: 0, majors: 1 }) && !m.passed({ score: 9, blockers: 1, majors: 0 }) && !m.passed({ score: 8 }));
  assert.ok(m.passed({ score: 8 }, 8) && !m.passed({}));
});

test("progress counts every item once and leaves parked ones out", () => {
  const items = ["done", "done", "in-progress", "review", "decision", "blocked", "todo", "parked", "odd"].map((status) => ({ status }));
  assert.deepEqual(m.progress(items), { done: 2, active: 2, waiting: 1, stuck: 1, idle: 2, total: 8, parked: 1 });
});

test("no item is lost between waves", () => {
  const got = m.waves({ waves: [{ id: 1, theme: "One" }, { id: 2, theme: "Empty" }], items: [{ id: "a", wave: 1 }, { id: "b", wave: "1" }, { id: "c", wave: 9 }, { id: "d" }] });
  assert.deepEqual(got.map((w) => [w.theme, w.items.length]), [["One", 2], ["Wave 9", 1], ["No wave", 1]]);
  assert.deepEqual(m.waves(null), []);
});

test("what waits for a person is found wherever it is written", () => {
  const view = { machines: [], repos: [repo({
    tracker: { items: [{ id: "q", title: "Which?", status: "decision" }, { id: "x", status: "todo" }] },
    loops: [{ id: "l", title: "Lane", status: "blocked", machine: "mini", updatedAt: at(-9) }, { id: "k", status: "active", updatedAt: at(-9) }],
    loopRuns: [{ machine: "laptop", operatorDecisions: [{ status: "pending", title: "Ship?", requestedAt: at(-60) }, { status: "resolved", title: "Old" }] }],
  })] };
  assert.deepEqual(m.waiting(view).map((w) => w.title), ["Ship?", "Which?", "Lane"]);
  const says = (v) => m.headline(v, NOW).map((x) => x.text).join(" ");
  assert.equal(says(view), "1 loop running. 3 things wait for you.");
  assert.equal(says({ repos: [] }), "No loops running. Nothing waits for you.");
  view.repos[0].loops[1].updatedAt = at(-9000);
  assert.equal(says(view), "No loops running. 1 went quiet. 3 things wait for you.");
});

test("a finished run is told by its end, and not twice", () => {
  const e = (runId, event) => ({ runId, event, updatedAt: at(-60) });
  const r = repo({ runs: [{ id: "chief:b" }], events: [e("a", "run.started"), e("a", "run.finished"), e("b", "run.finished")] });
  assert.deepEqual(m.ended(r).map((x) => x.runId), ["a"]);
});

test("a run that the provider refused says why, until it moves again", () => {
  const e = (tasklist, event, status, ago, refusal, over) => ({ runId: "a", machine: "mini", tasklist, event, status, refusal, updatedAt: at(-ago), ...over });
  const stop = "tasklist.provider-unavailable";
  const say = (...events) => m.refused(repo({ events }), "mini", "a").map((r) => `${r.tasklist}: ${r.say}`);
  assert.match(say(e("ui", stop, "blocked", 60, "exhausted")).join(), /^ui: The account has nothing left/);
  assert.match(say(e("ui", stop, "blocked", 60, "credential")).join(), /did not accept the key/);
  assert.match(say(e("ui", stop, "blocked", 60, null)).join(), /did not say why/);
  assert.match(say(e("ui", stop, "blocked", 60, "constructor")).join(), /did not say why/);
  // The driver may repeat the stop without the reason.
  assert.match(say(e("ui", stop, "blocked", 60, "exhausted"), e("ui", stop, "blocked", 50, null)).join(), /nothing left/);
  assert.deepEqual(say(e("ui", stop, "active", 60, null), e("ui", "tasklist.provider-backoff", "active", 50, "transient")), []);
  assert.deepEqual(say(e("ui", "agent.turn", "active", 30), e("ui", stop, "blocked", 60, "exhausted")), [], "in any order");
  assert.deepEqual(say(e("ui", stop, "blocked", 60, "exhausted", { machine: "other" }), e("ui", stop, "blocked", 60, "exhausted", { runId: "b" })), []);
});

test("times are never ahead, and a wrong clock says nothing about freshness", () => {
  assert.deepEqual([null, NOW - 5, NOW - 300, NOW - 7200, NOW - 864_000, NOW + 9000].map((t) => m.ago(t, NOW)), ["at an unknown time", "just now", "5 min ago", "2 h ago", "10 days ago", "in the future"]);
  assert.equal(m.changed(repo({ clockAhead: true, tracker: { updated: at(90_000) }, loops: [{ updatedAt: at(-60) }] })), NOW - 60);
  assert.equal(m.changed(repo()), null);
});

test("a picture is linked only on GitHub, and only inside the repo", () => {
  const r = repo({ source: { machine: "GitHub", branches: ["origin/claude/a b"] } });
  assert.equal(m.shotUrl(r, ".github/roadmap/shots/x/after.jpg"), "https://github.com/me/alpha/blob/claude/a%20b/.github/roadmap/shots/x/after.jpg");
  for (const file of ["../../x", "javascript:alert(1)", "a?b", "https://evil.example/x"]) assert.equal(m.shotUrl(r, file), null, file);
  assert.equal(m.shotUrl({ ...r, key: "mini/alpha" }, "a.jpg"), null);
});

test("the page is a module that parses", () => {
  for (const file of ["view.js", "model.js"]) {
    execFileSync(process.execPath, ["--input-type=module", "--check"], { input: readFileSync(new URL(`../page/${file}`, import.meta.url)) });
  }
});

test("what needs somebody comes first, and what is done last", () => {
  const items = ["done", "parked", "todo", "review", "blocked", "decision", "in-progress"].map((status) => ({ status }));
  assert.deepEqual(m.sorted(items).map((i) => i.status), ["decision", "blocked", "review", "in-progress", "todo", "parked", "done"]);
});

test("a low score that was accepted says so", () => {
  const chip = (item) => m.itemChip({ status: "done", ...item }).label;
  assert.equal(chip({ rounds: [{ score: 7 }] }), "Accepted at 7");
  assert.equal(chip({ rounds: [{ score: 9 }] }), "Done");
  assert.equal(chip({ rounds: [{ score: 7 }], target: 7 }), "Done");
  assert.equal(chip({}), "Done");
});

test("a title does not repeat the name above it", () => {
  const of = (title) => m.subtitle({ key: "github.com/me/alpha", tracker: { title } });
  assert.deepEqual(["Alpha — roadmap", "alpha: the plan", "The alpha plan", "Alpha", undefined].map(of), ["Roadmap", "The plan", "The alpha plan", null, null]);
});

test("a repo is out of date only when no machine that has it answers", () => {
  const machines = [{ name: "a", live: false }, { name: "b", live: true }];
  assert.deepEqual([["a"], ["a", "b"], ["b"], []].map((on) => m.silent({ machines: on }, machines).length), [1, 0, 0, 0]);
});

test("rounds are told newest first, with why they did not pass", () => {
  const got = m.rounds({ rounds: [{ score: 7, majors: 2 }, { score: 9, blockers: 1, majors: 1 }, { score: 9, blockers: 0, majors: 0 }] });
  assert.deepEqual(got.map((r) => [r.number, r.ok, r.faults]), [[3, true, ""], [2, false, "1 blocker, 1 major"], [1, false, "2 majors"]]);
});

test("a loop run seen a while ago is not called running", () => {
  assert.equal(m.runState({ status: "active", observedAt: at(-60) }, NOW).label, "Running");
  assert.equal(m.runState({ status: "active", observedAt: at(-3000) }, NOW).label, "Running when last seen");
});

test("a machine that is away says since when and what to do", () => {
  assert.equal(m.machineState({ name: "a", live: false, heardAt: NOW - 7200, problem: "it did not answer" }, NOW).say, "Last seen 2 h ago. Check that it is awake and on your tailnet.");
  assert.equal(m.machineState({ name: "a", live: false, heardAt: null, problem: "it refused this host" }, NOW).say, "Never heard from. It refused this host.");
});

test("an item that passed and then did not says both", () => {
  const fell = (...scores) => m.fell({ status: "review", rounds: scores.map((score) => ({ score })) });
  assert.equal(fell(7, 9, 7), "Passed round 2, then fell to 7");
  assert.deepEqual([fell(7, 8), fell(7, 9), fell()], [null, null, null]);
  assert.equal(m.fell({ status: "review", rounds: [{ score: 9 }, { score: 9, majors: 1 }] }), "Passed round 1, then had something major left");
  assert.equal(m.fell({ status: "done", rounds: [{ score: 9 }, { score: 7 }] }), null);
});

test("a loop's round is named only while it has no score", () => {
  const item = { rounds: [{ score: 8 }] };
  assert.equal(m.doing({ round: 2, stage: "critic" }, item), "Round\u00a02: critic");
  assert.equal(m.doing({ round: 1, stage: "critic" }, item), "Critic");
  assert.equal(m.doing({ round: 1 }, undefined), "Round\u00a01");
  assert.equal(m.doing({}, undefined), "");
});

test("a blocked item says why, or that nobody wrote why", () => {
  assert.equal(m.reason({ note: "Needs the tokens." }), "Blocked: Needs the tokens.");
  assert.match(m.reason({}), /gives no reason/);
});
