"""The gauntlet runner against a stub of the Agent SDK: no test here can spend anything."""
import hashlib
import json
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
CHIEF = HERE.parents[2]
FAIL = {"lens": "x", "round": 1, "verdict": "revise", "checked": [], "findings": [{"id": "f1", "severity": "major", "claim": "Nothing pays by card", "evidence": "plan.md", "suggested_change": "Add it"}, {"id": "f2", "severity": "minor", "claim": "A typo", "evidence": "plan.md", "suggested_change": ""}]}
CREDIT = "Your credit balance is too low to access the Anthropic API"


def git(where, *arguments):
    return subprocess.run(["git", "-C", str(where), "-c", "user.name=t", "-c", "user.email=t@example.com", *arguments], check=True, capture_output=True, text=True).stdout.strip()


class Case(unittest.TestCase):
    def setUp(self):
        # The merge gate runs this with SIGINT ignored, and a runner started here would inherit that.
        for number, usual in ((signal.SIGINT, signal.default_int_handler), (signal.SIGHUP, signal.SIG_DFL)):
            signal.signal(number, usual)
        room = tempfile.TemporaryDirectory()
        self.addCleanup(room.cleanup)
        self.room = Path(room.name).resolve()
        self.repo, self.run = self.room / "shop", self.room / "run"
        for name in ("cart", "search"):
            (self.repo / name).mkdir(parents=True)
            (self.repo / name / "a").write_text("a\n")
        git(self.repo, "init", "-q", "-b", "main")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "first")
        (self.room / "sign-in").mkdir()
        (self.room / "sign-in/.claude.json").write_text("{}")
        (self.room / "brief.md").write_text("# Checkout on a phone\n\nA body with {{BRACES}}.\n")

    def start(self, *arguments, rules=(), code=0, fresh=True, env=None):
        with self.launch(*arguments, rules=rules, fresh=fresh, env=env) as process:
            said = process.communicate()[0]
        self.assertEqual(process.returncode, code, said)
        return said

    def launch(self, *arguments, rules=(), fresh=True, env=None):
        (self.room / "stub.json").write_text(json.dumps({"rules": list(rules), "log": str(self.room / "calls")}))
        (self.room / "calls").unlink(missing_ok=True)
        words = [str(self.repo), "--brief", str(self.room / "brief.md"), "--lenses", "security,scope-realism"] if fresh else []
        kept = {key: value for key, value in os.environ.items() if not re.match("ANTHROPIC_|CLAUDE_|CHIEF_", key)}
        return subprocess.Popen([sys.executable, "-m", "gauntlet_runner", *words, "--run-dir", str(self.run), *arguments], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, cwd=self.room,
                                env={**kept, "PYTHONPATH": f"{HERE.parent / 'src'}{os.pathsep}{HERE / 'stub'}", "PYTHONDONTWRITEBYTECODE": "1", "STUB": str(self.room / "stub.json"), "CLAUDE_CONFIG_DIR": str(self.room / "sign-in"), **(env or {})})

    def cut(self, number, *arguments, rules, count=1):
        """Start a run, send it a signal once it has made `count` calls, and return its status."""
        with self.launch(*arguments, rules=rules) as process:
            self.wait(process, count)
            process.send_signal(number)
            process.communicate(timeout=60)
        return process.returncode

    def wait(self, process, count=1):
        while len(self.calls()) < count and process.poll() is None:
            time.sleep(0.05)

    def calls(self):
        path = self.room / "calls"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def asked(self):
        """Who was called: the capitals each prompt opens with."""
        return ["REVISER" if "PLANNER again" in call["prompt"] else re.search("MAPPER|SYNTHESIZER|PLANNER|CRITIC|FINALIZER|BUILDER", call["prompt"])[0] for call in self.calls()]

    def text(self, name):
        return (self.run / name).read_text()

    def observed(self):
        document = json.loads(self.text("loop-run.json"))
        done = subprocess.run([sys.executable, str(CHIEF / "collectors/gauntlet/validate_observation.py"), str(self.run / "loop-run.json")], capture_output=True, text=True)
        self.assertEqual(done.returncode, 0, done.stdout + done.stderr)
        return document, {stage["id"]: stage for stage in document["lanes"][0]["stages"]}


class PlanTests(Case):
    def test_a_run_that_passes_writes_every_phase(self):
        self.start()
        for name in ("brief.md", "run.json", "log.txt", "map/cart.md", "map/search.md", "architecture.md", "plan.md", "roadmap.json", "decisions.md", "critic/security-r1.json", "critic/scope-realism-r1.json", "final/plan.md", "final/decisions.md", "final/roadmap.json", "final/chief-gen-check.txt", "cost.jsonl"):
            self.assertTrue((self.run / name).is_file(), name)
        self.assertEqual(self.asked().count("CRITIC"), 2)
        self.assertNotIn("REVISER", self.asked())
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.assertFalse((self.repo / "tasks").exists())
        document, stages = self.observed()
        self.assertEqual(document["status"], "complete")
        self.assertEqual({name: stage["status"] for name, stage in stages.items()}, {"map": "passed", "synthesize": "passed", "plan": "passed", "gauntlet": "passed", "revise": "skipped", "final": "passed"})

    def test_a_failing_lens_is_revised_and_judged_again(self):
        self.start(rules=[{"match": "CRITIC.*security|security.*CRITIC", "answer": FAIL, "times": 1}])
        self.assertEqual(self.asked().count("REVISER"), 1)
        self.assertEqual(self.asked().count("CRITIC"), 4)
        self.assertIn("Revised plan", self.text("plan.md"))
        self.assertIn("First plan", self.text("judged/plan-r1.md"))
        self.assertEqual([re.search(r"judged/plan-r\d", call["prompt"])[0][-1] for call, who in zip(self.calls(), self.asked()) if who == "CRITIC"], list("1122"))
        self.assertIn("Revised plan", self.text("revised/plan-r1.md"))
        self.assertTrue((self.run / "judged/roadmap-r1.json").is_file())
        document, stages = self.observed()
        self.assertEqual((stages["gauntlet"]["status"], stages["gauntlet"]["roundSummary"]["observed"], stages["revise"]["status"]), ("passed", 2, "passed"))
        self.assertEqual({finding["status"] for finding in document["findings"]}, {"superseded"})

    def test_the_rounds_are_capped_and_the_minors_kept(self):
        self.start("--rounds", "2", rules=[{"match": "CRITIC", "answer": FAIL}])
        self.assertEqual((self.asked().count("CRITIC"), self.asked().count("REVISER"), self.asked().count("FINALIZER")), (4, 1, 1))
        document, stages = self.observed()
        self.assertEqual((document["status"], stages["gauntlet"]["status"]), ("complete", "capped"))
        self.assertIn("A typo", self.text("decisions.md"))
        self.assertEqual(len([finding for finding in document["findings"] if finding["status"] == "open"]), 4)

    def test_an_answer_that_is_no_verdict_is_one_major(self):
        for answer in ("Looks good to me", "", '{"verdict": "pass"}', '{"verdict": "pass", "findings": [{"severity": "huge", "claim": "x"}]}', '{"findings": ' + "[" * 200000 + "]" * 200000 + "}"):
            with self.subTest(answer):
                self.start("--rounds", "1", "--to", "gauntlet", rules=[{"match": "CRITIC", "answer": answer}])
                found = json.loads(self.text("critic/security-r1.json"))
                self.assertEqual(([finding["severity"] for finding in found["findings"]], found["verdict"]), (["major"], "revise"))
                subprocess.run(["rm", "-r", str(self.run)], check=True)

    def test_a_pass_with_a_major_in_it_does_not_pass(self):
        self.start("--rounds", "1", rules=[{"match": "CRITIC", "answer": {**FAIL, "verdict": "pass"}}])
        self.assertEqual(self.observed()[1]["gauntlet"]["status"], "capped")

    def test_it_stops_where_asked_and_reuses_what_is_there(self):
        self.start("--to", "map")
        self.assertEqual(self.asked(), ["MAPPER", "MAPPER"])
        self.assertEqual(self.observed()[1]["synthesize"]["status"], "not-started")
        (self.run / "map/cart.md").write_text("# Corrected by hand\n")
        self.start(fresh=False)
        self.assertNotIn("MAPPER", self.asked())
        self.assertIn("Corrected by hand", self.text("map/cart.md"))
        self.assertEqual(self.observed()[0]["status"], "complete")
        self.start(fresh=False)
        self.assertEqual(self.calls(), [])
        self.start("--from", "final", fresh=False)
        self.assertEqual(self.asked(), ["FINALIZER"])
        self.assertTrue(list(self.run.glob("earlier/*/final/plan.md")))

    def test_from_the_gauntlet_judges_the_plan_as_it_was_corrected(self):
        self.start(rules=[{"match": "CRITIC", "answer": FAIL, "times": 2}])
        (self.run / "plan.md").write_text("Corrected by hand\n")
        for stage in ("gauntlet", "revise"):
            self.start("--from", stage, "--to", stage, fresh=False)
            self.assertEqual(self.text("plan.md"), "Corrected by hand\n")
            self.assertEqual(self.asked(), ["CRITIC", "CRITIC"])
        kept = [path.read_text() for path in self.run.glob("earlier/*/final/plan.md")] + [path.read_text() for path in self.run.glob("earlier/*/judged/plan-r1.md")]
        self.assertTrue(any("Final plan" in text for text in kept) and any("First plan" in text for text in kept))
        # The rounds that are gone took their calls with them.
        self.assertEqual({len(item["criticSessionIds"]) for item in self.observed()[1]["gauntlet"]["rounds"]}, {1})
        self.start("--from", "plan", "--to", "plan", fresh=False)
        self.assertTrue(any("Corrected by hand" in path.read_text() for path in self.run.glob("earlier/*/plan.md")))

    def test_more_rounds_make_a_new_final(self):
        self.start("--rounds", "1", rules=[{"match": "CRITIC", "answer": FAIL}])
        self.start("--rounds", "3", fresh=False)
        self.assertEqual(self.asked(), ["REVISER", "CRITIC", "CRITIC", "FINALIZER"])
        self.assertEqual(self.observed()[0]["status"], "complete")

    def test_the_brief_brings_its_own_lens(self):
        (self.room / "money.md").write_text("Does it pay?\n")
        (self.room / "RULES.md").write_text("Keep it small.\n")
        (self.room / "brief.md").write_text("# B\n\nlens-file: money.md\nrules: RULES.md\n")
        self.start("--to", "gauntlet")
        self.assertTrue((self.run / "critic/money-r1.json").is_file())
        self.assertTrue(any(str(self.room / "money.md") in call["prompt"] for call in self.calls()))
        self.assertTrue(any(str(self.room / "RULES.md") in call["prompt"] for call in self.calls()))

    def test_rules_in_a_briefs_own_words_are_not_a_file(self):
        (self.room / "brief.md").write_text("# B\n\nRules:\n- keep it small\n\nrules:\n- and kind\n")
        self.assertIn("Standing rules that bind the plan: none.", self.start("--dry-run"))
        (self.room / "brief.md").write_text("# B\n\nrules: NONE.md\n")
        self.assertIn("no such file", self.start("--dry-run", code=2))

    def test_words_before_a_verdict_do_no_harm(self):
        self.start("--to", "gauntlet", rules=[{"match": "CRITIC", "answer": 'Checked the `{id}` route and {"a": 1}.\n' + json.dumps({**FAIL, "verdict": "pass", "findings": []}) + "\nDone {}."}])
        self.assertEqual(self.observed()[1]["gauntlet"]["status"], "passed")

    def test_to_the_gauntlet_judges_a_revision_that_waits(self):
        self.start(rules=[{"match": "round 2", "error": CREDIT, "usd": 0}, {"match": "CRITIC", "answer": FAIL}], code=1)
        self.start("--to", "gauntlet", fresh=False)
        self.assertEqual(self.asked(), ["CRITIC", "CRITIC"])

    def test_a_correction_outlives_the_file_beside_it(self):
        self.start("--to", "final")
        for folder in ("", "final/"):
            (self.run / f"{folder}plan.md").write_text(f"By hand in /{folder}\n")
            (self.run / f"{folder}roadmap.json").unlink()
            self.start("--to", "final", fresh=False)
            self.assertIn(f"By hand in /{folder}\n", [path.read_text() for path in self.run.glob(f"earlier/*/{folder}plan.md")])

    def test_a_plan_corrected_before_its_revision_is_not_the_one_judged(self):
        self.start("--to", "gauntlet", rules=[{"match": "CRITIC", "answer": FAIL}])
        (self.run / "plan.md").write_text("By hand\n")
        self.start("--to", "revise", fresh=False)
        self.assertIn("First plan", self.text("judged/plan-r1.md"))
        self.assertIn("By hand\n", [path.read_text() for path in self.run.glob("earlier/*/plan.md")])

    def test_a_verdict_to_revise_is_no_pass_whatever_it_found(self):
        self.start("--rounds", "1", rules=[{"match": "CRITIC", "answer": {**FAIL, "findings": []}}])
        self.assertIn("NOT PASSED", self.text("log.txt"))
        self.assertEqual(self.observed()[1]["gauntlet"]["status"], "capped")

    def test_the_evidence_and_the_sessions_can_be_checked(self):
        self.start("--to", "map")
        document, _ = self.observed()
        for item in document["evidence"]:
            self.assertEqual(item["sha256"], hashlib.sha256(Path(item["uri"]).read_bytes()).hexdigest())
        ledger = [json.loads(line)["session_id"] for line in self.text("cost.jsonl").splitlines()]
        self.assertEqual([session["externalId"] for session in document["nativeSessions"]], ledger)
        self.assertEqual(len(set(ledger)), 2)

    def test_a_plan_that_is_taken_away_is_made_and_judged_again(self):
        self.start()
        (self.run / "plan.md").unlink()
        self.start(fresh=False)
        self.assertEqual(self.asked(), ["PLANNER", "CRITIC", "CRITIC", "FINALIZER"])

    def test_a_subsystem_is_mapped_in_every_repository_that_has_it(self):
        (self.room / "other/cart").mkdir(parents=True)
        (self.room / "other/cart/a").write_text("a")
        git(self.room / "other", "init", "-q")
        git(self.room / "other", "add", ".")
        git(self.room / "other", "commit", "-qm", "first")
        said = self.start(str(self.room / "other"), "--subsystems", "cart", "--dry-run")
        self.assertIn(f"({self.repo}/cart, {self.room}/other/cart)", said)

    def test_a_rehearsal_may_be_cut_short(self):
        with self.launch("--dry-run") as process:
            process.stdout.close()
            self.assertEqual(process.wait(timeout=60), 0)

    def test_an_unusable_answer_stops_the_run_and_is_kept(self):
        self.assertIn("=== ROADMAP ===", self.start(rules=[{"match": "the PLANNER", "answer": "=== PLAN ===\nonly a plan"}], code=1))
        self.assertIn("only a plan", self.text("unusable/plan.txt"))
        self.assertFalse((self.run / "plan.md").exists())
        self.assertEqual(self.observed()[1]["plan"]["status"], "failed")

    def test_every_phase_is_told_what_its_tools_cannot_find(self):
        self.start("--rounds", "2", rules=[{"match": "CRITIC", "answer": FAIL}])
        for call, who in zip(self.calls(), self.asked()):
            named = re.findall("^- `(/.+)`$", call["prompt"], re.M)
            if who == "SYNTHESIZER":
                self.assertEqual([Path(name).name for name in named], ["brief.md", "cart.md", "search.md"])
            if who == "FINALIZER":
                self.assertEqual([Path(name).name for name in named], ["plan.md", "roadmap.json", "decisions.md", "security-r2.json", "scope-realism-r2.json"][:3] + ["scope-realism-r2.json", "security-r2.json"])
            if "Glob" not in call["options"]["tools"]:
                self.assertTrue(named)
            self.assertTrue(all(Path(name).is_file() for name in named), named)
            self.assertEqual("a field it does not name is refused" in call["prompt"] and '"touches":' in call["prompt"], who in ("PLANNER", "REVISER", "FINALIZER"), who)

    def test_a_refused_roadmap_is_shown_to_the_call_that_can_correct_it(self):
        self.start(rules=[{"match": "the PLANNER", "answer": '=== PLAN ===\np\n=== ROADMAP ===\n{"milestones": []}', "times": 1}])
        self.assertIn('unknown field "milestones"', self.calls()[-1]["prompt"])

    def test_words_after_the_roadmap_do_no_harm(self):
        self.start("--to", "plan", rules=[{"match": "the PLANNER", "answer": '=== PLAN ===\np\n=== ROADMAP ===\n```json\n{"phases": []}\n```\nCounts: none.'}])
        self.assertEqual(json.loads(self.text("roadmap.json")), {"phases": []})

    def test_a_corrected_verdict_may_leave_things_out(self):
        self.start("--to", "gauntlet", "--rounds", "1")
        (self.run / "critic/security-r1.json").write_text(json.dumps({"lens": "security", "round": 1, "verdict": "revise", "findings": [{"id": "mine", "severity": "major", "claim": "By hand"}]}))
        self.start("--to", "gauntlet", fresh=False)
        self.assertEqual(self.observed()[0]["findings"][0]["title"], "By hand")
        (self.run / "critic/security-r1.json").write_text("{}")
        self.assertIn("critic/security-r1.json is not a verdict", self.start("--to", "gauntlet", fresh=False, code=1))
        self.assertFalse((self.run / "loop-run.json").exists())

    def test_an_observation_that_is_not_valid_is_not_written(self):
        self.start("--to", "gauntlet", "--rounds", "1")
        (self.run / "critic/security-r1.json").write_text(json.dumps({"lens": "security", "round": 0, "verdict": "pass", "findings": []}))
        self.assertIn("the observation is not valid", self.start("--to", "gauntlet", fresh=False, code=1))
        self.assertFalse((self.run / "loop-run.json").exists())

    def test_the_projects_chief_knows_are_left_alone(self):
        self.start(env={"CHIEF_REPOS": str(self.room / "repos")})
        self.assertFalse((self.room / "repos").exists())

    def test_other_marker_lines_belong_to_the_document(self):
        self.start("--to", "plan", rules=[{"match": "the PLANNER", "answer": "=== PLAN ===\nfirst\n=== RISKS ===\nlast \ud83d\n=== ROADMAP ===\n{}"}])
        self.assertIn("=== RISKS ===\nlast", self.text("plan.md"))

    def test_every_top_folder_is_mapped_whatever_its_name(self):
        for name in ("my mod", "my-mod", "Größe"):
            (self.repo / name).mkdir()
            (self.repo / name / "a").write_text("a\n")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "folders")
        self.start("--to", "map")
        self.assertEqual(sorted(path.stem for path in self.run.glob("map/*.md")), ["Größe", "cart", "my-mod", "my-mod-2", "search"])
        self.assertTrue(all(Path(call["options"]["cwd"]).is_dir() for call in self.calls()))
        self.assertEqual(len({call["options"]["cwd"] for call in self.calls()}), 5)

    def test_no_phase_that_reads_may_write(self):
        self.start(rules=[{"match": "CRITIC", "answer": FAIL, "times": 1}])
        for call in self.calls():
            self.assertEqual(call["options"]["permission_mode"], "default")
            self.assertFalse({"Write", "Edit"} & set(call["options"]["tools"]))
            self.assertEqual(call["options"]["setting_sources"], [])
            self.assertLessEqual(call["options"]["max_turns"], 80)
            self.assertTrue(call["options"]["strict_mcp_config"])
            self.assertLessEqual({str(self.repo), str(self.run)}, {call["options"]["cwd"], *call["options"]["add_dirs"]})
            self.assertIn(f"Read(/{self.room}/sign-in/**)", call["options"]["disallowed_tools"])
            for rule in ("Bash(git grep *O*)", "Bash(git grep *--op*)", "Bash(git diff *--no-in*)", "Read(~/.ssh/**)"):
                self.assertIn(rule, call["options"]["disallowed_tools"])
            self.assertIn("Bash(git show *--out*)", call["options"]["disallowed_tools"])


class TasklistTests(Case):
    def test_the_report_holds_the_tasklists(self):
        self.start()
        self.assertIn("exit 0", self.text("final/chief-gen-check.txt"))
        self.assertIn("pay-by-card", self.text("final/chief-gen-check.txt"))

    def test_an_item_that_fails_the_contract_is_named_and_can_be_corrected(self):
        bad = {"phases": [{"name": "P", "items": [{"title": "Fine", "description": "d"}, {"title": "Pay by card", "description": "d", "touched": ["x"]}]}]}
        said = self.start(rules=[{"match": "the FINALIZER", "answer": "=== PLAN ===\np\n=== DECISIONS ===\nd\n=== ROADMAP ===\n" + json.dumps(bad)}], code=1)
        self.assertIn("Pay by card", said)
        self.assertNotIn("Fine", self.text("final/chief-gen-check.txt").splitlines()[-1])
        self.assertEqual(self.observed()[1]["final"]["status"], "failed")
        for text in ('{"phases": [', "[]", '{"phases": 3}'):
            (self.run / "final/roadmap.json").write_text(text)
            self.assertIn("chief gen refuses", self.start(fresh=False, code=1))
            self.assertEqual(self.observed()[1]["final"]["status"], "failed")
        del bad["phases"][0]["items"][1]["touched"]
        (self.run / "final/roadmap.json").write_text(json.dumps(bad))
        self.start(fresh=False)
        self.assertEqual(self.calls(), [])
        self.assertEqual(self.observed()[0]["status"], "complete")


class SpendTests(Case):
    def test_a_call_that_could_pass_the_budget_is_not_made(self):
        said = self.start("--budget", "27", "--phase-budget", "map=5,synthesize=5,plan=20", rules=[{"match": "MAPPER", "usd": 4}], code=1)
        self.assertEqual(self.asked(), ["MAPPER", "MAPPER", "SYNTHESIZER"])
        self.assertIn("plan may cost $20", said)
        document, stages = self.observed()
        self.assertEqual((document["status"], stages["plan"]["status"]), ("paused", "paused"))
        self.start("--budget", "200", fresh=False)
        self.assertEqual(self.observed()[0]["status"], "complete")

    def test_calls_side_by_side_share_the_budget(self):
        self.start("--budget", "9", "--phase-budget", "map=5", "--to", "map", rules=[{"match": "MAPPER", "usd": 5}], code=1)
        self.assertEqual(len(self.calls()), 1)
        subprocess.run(["rm", "-r", str(self.run)], check=True)
        self.start("--budget", "9", "--phase-budget", "map=5", "--to", "map", rules=[{"match": "MAPPER", "usd": 1}])
        self.assertEqual(len(self.calls()), 2)

    def test_caps_that_are_not_whole_dollars_still_stop_the_run(self):
        self.assertIn("may cost", self.start("--budget", "25", "--phase-budget", "critic=2.4,plan=15", rules=[{"match": "CRITIC", "answer": FAIL}, {"match": "PLANNER|SYNTH", "usd": 6}], code=1))

    def test_no_call_starts_after_one_has_stopped_the_run(self):
        self.start("--to", "map", "--subsystems", "a,b,c,d,e,f", "--budget", "10", "--phase-budget", "map=5", rules=[{"match": "MAPPER", "error": CREDIT, "usd": 0, "seconds": 0.3}], code=1)
        self.assertEqual(len(self.calls()), 2)

    def test_a_ledger_line_cut_in_half_is_dropped(self):
        self.start("--to", "map")
        with (self.run / "cost.jsonl").open("a") as out:
            out.write('{"label": "map/c')
        self.start(fresh=False)
        self.assertEqual(self.observed()[0]["status"], "complete")

    def test_a_call_without_a_figure_counts_for_its_cap(self):
        self.start("--budget", "9", "--phase-budget", "map=5", "--to", "map", rules=[{"match": "MAPPER", "raises": "the process died"}], code=1)
        self.assertEqual(len(self.calls()), 1)
        self.assertIn("$5.00 of $9 spent", self.text("log.txt"))
        self.assertIn("1 without a figure", self.observed()[0]["runtime"]["summary"])

    def test_every_call_is_on_the_ledger_and_in_the_observation(self):
        self.start(rules=[{"match": "CRITIC", "answer": FAIL, "times": 1}])
        costs = [json.loads(line) for line in self.text("cost.jsonl").splitlines()]
        self.assertEqual(len(costs), len(self.calls()))
        sessions = self.observed()[0]["nativeSessions"]
        for cost, session in zip(costs, sessions):
            self.assertEqual(cost["tokens"], {"input_tokens": 1200, "output_tokens": 300})
            for key in ("label", "model", "session_id", "usd", "tokens", "seconds"):
                self.assertIsNotNone(cost[key])
                self.assertEqual(session["extensions"]["anthropic.agent-sdk"][key], cost[key])

    def test_exhausted_credit_pauses_the_run_and_voids_the_round(self):
        self.start(rules=[{"match": "CRITIC.*security|security.*CRITIC", "error": CREDIT, "usd": 0}], code=1)
        document, stages = self.observed()
        self.assertEqual((document["status"], document["lanes"][0]["status"], stages["gauntlet"]["status"]), ("paused",) * 3)
        self.assertRegex(document["runtime"]["pauseReasons"][0], r"^API credit exhausted \d{4}-\d\d-\d\d \d\d:\d\d UTC$")
        self.assertEqual([session["status"] for session in document["nativeSessions"]].count("failed"), 1)
        self.assertEqual([item["status"] for item in stages["gauntlet"]["rounds"]].count("void"), 1)
        self.assertEqual(stages["gauntlet"]["roundSummary"]["void"], 0)   # the other lens did judge
        self.assertFalse((self.run / "critic/security-r1.json").exists())
        self.start(fresh=False)
        self.assertEqual(self.asked(), ["CRITIC", "FINALIZER"])
        document, stages = self.observed()
        self.assertEqual((document["status"], stages["gauntlet"]["status"], len(document["runtime"]["pauseReasons"])), ("complete", "passed", 1))


    def test_a_round_no_lens_judged_is_void(self):
        self.start("--rounds", "2", rules=[{"match": "round 2", "error": CREDIT, "usd": 0}, {"match": "CRITIC", "answer": FAIL}], code=1)
        summary = self.observed()[1]["gauntlet"]["roundSummary"]
        self.assertEqual((summary["observed"], summary["void"]), (2, 1))

    def test_an_interrupted_or_killed_call_stays_on_the_ledger(self):
        for number, code, said in ((signal.SIGTERM, 1, "Interrupted"), (signal.SIGINT, 1, "Interrupted"), (signal.SIGKILL, -9, "killed")):
            with self.subTest(number):
                self.assertEqual(self.cut(number, "--to", "map", "--subsystems", "cart", "--phase-budget", "map=4", rules=[{"match": "MAPPER", "seconds": 60}]), code)
                self.start("--to", "map", fresh=False)
                costs = [json.loads(line) for line in self.text("cost.jsonl").splitlines()]
                self.assertEqual([(cost["usd"], said in cost["error"]) for cost in costs], [(None, True), (0.5, False)])
                self.assertIn("$4.50 of", self.text("log.txt"))
                self.assertEqual(self.observed()[0]["runtime"]["activeApproximate"], number == signal.SIGKILL)
                self.assertEqual(self.observed()[1]["map"]["status"], "passed")
                subprocess.run(["rm", "-r", str(self.run)], check=True)

    def test_nohup_is_respected(self):
        before = signal.signal(signal.SIGHUP, signal.SIG_IGN)
        try:
            with self.launch("--to", "map", "--subsystems", "cart", rules=[{"match": "MAPPER", "seconds": 1}]) as process:
                self.wait(process)
                process.send_signal(signal.SIGHUP)
                process.communicate(timeout=60)
            self.assertEqual(process.returncode, 0)
        finally:
            signal.signal(signal.SIGHUP, before)

    def test_an_answer_that_came_before_the_stop_is_kept(self):
        with self.launch(rules=[{"match": "the SYNTHESIZER", "lingers": 60}]) as process:
            while not (self.room / "answered").exists() and process.poll() is None:
                time.sleep(0.05)
            for _ in range(3):
                process.send_signal(signal.SIGINT)
            process.communicate(timeout=60)
        self.assertTrue((self.run / "architecture.md").is_file())
        self.assertFalse((self.run / "plan.md").exists())
        self.assertEqual(self.observed()[0]["status"], "paused")

    def test_a_phase_that_was_cut_off_is_not_called_unbegun(self):
        self.cut(signal.SIGHUP, "--to", "map", count=2, rules=[{"match": "MAPPER.*cart", "usd": 1}, {"match": "MAPPER", "seconds": 60}])
        self.assertEqual(self.observed()[1]["map"]["status"], "paused")

    def test_a_run_whose_terminal_is_gone_still_leaves_its_record(self):
        for number in (signal.SIGHUP, signal.SIGINT):
            with self.subTest(number):
                with self.launch("--to", "map", "--subsystems", "cart", rules=[{"match": "MAPPER", "seconds": 60}]) as process:
                    self.wait(process)
                    process.stdout.close()
                    process.send_signal(number)
                    process.wait(timeout=60)
                self.assertEqual(self.observed()[0]["status"], "paused")
                subprocess.run(["rm", "-r", str(self.run)], check=True)

    def test_a_finished_run_that_is_begun_again_and_killed_is_not_complete(self):
        self.start()
        with self.launch("--from", "synthesize", fresh=False, rules=[{"match": "SYNTHESIZER", "seconds": 60}]) as process:
            (self.room / "calls").unlink(missing_ok=True)
            self.wait(process)
            process.kill()
        document, stages = self.observed()
        self.assertEqual((document["status"], stages["map"]["status"], stages["plan"]["status"]), ("incomplete", "passed", "not-started"))

    def test_one_runner_at_a_time(self):
        with self.launch("--to", "map", rules=[{"match": "MAPPER", "seconds": 60}]) as process:
            self.wait(process)
            (self.room / "calls").rename(self.room / "first")
            self.assertIn("another runner", self.start(fresh=False, code=2))
            process.terminate()
            process.communicate(timeout=60)


class ExecuteTests(Case):
    def setUp(self):
        super().setUp()
        (self.repo / "tasks/chief").mkdir(parents=True)
        (self.repo / "tasks/chief/12-pay.json").write_text(json.dumps({"branchName": "chief/12-pay", "userStories": []}))
        (self.repo / ".chief").mkdir()
        (self.repo / ".chief/config").write_text("")
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "tasklist")
        self.base = git(self.repo, "rev-parse", "main")

    def execute(self, *arguments, **rest):
        return self.start("--mode", "execute", "--tasklist", "12", *arguments, **rest)

    def left_alone(self):
        self.assertEqual(git(self.repo, "rev-parse", "main"), self.base)
        self.assertEqual(git(self.repo, "branch", "--show-current"), "main")
        self.assertEqual(git(self.repo, "status", "--porcelain"), "")
        self.assertEqual(len(git(self.repo, "worktree", "list").splitlines()), 1)

    def test_it_builds_judges_and_never_merges(self):
        self.execute("--allow", "npm test:*", "--lock", "./heavy.sh", rules=[{"match": "the BUILDER", "commit": "pay"}, {"match": "CRITIC", "answer": FAIL, "times": 1}])
        self.assertEqual(self.asked(), ["BUILDER", "CRITIC"] * 2)
        self.left_alone()
        self.assertEqual(git(self.repo, "log", "--format=%s", "main..chief/12-pay"), "built\nbuilt")
        builder, critic = self.calls()[:2]
        self.assertEqual(builder["options"]["permission_mode"], "acceptEdits")
        self.assertIn("Bash(./heavy.sh npm test:*)", builder["options"]["allowed_tools"])
        self.assertNotIn("Bash", [rule for rule in builder["options"]["allowed_tools"]])
        self.assertEqual(builder["options"]["add_dirs"], [])
        self.assertIn(f"Edit(/{builder['options']['cwd']}/**)", builder["options"]["allowed_tools"])
        self.assertIn(f"Read(/{self.run}/**)", builder["options"]["allowed_tools"])
        self.assertIn(f"Read(/{self.repo}/**)", builder["options"]["allowed_tools"])
        self.assertFalse({"Edit", "Write", "Read"} & set(builder["options"]["allowed_tools"]))
        self.assertIn("`./heavy.sh .chief/verify.sh`, `./heavy.sh npm test`", builder["prompt"])
        self.assertIn("major = an acceptance criterion", critic["prompt"])
        self.assertIn("Bash(./heavy.sh npm test:*)", critic["options"]["allowed_tools"])
        self.assertEqual(critic["at"], git(self.repo, "rev-parse", "chief/12-pay~1"))
        self.assertIn("## chief/12-pay", builder["head"])
        self.assertIn("## HEAD (no branch)", critic["head"])
        self.assertNotEqual(builder["options"]["cwd"], critic["options"]["cwd"])
        self.assertFalse({"Write", "Edit"} & set(critic["options"]["tools"]))
        document, stages = self.observed()
        self.assertEqual((document["status"], list(stages), stages["execute"]["roundSummary"]["observed"]), ("complete", ["map", "synthesize", "plan", "gauntlet", "revise", "final", "execute"], 2))
        self.assertEqual(stages["map"]["status"], "skipped")

    def test_from_execute_builds_again_on_its_own_branch(self):
        built = [{"match": "the BUILDER", "commit": "pay"}]
        self.execute(rules=built)
        self.start("--from", "execute", fresh=False, rules=built)
        self.assertEqual(self.asked(), ["BUILDER", "CRITIC"])
        self.assertTrue(list(self.run.glob("earlier/*/build/12-pay/round-1/report.md")))
        self.left_alone()

    def test_each_tasklist_counts(self):
        (self.repo / "tasks/chief/13-ship.json").write_text('{"branchName": "chief/13-ship"}')
        built = {"match": "the BUILDER", "commit": "pay"}
        self.start("--mode", "execute", "--tasklist", "13", rules=[built])
        self.execute(fresh=False, rules=[built, {"match": "CRITIC", "error": CREDIT}], code=1)
        self.assertEqual(self.observed()[1]["execute"]["status"], "paused")
        self.start(fresh=False, rules=[built, {"match": "CRITIC", "answer": FAIL}])
        self.assertEqual(self.observed()[1]["execute"]["status"], "capped")

    def test_a_tasklist_left_half_built_is_not_done(self):
        (self.repo / "tasks/chief/13-ship.json").write_text('{"branchName": "chief/13-ship"}')
        self.cut(signal.SIGKILL, "--mode", "execute", "--tasklist", "12", rules=[{"match": "the BUILDER", "seconds": 60}])
        built = {"match": "the BUILDER", "commit": "pay"}
        self.start("--tasklist", "13", fresh=False, rules=[built])
        self.assertEqual(len(git(self.repo, "worktree", "list").splitlines()), 1)
        self.assertEqual((self.observed()[0]["status"], self.observed()[1]["execute"]["status"]), ("incomplete", "queued"))
        self.start("--tasklist", "12", fresh=False, rules=[built])
        self.assertEqual(self.observed()[0]["status"], "complete")
        self.start("--from", "execute", fresh=False, rules=[built])
        self.assertEqual({item["phase"] for item in self.observed()[1]["execute"]["rounds"] if item["status"] == "passed"}, {"12-pay", "13-ship"})

    def test_planning_again_after_a_build_plans_and_does_not_build(self):
        self.start()
        self.start("--mode", "execute", "--tasklist", "12", fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.start("--from", "plan", fresh=False)
        self.assertEqual(self.asked(), ["PLANNER", "CRITIC", "CRITIC", "FINALIZER"])
        self.assertEqual((self.observed()[0]["status"], self.observed()[1]["execute"]["status"]), ("complete", "skipped"))
        self.start("--mode", "execute", "--from", "plan", fresh=False, code=2)
        self.start("--from", "execute", "--mode", "plan", fresh=False, code=2)

    def test_a_tasklist_may_not_name_the_base_as_its_branch(self):
        (self.repo / "tasks/chief/12-pay.json").write_text('{"branchName": "main"}')
        self.assertIn("names the base branch main as its own", self.execute(code=1))

    def test_the_base_is_what_is_checked_out_when_it_builds(self):
        git(self.repo, "checkout", "-qb", "other")
        git(self.repo, "commit", "-q", "--allow-empty", "-m", "other work")
        self.start("--to", "map")
        git(self.repo, "checkout", "-q", "main")
        self.execute(fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.assertEqual(git(self.repo, "log", "--format=%s", "main..chief/12-pay"), "built")
        self.assertIn("base branch `main`", self.calls()[1]["prompt"])

    def test_what_is_left_can_be_applied(self):
        for name, before in (("blank", b"a\nb\n\n"), ("crlf", b"a\r\nb\r\n"), ("latin", b"caf\xe9\nb\n"), ("binary", b"\x00\x01")):
            (self.repo / name).write_bytes(before)
        git(self.repo, "add", ".")
        git(self.repo, "commit", "-qm", "files")
        self.base = git(self.repo, "rev-parse", "main")
        after = {"blank": "x\nb\n\n", "crlf": "x\r\nb\r\n", "latin": "x\xe9\nb\n", "binary": "\x00\x02\xff"}
        self.execute(rules=[{"match": "the BUILDER", "change": after}])
        self.left_alone()
        git(self.repo, "apply", str(self.run / "build/12-pay/left-1.patch"))
        for name, text in after.items():
            self.assertEqual((self.repo / name).read_bytes(), text.encode("latin-1"))

    def test_a_tasklist_that_is_not_json_is_said_and_recorded(self):
        (self.repo / "tasks/chief/12-pay.json").write_text("{")
        self.assertIn("is not a tasklist", self.execute(code=1))
        self.assertEqual(self.observed()[1]["execute"]["status"], "failed")

    def test_five_rounds_at_most(self):
        self.execute(rules=[{"match": "the BUILDER", "commit": "pay"}, {"match": "CRITIC", "answer": FAIL}])
        self.assertEqual(self.asked().count("BUILDER"), 5)
        self.assertEqual(self.observed()[1]["execute"]["status"], "capped")
        self.assertIn("NOT PASSED", self.text("log.txt"))
        self.left_alone()
        self.start("--from", "execute", fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.assertIn(f"last judged in `{self.run}/earlier/1/build/12-pay/round-5/verdict.json`", self.calls()[0]["prompt"])

    def test_a_dependency_that_is_not_merged_is_said(self):
        (self.repo / "tasks/chief/12-pay.json").write_text('{"dependsOn": ["11-cart", "10-done"]}')
        (self.repo / "tasks/chief/completed").mkdir()
        (self.repo / "tasks/chief/completed/10-done.json").write_text("{}")
        said = self.execute(rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.assertIn("depends on 11-cart, not merged", said)
        self.assertIn("from main", said)

    def test_nothing_committed_is_a_blocker_no_critic_is_paid_for(self):
        self.execute(rules=[{"match": "the BUILDER", "leave": "half", "times": 5}])
        self.assertNotIn("CRITIC", self.asked())
        self.assertIn("nothing-committed", self.text("build/12-pay/round-1/verdict.json"))
        self.assertIn("not committed", self.text("build/12-pay/left-1.patch"))
        self.left_alone()

    def test_more_rounds_after_a_build_judge_the_plan(self):
        self.start("--rounds", "1", rules=[{"match": "CRITIC", "answer": FAIL}])
        self.start("--mode", "execute", "--tasklist", "12", fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.start("--rounds", "2", fresh=False)
        self.assertEqual(self.asked(), ["REVISER", "CRITIC", "CRITIC", "FINALIZER"])
        self.assertEqual(self.observed()[1]["execute"]["status"], "skipped")

    def test_a_build_needs_no_brief(self):
        self.start(str(self.repo), "--mode", "execute", "--tasklist", "12", "--turns", "build=300", fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.assertEqual(self.observed()[0]["title"], "Build 12")
        self.assertEqual(self.calls()[0]["options"]["max_turns"], 300)

    def test_a_second_attempt_does_not_cost_the_first_ones_work(self):
        for number in (1, 2):
            self.execute(rules=[{"match": "the BUILDER", "leave": f"half-{number}", "raises": "cut off"}], fresh=number == 1, code=1)
        self.assertIn("half-1", self.text("build/12-pay/left-1.patch"))
        self.assertIn("half-2", self.text("build/12-pay/left-2.patch"))
        self.start(fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.assertIn("build/12-pay/left-1.patch`", self.calls()[0]["prompt"])

    def test_what_cannot_be_saved_is_not_thrown_away(self):
        said = self.execute(rules=[{"match": "the BUILDER", "leave": "half", "lock": True, "raises": "cut off"}], code=1)
        room = Path(re.search("its worktree stays: (.+)", said)[1])
        self.addCleanup(subprocess.run, ["rm", "-r", str(room.parent)])
        self.assertTrue((room / "half").is_file())

    def test_a_branch_that_was_merged_is_not_made_again_empty(self):
        built = [{"match": "the BUILDER", "commit": "pay"}]
        self.execute(rules=built)
        git(self.repo, "merge", "-q", "chief/12-pay")
        git(self.repo, "branch", "-d", "chief/12-pay")
        self.assertIn("is gone", self.start(fresh=False, code=1))
        self.start("--from", "execute", fresh=False, rules=built)

    def test_a_branch_it_did_not_make_is_refused(self):
        git(self.repo, "branch", "chief/12-pay")
        self.assertIn("did not make it", self.execute(code=1))
        self.assertEqual(self.calls(), [])

    def test_a_failed_builder_leaves_no_worktree(self):
        self.execute(rules=[{"match": "the BUILDER", "raises": "died", "leave": "half"}], code=1)
        self.left_alone()
        self.assertTrue((self.run / "build/12-pay/left-1.patch").is_file())

    def test_a_stopped_builder_leaves_no_worktree(self):
        self.assertEqual(self.cut(signal.SIGTERM, "--mode", "execute", "--tasklist", "12", rules=[{"match": "the BUILDER", "leave": "half", "seconds": 60}]), 1)
        self.left_alone()
        self.assertEqual(self.observed()[0]["status"], "paused")

    def test_a_killed_builder_is_cleared_away_by_the_next_run(self):
        self.assertEqual(self.cut(signal.SIGKILL, "--mode", "execute", "--tasklist", "12", rules=[{"match": "the BUILDER", "leave": "half", "seconds": 60}]), -9)
        self.assertEqual(len(git(self.repo, "worktree", "list").splitlines()), 2)
        self.start(fresh=False, rules=[{"match": "the BUILDER", "commit": "pay"}])
        self.left_alone()
        self.assertIn("not committed", self.text("build/12-pay/left-1.patch"))

    def test_it_goes_on_with_its_own_branch(self):
        self.execute(rules=[{"match": "the BUILDER", "commit": "pay"}, {"match": "CRITIC", "error": CREDIT}], code=1)
        self.execute(fresh=False)
        self.assertEqual(self.asked(), ["CRITIC"])
        self.assertEqual(self.observed()[0]["status"], "complete")

    def test_a_planned_tasklist_is_built_in_the_same_run(self):
        self.start("--mode", "plan+execute", "--tasklist", "13", "--budget", "200", rules=[{"match": "the BUILDER", "commit": "cart/b"}])
        self.assertTrue(git(self.repo, "log", "--format=%s", "main..chief/13-cart-opens-on-a-phone"))
        self.assertEqual(self.observed()[0]["status"], "complete")
        self.left_alone()


class RefusalTests(Case):
    def test_a_file_that_cannot_be_read_is_named(self):
        (self.room / "brief.md").write_bytes(b"caf\xe9")
        self.assertRegex(self.start(code=2), "^gauntlet-runner: .*brief.md cannot be read")
        self.run.mkdir()
        (self.run / "run.json").write_text("{")
        self.assertRegex(self.start(fresh=False, code=2), "^gauntlet-runner: .*run.json: ")

    def test_what_cannot_start_says_why(self):
        for arguments, said in ((["--mode", "execute"], "needs --tasklist"), (["--budget", "0"], "amount in dollars"), (["--budget", "nan"], "amount in dollars"), (["--from", "final", "--to", "map"], "comes after"), (["--lens-file", "none.md"], "no such file"), (["--subsystems", "../x"], "cannot name a file")):
            with self.subTest(arguments):
                self.assertIn(said, self.start(*arguments, code=2))
                self.assertFalse(self.run.exists())


if __name__ == "__main__":
    unittest.main()
