import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from collect import REPO_ROOT, collect, external_runs, gauntlet_compendium, link_gauntlet_runs, loop_run_manifests, roadmap_items, research_sources, readme_trackers, tracker_runs
from collectors.gauntlet.validate_observation import validate, validate_schema

TRACKER=Path(__file__).resolve().parents[3]/'packages/contracts/fixtures/readme-tracker.json'
PORTFOLIO=TRACKER.parents[1]/'portfolio.schema.json'
FIXTURE=Path(__file__).resolve().parents[3]/'packages/contracts/fixtures/insimul-current-lanes.json'

class CollectorTests(unittest.TestCase):
    def test_roadmap_statuses(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "ROADMAP.md").write_text("| Status | Milestone |\n|---|---|\n| ✅ | Shipped |\n| 🚧 | Building |\n| ⬜ | Later |\n")
            items, _ = roadmap_items(root, "demo", ["ROADMAP.md"])
            self.assertEqual([x["status"] for x in items], ["complete", "active", "planned"])

    def test_tracker_is_optional_and_computes_milestones(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); loop = root / "loop"; loop.mkdir()
            (loop / "state.json").write_text(json.dumps({"title":"Loop","status":"running","milestones":[{"status":"done"},{"status":"queued"}]}))
            runs = tracker_runs(root)
            self.assertEqual(runs[0]["progress"], 50)
            self.assertEqual(runs[0]["status"], "active")

    def test_private_run_and_research_manifests(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); (root / "runs").mkdir(); (root / "sources").mkdir()
            (root / "runs" / "one.json").write_text(json.dumps({"updated":"now","runs":[{"id":"r","title":"Run","status":"paused","source":"x"}]}))
            (root / "sources" / "one.json").write_text(json.dumps({"id":"s","coverage":{"discovered":3,"analyzed":1},"items":[{"id":"v","title":"Video","analysis":{"status":"reviewed","lessons":["L"],"actions":["A"]}}]}))
            self.assertIsNone(external_runs(root, "runs/*.json")[0]["progress"])
            sources, research = research_sources(root, "sources/*.json")
            self.assertIn("discovered=3", sources[0]["message"])
            self.assertEqual(research[0]["actions"], ["A"])

    def test_gauntlet_compendium_keeps_proposals_unscheduled(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); path = root / "README.md"
            path.write_text("### demo\n| Loop | What it does | Completed? |\n|---|---|---|\n| [Do it](demo.md#do-it)<br>*proposed* | Fix it. | Not started (shrunk, priority now) |\n")
            loops = gauntlet_compendium(path)
            self.assertEqual(len(loops), 1)
            self.assertEqual(loops[0]["status"], "proposed")
            self.assertTrue(loops[0]["approvalRequired"])
            self.assertEqual(loops[0]["priority"], "now")

    def test_gauntlet_status_does_not_call_not_completed_complete(self):
        with tempfile.TemporaryDirectory() as d:
            path = Path(d) / "README.md"
            path.write_text("### demo\n| Loop | What it does | Completed? |\n|---|---|---|\n| [Stopped](existing.md#stopped)<br>*existing* | Tried. | Not completed (stopped) |\n")
            self.assertEqual(gauntlet_compendium(path)[0]["status"], "incomplete")

    def test_gauntlet_links_matching_live_run(self):
        loops=[{"id":"x","project":"insimul","title":"Insimul Unreal Round"}]
        runs=[{"id":"run:x","project":"insimul","title":"Insimul Unreal Round","status":"active","progress":40,"source":"tracker"}]
        link_gauntlet_runs(loops, runs)
        self.assertEqual(loops[0]["linkedRuns"], ["run:x"])
        self.assertEqual(loops[0]["live"]["progress"], 40)

    def test_loop_run_manifest(self):
        with tempfile.TemporaryDirectory() as d:
            source=Path(__file__).resolve().parents[3]/'packages/contracts/fixtures/insimul-current-lanes.json'
            root=Path(d); (root/'runs').mkdir(); (root/'runs'/'x.json').write_text(source.read_text())
            runs, issues=loop_run_manifests(root,'runs/*.json')
            self.assertEqual(issues, []); imported=runs[0]
            self.assertEqual(imported['id'],'insimul:dual-native-lanes-2026-10-17')
            self.assertEqual(validate(imported), [])

    def test_a_file_that_is_not_a_valid_loop_run_is_named(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/'runs').mkdir()
            (root/'runs'/'invalid.json').write_text(json.dumps({"schemaVersion":"chief.loop-run/v1","id":"x","lanes":["not a lane"]}))
            (root/'runs'/'other.json').write_text(json.dumps({"schemaVersion":"chief.loop-run/v2"}))
            (root/'runs'/'torn.json').write_text('{"schemaVersion":')
            runs, issues=loop_run_manifests(root,'runs/*.json')
            self.assertEqual(runs,[])
            self.assertEqual([Path(issue.split(": ")[0]).name for issue in issues],['invalid.json','other.json','torn.json'])

    def test_loop_run_patterns_may_be_absolute_home_relative_or_a_list(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); private=root/'private'; elsewhere=root/'home'/'run'; private.mkdir(); elsewhere.mkdir(parents=True)
            (elsewhere/'run.json').write_text(FIXTURE.read_text())
            with patch.dict('os.environ',{'HOME':str(root/'home')}):
                for patterns in (str(elsewhere/'*.json'), '~/run/*.json', ['none/*.json','~/run/*.json',str(elsewhere/'*.json')]):
                    runs, issues=loop_run_manifests(private,patterns)
                    self.assertEqual((len(runs),issues),(1,[]),patterns)

    def test_a_lost_loop_run_degrades_its_source(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/'runs').mkdir(); (root/'runs'/'torn.json').write_text('{')
            config=root/'config.json'
            config.write_text(json.dumps({"workspace":{"root":d},"private":{"root":d,"loopRuns":"runs/*.json"}}))
            source=next(x for x in collect(config)["sources"] if x["id"]=="loop-runs")
            self.assertEqual(source["status"],"degraded")
            self.assertIn("torn.json",source["message"])

    def test_readme_trackers_are_read_and_unreadable_ones_are_named(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            def repo(name, text, renderer=None):
                (root / name / ".github/roadmap").mkdir(parents=True); (root / name / "scripts").mkdir()
                (root / name / ".git").mkdir()
                if text is not None: (root / name / ".github/roadmap/roadmap.json").write_text(text)
                if renderer is not None: (root / name / "scripts/roadmap-tracker.mjs").write_bytes(renderer)
            ours = (REPO_ROOT / "scripts/roadmap-tracker.mjs").read_bytes()
            good = json.loads(TRACKER.read_text())
            repo("good", json.dumps(good), ours)
            repo("drifted", json.dumps({**good, "schemaVersion": "chief.readme-tracker/v0"}), ours + b" ")
            repo("invalid", json.dumps({**good, "items": [{**good["items"][0], "status": "finished"}]}))
            repo("broken", "{")
            repo("none", None)
            config = root / "portfolio.json"
            config.write_text(json.dumps({"workspace": {"root": d}}))
            snapshot = collect(config)
            found = {entry["project"]: entry for entry in snapshot["trackers"]}
            self.assertEqual(sorted(found), ["broken", "drifted", "good", "invalid"])
            self.assertEqual(found["good"]["state"], good)
            self.assertEqual(found["good"]["counts"], {"done": 1, "decision": 1, "in-progress": 1})
            self.assertEqual({name: entry["renderer"] for name, entry in found.items()}, {"good": "identical", "drifted": "drifted", "invalid": "absent", "broken": "absent"})
            self.assertIsNone(found["good"]["issue"])
            for name in ("invalid", "broken"):
                self.assertIsNone(found[name]["state"]); self.assertIsNone(found[name]["counts"])
                self.assertTrue(found[name]["issue"])
            self.assertEqual(validate_schema(snapshot, json.loads(PORTFOLIO.read_text()), schema_path=PORTFOLIO), [])
            source = next(x for x in snapshot["sources"] if x["id"] == "readme-trackers")
            self.assertEqual(source["status"], "degraded")
            self.assertIn("2 read", source["message"])
            self.assertIn("finished", source["message"])
            self.assertIn("drifted: renderer", source["message"])

    def test_nav_links_read_url_or_href(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            for key in ("a","b"):
                (root/key).mkdir(); (root/key/'state.json').write_text('{"status":"running"}')
            (root/'nav.json').write_text(json.dumps({"nav":[{"key":"a","href":"a/"},{"key":"b","url":"b/","href":"old/"}]}))
            self.assertEqual({x["id"]:x["url"] for x in tracker_runs(root)},{"vibe:a":"a/","vibe:b":"b/"})

if __name__ == "__main__": unittest.main()
