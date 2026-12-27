import json
import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from collect import REPO_ROOT, about, collect, evidence_state, external_runs, gauntlet_compendium, link_gauntlet_runs, loop_run_manifests, roadmap_items, research_sources, readme_trackers
from collectors.gauntlet.validate_observation import validate, validate_schema

TRACKER=Path(__file__).resolve().parents[3]/'packages/contracts/fixtures/readme-tracker.json'
MARKET=TRACKER.with_name("market.json")
PORTFOLIO=TRACKER.parents[1]/'portfolio.schema.json'
FIXTURE=Path(__file__).resolve().parents[3]/'packages/contracts/fixtures/insimul-current-lanes.json'

class CollectorTests(unittest.TestCase):
    def test_roadmap_statuses(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            (root / "ROADMAP.md").write_text("| Status | Milestone |\n|---|---|\n| ✅ | Shipped |\n| 🚧 | Building |\n| ⬜ | Later |\n")
            items, _ = roadmap_items(root, "demo", ["ROADMAP.md"])
            self.assertEqual([x["status"] for x in items], ["complete", "active", "planned"])

    def test_private_run_and_research_manifests(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d); (root / "runs").mkdir(); (root / "sources").mkdir()
            (root / "runs" / "one.json").write_text(json.dumps({"updated":"now","runs":[{"id":"r","title":"Run","status":"paused","source":"x"}]}))
            (root / "sources" / "one.json").write_text(json.dumps({"id":"s","coverage":{"discovered":3,"analyzed":1},"items":[{"id":"v","title":"Video","analysis":{"status":"reviewed","lessons":["L"],"actions":["A"]}}]}))
            self.assertIsNone(external_runs(root, "runs/*.json")[0][0]["progress"])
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

    def test_evidence_is_read_only_beside_its_record(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/'run/.git').mkdir(parents=True); (root/'secret').write_text('x'); (root/'run/.git/config').write_text('x'); (root/'run/link').symlink_to(root/'secret'); (root/'run/a').write_text('x')
            state=lambda uri, digest='0'*64: evidence_state(root/'run', {"uri": uri, "sha256": digest})
            self.assertEqual([state(uri) for uri in ('../secret',str(root/'secret'),'link','.git/config','a\0b')], ['unread']*5)
            with (root/'run/big').open('wb') as big: big.truncate(64_000_001)
            self.assertEqual(state('big'), 'large')
            self.assertEqual([state('a'),state('a',None),state('none'),state('s3://a/b')], ['changed','unchecked','missing','remote'])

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
                for patterns, said in ((str(elsewhere/'*.json'),[]), ('~/run/*.json',[]), (['none/*.json','~/run/*.json',str(elsewhere/'*.json')],['none/*.json: no such file or folder'])):
                    runs, issues=loop_run_manifests(private,patterns)
                    self.assertEqual((len(runs),issues),(1,said),patterns)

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
            repo("chief", json.dumps(good), ours + b" "); (root / "chief/engine").mkdir(); (root / "chief/engine/driver.sh").touch()
            config = root / "portfolio.json"
            config.write_text(json.dumps({"workspace": {"root": d}}))
            snapshot = collect(config)
            found = {entry["project"]: entry for entry in snapshot["trackers"]}
            self.assertEqual(sorted(found), ["broken", "chief", "drifted", "good", "invalid"])
            self.assertEqual(found["good"]["state"], good)
            self.assertEqual(found["good"]["counts"], {"done": 1, "decision": 1, "in-progress": 1})
            self.assertEqual({name: entry["renderer"] for name, entry in found.items()}, {"good": "identical", "chief": "original", "drifted": "drifted", "invalid": "absent", "broken": "absent"})
            self.assertIsNone(found["good"]["issue"])
            scored = [item["id"] for item in good["items"] if item.get("rounds")]
            self.assertTrue(scored); self.assertEqual(list(found["good"]["rounds"]), scored)
            for name in ("invalid", "broken"):
                self.assertIsNone(found[name]["state"]); self.assertIsNone(found[name]["counts"])
                self.assertTrue(found[name]["issue"])
            self.assertEqual(validate_schema(snapshot, json.loads(PORTFOLIO.read_text()), schema_path=PORTFOLIO), [])
            source = next(x for x in snapshot["sources"] if x["id"] == "readme-trackers")
            self.assertEqual(source["status"], "degraded")
            self.assertIn("3 read", source["message"])
            self.assertIn("finished", source["message"])
            self.assertIn("drifted: renderer", source["message"])

    def market(self, record, board=True, **private):
        """A workspace whose one project is orchard, with this market record; and a register that would be guessed at."""
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); tracker=json.loads(TRACKER.read_text()); tracker["items"][0]["id"]="first-item"; tracker["loops"]=[]
            for name in ("dev/orchard/.git","dev/orchard/.github/roadmap","private/portfolio","private/strategy"): (root/name).mkdir(parents=True)
            if board is not None: (root/"dev/orchard/.github/roadmap/roadmap.json").write_text(json.dumps(tracker) if board else "{")
            (root/"private/strategy/PLAN.md").write_text("# Plan\n"); (root/"dev/orchard/OWN.md").write_text("# Own\n")
            (root/"private/strategy/C.md").write_text("### orchard — 1\n| project | why | verdict |\n|---|---|---|\n| **Guess** | a | b | threat |\n")
            if record is not None: (root/"private/portfolio/market.json").write_text(record if isinstance(record,str) else json.dumps(record))
            (root/"config.json").write_text(json.dumps({"workspace":{"root":str(root/"dev")},"private":{"root":str(root/"private"),"competitors":"strategy/C.md",**private}}))
            snapshot=collect(root/"config.json")
            self.assertEqual(validate_schema(snapshot, json.loads(PORTFOLIO.read_text()), schema_path=PORTFOLIO), [])
            return snapshot, next((s for s in snapshot["sources"] if s["id"]=="market"), None)

    def test_a_market_record_is_carried_whole_and_replaces_the_guess(self):
        good=json.loads(MARKET.read_text())
        snapshot, source=self.market(good)
        self.assertEqual(snapshot["market"], good)
        self.assertEqual((source["status"], source["message"]), ("ok", "2 competitors, 1 piece of work; not projects of this workspace, so not checked: gull"))
        self.assertEqual([(c["project"],c["title"],c["status"]) for c in snapshot["competitors"]], [("orchard","slotkeeper","THREAT"),("gull","slotkeeper","IGNORE"),("orchard","Mooring Co","UNJUDGED")])
        self.assertEqual(len({c["id"] for c in snapshot["competitors"]}), 3)

    def test_a_market_link_that_leads_nowhere_is_named(self):
        record=json.loads(MARKET.read_text()); record["impacts"][0].update(items=["first-item","gone"], competitors=["example/slotkeeper","example/lost"])
        record["impacts"].append({**record["impacts"][0],"id":"elsewhere","project":"gull","items":["anything"],"competitors":[]})
        snapshot, source=self.market(record)
        self.assertEqual(source["status"], "degraded"); self.assertIn("hold-a-slot names example/lost, gone,", source["message"])
        self.assertNotIn("elsewhere", source["message"]); self.assertEqual(len(snapshot["market"]["impacts"]), 2)

    def test_a_market_plan_is_looked_for_in_the_project_and_the_private_workspace(self):
        def said(project="orchard", board=True, **link):
            record=json.loads(MARKET.read_text()); record["impacts"][0].update(project=project, **link)
            source=self.market(record, board)[1]
            return source["status"], source["message"].partition("so not checked: ")[2]
        for plan in ("OWN.md","strategy/PLAN.md#part"): self.assertEqual(said(plan=plan), ("ok","gull"))
        for plan in ("nope.md","../../../nope.md","../../config.json",".","#part","a\u0000b"): self.assertEqual(said(plan=plan), ("degraded",f"gull; hold-a-slot names {plan}, which cannot be found"))
        self.assertEqual(said("elsewhere", plan="nope.md"), ("ok","elsewhere, gull"))
        self.assertEqual(said(board=None)[0], "degraded"); self.assertEqual(said(board=False), ("ok","gull; no roadmap could be read to check: orchard"))

    def test_a_market_record_that_says_a_thing_twice_is_named(self):
        record=json.loads(MARKET.read_text()); record["competitors"][0]["projects"]*=2; record["competitors"].append(record["competitors"][1]); record["leftOut"]=["One"]; record["impacts"].append(record["impacts"][0])
        _, source=self.market(record)
        for words in ("Mooring Co is listed 2 times","example/slotkeeper is judged 2 times for orchard","1 left out by its writer","the work hold-a-slot is listed 2 times"): self.assertIn(words, source["message"])
        for bad in (5,["a"]):
            snapshot, source=self.market(None, market=bad); self.assertIsNone(snapshot["market"]); self.assertIn("unreadable", source["message"])

    def test_a_shared_system_that_is_not_one_is_left_out_and_named(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/"dev").mkdir()
            for system, kept in (({"name":"Core","projects":["a"]},True),({"name":"Core"},False),("Core",False)):
                (root/"config.json").write_text(json.dumps({"workspace":{"root":str(root/"dev"),"system":system}}))
                snapshot=collect(root/"config.json")
                self.assertEqual("system" in snapshot["workspace"], kept); self.assertEqual(any(s["id"]=="system" for s in snapshot["sources"]), not kept)

    def test_links_to_other_tools_are_web_addresses_or_left_out(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); (root/"dev").mkdir(); good={"name":"Studio","url":"http://127.0.0.1:9/"}
            for links, kept in (([good],True),([good,{"name":"x","url":"javascript:alert(1)"},{"name":"y","url":"https://a b/"},{"name":"z","url":"http://["},{"name":"p","url":"https://a:99999/"},4],False),([good,{"url":"https://a.example"}],False),("x",None)):
                (root/"config.json").write_text(json.dumps({"workspace":{"root":str(root/"dev"),"links":links}}))
                snapshot=collect(root/"config.json")
                self.assertEqual(snapshot["workspace"].get("links"), None if kept is None else [good]); self.assertEqual(any(s["id"]=="links" for s in snapshot["sources"]), not kept)

    def test_a_project_is_described_by_its_readme_and_not_by_its_last_commit(self):
        with tempfile.TemporaryDirectory() as d:
            repo=Path(d); self.assertEqual(about(repo), "")
            for text, said in (("# Orchard\n\n> **Status:** Current\n\n[![ci](a)](b)\n\n<!-- roadmap:start -->\n## Loops\nRendered here.\n<!-- roadmap:end -->\n\n**Bookings for [small studios](x).** It keeps\ntheir week.\n", "Bookings for small studios"),
                               ("# Orchard\nBookings, e.g. for studios\nthat share a room. More.\n", "Bookings, e.g. for studios that share a room"), ("# Orchard\n\n| a | b |\n|---|---|\n", ""),
                               ("<h1>Orchard Studio Kit</h1>\n\n> [!NOTE]\n> Being rewritten soon.\n\n[Docs](a) · [Chat](b)\n\nUse `<file>` to open a studio by Dr. Vane. More.\n", "Use <file> to open a studio by Dr. Vane"),
                               ("<!-- roadmap:start -->\n" + "row of a table\n" * 3000 + "<!-- roadmap:end -->\n\n[a]: http://example.org/x\n\nBooks rooms for orchards. More.\n", "Books rooms for orchards"),
                               ("# Orchard\n\n~~~\nnpm install thing\n~~~\n\nBookings &amp; rooms for U.S. studios. More.\n", "Bookings & rooms for U.S. studios"),
                               ("Orchard studio kit\n==================\n\nBookings for studios.\n\nLicence\n=======\n\nMIT, see the file.\n", "Bookings for studios")):
                (repo/"README.md").write_text(text); self.assertEqual(about(repo), said)

    def test_what_breaks_a_market_record_is_named_where_it_has_a_name(self):
        record=json.loads(MARKET.read_text()); record["competitors"][0]["projects"][0]["verdict"]="scary"
        self.assertIn(f"invalid: {record['competitors'][0]['id']}: $.competitors[0].projects[0].verdict", self.market(record)[1]["message"])
        record["competitors"][0]="not a rival"
        self.assertIn("invalid: $.competitors[0]", self.market(record)[1]["message"])

    def test_a_market_record_that_cannot_be_trusted_is_not_shown_and_says_why(self):
        record=json.loads(MARKET.read_text()); record["competitors"][0]["projects"][0]["verdict"]="scary"
        for bad, said in ((record,"scary"),("{","unreadable"),({**json.loads(MARKET.read_text()),"schemaVersion":"chief.market/v2"},"v2")):
            snapshot, source=self.market(bad)
            self.assertIsNone(snapshot["market"]); self.assertEqual(source["status"],"degraded"); self.assertIn(said, source["message"])
        self.assertEqual([c["title"] for c in snapshot["competitors"]], ["Guess"])

    def test_no_market_record_is_a_fault_only_when_one_was_named(self):
        self.assertEqual((self.market(None)[0]["market"], self.market(None)[1]), (None, None))
        self.assertIn("unreadable", self.market(None, market="portfolio/market.json")[1]["message"])

    def test_a_folder_that_moved_or_is_shut_is_named(self):
        with tempfile.TemporaryDirectory(suffix="[1]") as d:
            root=Path(d).resolve(); config=root/'config.json'; shut=set()
            for name in ('dev/open/.git','dev/shut/.git','dev/.hidden','private/runs','empty'): (root/name).mkdir(parents=True)
            (root/'private/runs/a.json').write_text('{"runs":[{"id":"r"}]}'); (root/'file').write_text('')
            access=lambda path, mode: str(path) not in shut
            def sources(private, **more):
                config.write_text(json.dumps({"workspace":{"root":str(root/'dev')},"private":private,**more}))
                with patch('os.access', access): got=collect(config)
                return got, {x["id"]: (x["status"], x.get("message","")) for x in got["sources"]}
            private={"root":str(root/'private'),"runs":"runs/*.json"}
            got, said=sources(private)
            self.assertEqual((len(got["runs"]), "runs" in said, said["workspace"][0], said["loop-runs"]), (1, False, "ok", ("ok","no file matches")))
            _, said=sources({**private,"runs":"moved/*.json","loopRuns":"moved/*/run.json"})
            self.assertIn("moved/*.json: no such file or folder", said["runs"][1]); self.assertEqual(said["loop-runs"][0], "degraded")
            shut |= {str(root/'private/runs'), str(root/'dev/shut'), str(root/'dev/.hidden')}
            _, said=sources(private)
            self.assertIn("runs: cannot be listed", said["runs"][1]); self.assertEqual(said["workspace"], ("degraded","cannot be read: shut"))
            _, said=sources(private, scan={"exclude":["shut"]})
            self.assertEqual(said["workspace"][0], "ok")
            _, said=sources(private, trackers=[{"root":str(root/name)} for name in ("empty","file","gone")])
            self.assertEqual([said[f"tracker-{n}"][0] for n in range(3)], ["degraded","degraded","missing"])
            _, said=sources({**private,"runs":["runs/*.json","gone/*.json"]}, trackers=[{}])
            self.assertIn("gone/*.json: no such", said["runs"][1]); self.assertIn("names no root", said["tracker-0"][1])
            shut.add(str(root/'observed')); (root/'observed').mkdir()
            _, said=sources(private, observers={"chiefRuns":str(root/'observed')})
            self.assertIn("cannot be listed", said["observer-chief-legacy"][1])
            shut |= {str(root/'private'), str(root/'dev')}
            got, said=sources(private)
            self.assertEqual((said["workspace"], said["private"], got["runs"]), (("missing","it cannot be listed"), ("missing","it cannot be listed"), []))

    @unittest.skipIf(os.geteuid() == 0, "root may read everything")
    def test_a_shut_folder_costs_nothing_else(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); config=root/'config.json'
            for name in ('dev/strategy','site','seen/in'): (root/name).mkdir(parents=True)
            config.write_text(json.dumps({"workspace":{"root":str(root/'dev')},"private":{"root":str(root/'dev'),"competitors":"strategy/C.md","ideas":"strategy/i.json"},
                                          "trackers":[{"root":str(root/'site')}],"observers":{"trackerRoots":[str(root/'seen')]}}))
            shut=[root/'dev/strategy',root/'site',root/'seen/in']
            for path in shut: path.chmod(0)
            try: said={x["id"]: x["status"] for x in collect(config)["sources"]}
            finally:
                for path in shut: path.chmod(0o755)
            self.assertEqual((said["workspace"],said["tracker-0"],said["observer-tracker-files"]),("degraded","degraded","degraded"))

    def test_a_tracker_that_cannot_be_looked_for_is_not_absent(self):
        with tempfile.TemporaryDirectory() as d:
            with patch('os.lstat', side_effect=PermissionError(13,'Permission denied')): tracker=readme_trackers([{"id":"p","path":d}])[0]
            self.assertIn("unreadable", tracker["issue"])
            path=Path(d)/'.github/roadmap/roadmap.json'; path.parent.mkdir(parents=True); path.write_text('{"schemaVersion":"chief.readme-tracker/v9"}')
            self.assertIn("newer than this chief reads", readme_trackers([{"id":"p","path":d}])[0]["issue"])

if __name__ == "__main__": unittest.main()
