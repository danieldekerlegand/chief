import copy
import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from collectors.gauntlet.validate_observation import validate_schema
from collectors.portfolio.collect import scan_projects
from collectors.portfolio.correlate import correlate

CONTRACTS = ROOT / "packages" / "contracts"


def session(name, **fields):
    return {"schemaVersion": "chief.native-session/v1", "id": f"claude:{name}", "provider": "claude", "externalId": name,
            "status": "active", "observedAt": "2026-01-02T03:04:05Z", "attribution": "provider-cli", "links": [],
            "extensions": {"projectPath": fields.pop("cwd", None)}, **fields}


class CorrelateTests(unittest.TestCase):
    def setUp(self):
        self.projects = [
            {"id": "orchard", "activity": {"checkouts": [{"path": "/w/orchard", "branch": "main", "main": True}, {"path": "/elsewhere/pear", "branch": "pear", "main": False}]}},
            {"id": "or", "activity": {"checkouts": [{"path": "/w/or", "branch": "main", "main": True}, {"path": "/w/orchard/vendor/or", "branch": "main", "main": False}]}},
        ]
        run = json.loads((CONTRACTS / "fixtures/insimul-current-lanes.json").read_text())
        self.assets, self.ui = run["nativeSessions"]
        run["project"] = "orchard"
        self.runs = [run]

    def result(self, item):
        before = copy.deepcopy(self.runs)
        correlate([item], self.projects, self.runs)
        self.assertEqual(self.runs, before)
        schema = CONTRACTS / "native-session.schema.json"
        self.assertEqual(validate_schema(item, json.loads(schema.read_text()), schema_path=schema), [])
        return item["extensions"]["correlation"]

    def test_the_innermost_checkout_names_the_project(self):
        for cwd, project, branch in [("/w/orchard/src", "orchard", "main"), ("/elsewhere/pear", "orchard", "pear"),
                                     ("/w/orchard/vendor/or/x", "or", "main"), ("/w/orchards", None, None), (None, None, None)]:
            found = self.result(session("a", cwd=cwd))
            self.assertEqual((found["project"], found["branch"], found["loopRunId"]), (project, branch, None), cwd)
            self.assertEqual(found["basis"], "directory" if project else None)

    def test_the_same_session_takes_the_stage_it_was_recorded_on(self):
        self.assets["externalId"] = "abc"
        item = session("abc")
        self.assertEqual(self.result(item)["basis"], "session")
        self.assertEqual(item["links"], self.assets["links"])
        other = session("abc", id="codex:abc", provider="codex")
        self.assertIsNone(self.result(other)["loopRunId"])

    def used(self, name, cwd, began="2026-10-18T00:00:00Z", ended=None):
        item = session(name, cwd=cwd)
        item["extensions"].update(startedAt=began, endedAt=ended, updatedAt=ended or began)
        return item

    def test_a_worktree_the_lane_used_proves_it_and_no_more(self):
        self.assets["worktree"] = "/elsewhere/pear"
        item = self.used("a", "/elsewhere/pear/src")
        self.assertEqual(self.result(item)["basis"], "worktree")
        self.assertEqual(item["links"], [{"laneId": "assets"}])
        # Over before the loop opened, or with no time at all: the same place proves nothing.
        self.assertIsNone(self.result(self.used("b", "/elsewhere/pear", "2026-01-01T00:00:00Z", "2026-01-02T00:00:00Z"))["loopRunId"])
        self.assertIsNone(self.result(session("c", cwd="/elsewhere/pear"))["loopRunId"])
        # A listing gives no last activity: a running session is alive now, and a finished one proves nothing.
        for more, linked in (({"status": "active"}, True), ({"status": "complete"}, False)):
            item = self.used("h", "/elsewhere/pear", None); item.update(more, observedAt="2026-10-21T12:00:00Z")
            item["extensions"].update(updatedAt=None, startedAt="2026-10-20T00:00:00Z", native={"pid": 7})
            self.assertEqual(bool(self.result(item)["loopRunId"]), linked, more)
        # Nor does a loop last seen in October claim what began in December, whatever it still says.
        self.assertIsNone(self.result(self.used("g", "/elsewhere/pear", "2026-12-01T00:00:00Z"))["loopRunId"])
        # A finished loop does not claim what used its worktree afterwards.
        lane = next(lane for lane in self.runs[0]["lanes"] if lane["id"] == "assets")
        lane["status"], self.runs[0]["observedAt"] = "complete", "2026-12-24T00:00:00Z"
        ends = [item for stage in lane["stages"] for item in stage.get("rounds", [])]
        for item in ends: item["completedAt"] = None
        self.assertIsNone(self.result(self.used("d", "/elsewhere/pear"))["loopRunId"])
        ends[0]["completedAt"] = "2026-10-20T00:00:00Z"
        self.assertIsNone(self.result(self.used("e", "/elsewhere/pear", "2026-12-01T00:00:00Z"))["loopRunId"])
        self.assertEqual(self.result(self.used("f", "/elsewhere/pear"))["basis"], "worktree")

    def test_neither_a_branch_nor_the_main_checkout_proves_a_lane(self):
        self.assets["worktree"] = "/w/orchard"; self.assets["branch"] = "main"
        found = self.result(self.used("a", "/w/orchard"))
        self.assertEqual((found["branch"], found["loopRunId"], found["basis"]), ("main", None, "directory"))

    def test_a_session_that_ran_on_no_branch_is_on_none(self):
        item = session("a", cwd="/w/orchard"); item["extensions"]["native"] = {"detached": True}
        self.assertIsNone(self.result(item)["branch"])

    def test_two_runs_that_record_one_session_leave_it_unlinked(self):
        item = self.used("a", "/w/orchard"); self.assets["id"] = item["id"]
        self.assertIsNotNone(self.result(self.used("a", "/w/orchard"))["loopRunId"])
        self.runs.append({**copy.deepcopy(self.runs[0]), "id": "another-run"})
        found = self.result(item)
        self.assertEqual((item["links"], found["loopRunId"], found["candidates"]), ([], None, 2))

    def test_two_lanes_that_fit_leave_it_unlinked(self):
        self.assets["worktree"] = self.ui["worktree"] = "/elsewhere/pear"
        item = self.used("a", "/elsewhere/pear")
        found = self.result(item)
        self.assertEqual((item["links"], found["loopRunId"], found["candidates"], found["basis"]), ([], None, 2, "directory"))

    def test_a_worktree_beside_its_repository_is_not_another_one(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve(); repo = root / "orchard"; repo.mkdir()
            for args in (["init", "-q"], ["commit", "-q", "--allow-empty", "-m", "x"], ["worktree", "add", "-q", str(root / "a-feature")]):
                subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=repo, check=True, capture_output=True)
            self.assertEqual([project["name"] for project in scan_projects(root, set(), ["ROADMAP.md"])[0]], ["orchard"])
            self.assertEqual([project["name"] for project in scan_projects(root, {"orchard"}, ["ROADMAP.md"])[0]], ["a-feature"])

    def test_a_session_that_began_another_run_is_on_the_one_that_goes_on(self):
        self.assets["externalId"] = "abc"
        ended = copy.deepcopy(self.runs[0]) | {"id": "ended", "status": "complete"}
        self.runs.insert(0, ended)
        self.assertEqual(self.result(session("abc"))["loopRunId"], self.runs[1]["id"])
        self.runs[1] = self.runs[1] | {"status": "cancelled"}
        self.assertIsNone(self.result(session("abc"))["loopRunId"])

    def test_every_layout_is_one_project_and_holds_its_own_sessions(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve() / "ws"; root.mkdir()
            git = lambda cwd, *args: subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=cwd, check=True, capture_output=True)
            seed = root.parent / "seed"; seed.mkdir(); git(seed, "init", "-q", "-b", "main"); git(seed, "commit", "-q", "--allow-empty", "-m", "x")
            git(root, "clone", "-q", "--bare", str(seed), "bare.git")
            for name in ("bare-a", "bare-b"): git(root / "bare.git", "worktree", "add", "-q", "-b", name, str(root / name))
            for name in ("away-a", "away-b"): git(seed, "worktree", "add", "-q", "-b", name, str(root / name))
            git(root, "clone", "-q", "--separate-git-dir", str(root.parent / "store"), str(seed), "apart")
            (root / "linked").symlink_to(root / "apart")
            git(root / "apart", "clone", "-q", str(seed), "engine")
            (root / "a-link").symlink_to(root / "apart")
            folder = root / "folder"; folder.mkdir(); git(folder, "clone", "-q", "--bare", str(seed), ".bare"); (folder / ".git").write_text("gitdir: ./.bare\n"); git(folder, "worktree", "add", "-q", "-b", "inside", "tree")
            projects = scan_projects(root, set(), ["ROADMAP.md"])[0]
            self.assertEqual([project["name"] for project in projects], ["apart", "away-a", "bare-a", "folder"])
            self.assertEqual(projects[-1]["path"], str(folder / "tree"))
            # A bare repository has no main checkout, so each of its worktrees may be a lane's own.
            self.assertEqual({Path(x["path"]).name: x["main"] for project in projects for x in project["activity"]["checkouts"]},
                             {"apart": True, "seed": True, "away-a": False, "away-b": False, "bare-a": False, "bare-b": False, "tree": False, "folder": True})
            (root / "apart/src").mkdir(); (root / "apart/engine/src").mkdir()
            for cwd, project, branch in ((root / "apart/src", "apart", "main"), (root / "apart/engine/src", "apart", None), (root / "apart/.claude/worktrees/gone", "apart", None), (root / "bare-b", "bare-a", "bare-b"), (folder, "folder", None)):
                item = session("a", cwd=str(cwd)); correlate([item], projects, [])
                self.assertEqual((item["extensions"]["correlation"]["project"], item["extensions"]["correlation"]["branch"]), (project, branch), cwd)

    def test_a_scanned_project_lists_its_checkouts(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d).resolve(); repo = root / "ws" / "orchard"; repo.mkdir(parents=True)
            def git(*args): subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@t", *args], cwd=repo, check=True, capture_output=True)
            git("init", "-q", "-b", "main"); git("commit", "-q", "--allow-empty", "-m", "x")
            git("worktree", "add", "-q", "-b", "pear", str(root / "pear")); git("worktree", "add", "-q", "--detach", str(root / "loose"))
            activity = scan_projects(root / "ws", set(), ["ROADMAP.md"])[0][0]["activity"]
            self.assertEqual(activity["worktrees"], 3)
            self.assertEqual({x["path"]: x["branch"] for x in activity["checkouts"]}, {str(repo): "main", str(root / "pear"): "pear", str(root / "loose"): None})


if __name__ == "__main__":
    unittest.main()
