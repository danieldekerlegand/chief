import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[3]))
from collectors.gauntlet.validate_observation import validate_schema
from collectors.portfolio.tracker_sites import progress_of, read_site, status_word, when

RUN_SCHEMA = Path(__file__).resolve().parents[3] / "packages/contracts/portfolio.schema.json"


class TrackerSiteTests(unittest.TestCase):
    def site(self, pages, nav=None):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        root = Path(folder.name)
        for key, state in pages.items():
            (root / key).mkdir()
            (root / key / "state.json").write_text(state if isinstance(state, str) else json.dumps(state))
        if nav is not None:
            (root / "nav.json").write_text(json.dumps(nav))
        runs, issues = read_site(root, "demo")
        schema = json.loads(RUN_SCHEMA.read_text())["$defs"]["run"]
        for run in runs:
            self.assertEqual(validate_schema(run, schema, schema_path=RUN_SCHEMA), [])
        return {run["id"]: run for run in runs}, issues

    def test_a_status_is_read_from_the_opening_word_only(self):
        for text, word in {"done": "complete", "landed (3 rows)": "complete", "passed; notes requested": "complete", "In progress since noon": "active",
                           "PAUSED by the operator": "paused", "Not completed": "unknown", "in-progress": "active", "Complete rewrite of the parser is in progress": "unknown", "done-ish": "unknown", "Completed 3 of 7 rounds": "unknown", "pass 2 running": "unknown", "Pass 4": "unknown", "complete (80%)": "unknown", "complete (100%)": "complete", "complete, 2 blocked": "unknown", "archived": "cancelled", "Done by Friday, still building": "unknown", "Complete for macOS; Windows in progress": "unknown", "done: 0/4": "unknown", "Done (2 of 5)": "unknown", "done (5 of 5)": "complete", "done — notes": "complete", "done.": "complete", "CLOSED and landed": "complete", "The harbor is done; the pier is active": "unknown", "": "unknown", None: "unknown"}.items():
            self.assertEqual(status_word(text), word, text)

    def test_a_page_takes_its_status_from_its_rows_not_its_prose(self):
        runs, _ = self.site({"pier": {"title": "Pier", "status": "Part one is CLOSED and landed.", "runs": [
            {"id": "one", "status": "landed", "updatedAt": "2026-01-01T00:00:00Z"},
            {"id": "two", "status": "active", "lane": "laptop", "stage": "Piles", "round": "3", "updatedAt": "2026-01-02T00:00:00Z"}]}})
        self.assertEqual(runs["vibe:pier"]["status"], "active")
        self.assertEqual(runs["vibe:pier:one"]["status"], "complete")
        row = runs["vibe:pier:two"]
        self.assertEqual((row["page"], row["lane"], row["stage"], row["round"], row["project"]), ("vibe:pier", "laptop", "Piles", 3, "demo"))

    def test_an_unknown_status_and_a_round_that_is_not_a_number_stay_unknown(self):
        runs, _ = self.site({"pier": {"runs": [{"id": "x", "status": "simmering", "round": "2b"}]}})
        self.assertEqual((runs["vibe:pier:x"]["status"], runs["vibe:pier:x"]["nativeStatus"], runs["vibe:pier:x"]["round"]), ("unknown", "simmering", None))
        self.assertEqual(runs["vibe:pier"]["status"], "unknown")

    def test_the_newest_report_of_a_repeated_row_wins_under_its_own_page(self):
        own = {"id": "lane", "status": "active", "summary": "old", "updatedAt": "2026-01-01T09:00:00Z"}
        copy = {**own, "status": "blocked", "summary": "new", "updatedAt": "2026-01-01 04:30 CST"}
        runs, _ = self.site({"all": {"runs": [copy, {"id": "other", "status": "done"}]}, "pier": {"runs": [own]}})
        self.assertEqual((runs["vibe:pier:lane"]["status"], runs["vibe:pier:lane"]["summary"]), ("blocked", "new"))
        self.assertNotIn("vibe:all:lane", runs)

    def test_a_loop_two_pages_title_differently_is_one_loop(self):
        runs, _ = self.site({"a": {"runs": [{"id": "pier", "title": "Pier", "status": "paused", "updatedAt": "2026-01-01T00:00:00Z"}]},
                             "b": {"runs": [{"id": "pier", "title": "Pier, second half", "status": "active", "updatedAt": "2026-01-02T00:00:00Z"}]}})
        self.assertEqual([(run["title"], run["status"]) for run in runs.values() if "page" in run], [("Pier, second half", "active")])

    def test_a_row_that_cannot_be_shown_is_counted(self):
        for listed, said in [([{"title": "No id", "status": "blocked"}, {"id": "x"}], "1 of 2 runs have no id"), ({"x": {}}, "runs is not a list")]:
            _, issues = self.site({"pier": {"runs": listed}})
            self.assertEqual(len(issues), 1); self.assertIn(said, issues[0])

    def test_progress_says_what_it_counted_and_nothing_counted_is_not_zero(self):
        self.assertEqual(progress_of({"milestones": [{"state": "landed"}, {"status": "done"}, {"state": "queued"}]}), (67, "2 of 3 milestones"))
        self.assertEqual(progress_of({"milestones": [{"name": "a"}, {"state": "done"}]}), (None, "1 of 2 milestones, 1 unreported"))
        self.assertEqual(progress_of({"milestones": [{"state": "simmering"}, {"state": "todo"}]}), (None, "0 of 2 milestones, 1 unreported"))
        self.assertEqual(progress_of({"ledger": {"done": 1, "total": 4}}), (25, "1 of 4 checkpoints"))
        self.assertEqual(progress_of({"progress": 40}), (40, ""))
        self.assertEqual(progress_of({"progress": {"label": "Milestones"}}), (None, ""))

    def test_navigation_links_and_finished_pages(self):
        runs, _ = self.site({"a": {"status": "v2 shipped"}, "b": {"status": "running"}},
                            {"nav": [{"key": "a", "href": "a/", "group": "finished"}, {"key": "b", "url": "b/", "href": "old/"}]})
        self.assertEqual({key: (run["url"], run["status"]) for key, run in runs.items()}, {"vibe:a": ("a/", "complete"), "vibe:b": ("b/", "active")})

    def test_a_page_is_as_new_as_its_newest_stamp(self):
        runs, _ = self.site({"a": {"updatedAt": "2026-01-01T00:00:00-06:00", "updated": "2026-01-03 09:00 UTC"}, "b": {}})
        self.assertEqual([runs["vibe:a"]["updated"], runs["vibe:b"]["updated"]], ["2026-01-03T09:00+00:00", ""])

    def test_a_file_that_cannot_be_read_is_named_and_costs_only_itself(self):
        runs, issues = self.site({"good": {"status": "running"}, "broken": "{", "list": "[]"})
        self.assertEqual(list(runs), ["vibe:good"])
        self.assertEqual(len(issues), 2)
        self.assertIn("broken", issues[0])
        self.assertIn("a JSON list", issues[1])

    def test_a_zone_is_converted_and_an_unreadable_time_is_kept_as_written(self):
        self.assertEqual(when("2026-01-02 03:04 CST"), "2026-01-02T03:04-06:00")
        self.assertEqual(when("2026-01-02 03:04 XYZ"), "2026-01-02 03:04 XYZ")
        self.assertEqual(when("last night"), "last night")


if __name__ == "__main__":
    unittest.main()
