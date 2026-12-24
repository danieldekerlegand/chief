import copy
import json
import re
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from collectors.gauntlet.validate_tracker import SCHEMA, critic_rounds, validate
from collectors.gauntlet.validate_observation import validate_schema

FIXTURE = ROOT / "packages" / "contracts" / "fixtures" / "readme-tracker.json"


class TrackerContractTests(unittest.TestCase):
    def setUp(self):
        self.data = json.loads(FIXTURE.read_text())

    def assertRefused(self, fragment):
        errors = validate(self.data)
        self.assertTrue(any(fragment in error for error in errors), errors)

    def test_the_fixture_uses_every_property_and_validates(self):
        self.assertEqual(validate(self.data), [])
        schema = json.loads(SCHEMA.read_text())
        used = {
            "wave": self.data["waves"], "item": self.data["items"], "loop": self.data["loops"],
            "round": [r for i in self.data["items"] for r in i.get("rounds", [])],
            "shot": [s for i in self.data["items"] for s in i.get("shots", [])],
        }
        self.assertEqual(set(schema["properties"]) - set(self.data), set())
        for name, records in used.items():
            unused = set(schema["$defs"][name]["properties"]) - {key for record in records for key in record}
            self.assertEqual(unused, set(), name)

    def test_this_repository_s_own_tracker_validates(self):
        self.assertEqual(validate(json.loads((ROOT / ".github/roadmap/roadmap.json").read_text())), [])

    def test_the_pre_contract_version_is_the_same_shape(self):
        self.data["schemaVersion"] = "chief.readme-tracker/v0"
        self.assertEqual(validate(self.data), [])
        self.data["schemaVersion"] = "chief.readme-tracker/v2"
        self.assertRefused("expected constant")

    def test_misspellings_and_foreign_words_are_refused(self):
        clean = copy.deepcopy(self.data)
        self.data["items"][0]["staus"] = "done"
        self.assertRefused("unknown property staus")
        self.data = copy.deepcopy(clean)
        self.data["items"][0]["status"] = "finished"
        self.assertRefused("outside the allowed vocabulary")
        self.data = clean
        self.data["loops"][0]["status"] = "running"
        self.assertRefused("outside the allowed vocabulary")

    def test_broken_references_and_timestamps_are_refused(self):
        self.data["items"].append(copy.deepcopy(self.data["items"][0]))
        self.data["items"][1]["wave"] = 9
        self.data["loops"][0]["item"] = "missing"
        self.data["updated"] = "yesterday"
        for fragment in ("duplicate item id", "unknown wave 9", "unknown item missing", "'yesterday' is not"):
            self.assertRefused(fragment)

    def test_the_renderer_and_the_schema_share_one_vocabulary(self):
        renderer = (ROOT / "scripts/roadmap-tracker.mjs").read_text()
        definitions = json.loads(SCHEMA.read_text())["$defs"]
        for constant, name in (("ITEM_STATUSES", "item"), ("LOOP_STATUSES", "loop")):
            words = re.search(rf"const {constant} = \[(.*?)\]", renderer).group(1)
            self.assertEqual(re.findall(r"'([^']+)'", words), definitions[name]["properties"]["status"]["enum"])
        lane = json.loads((SCHEMA.parent / "lane.schema.json").read_text())["properties"]["status"]["enum"]
        self.assertLessEqual(set(definitions["loop"]["properties"]["status"]["enum"]), set(lane))

    def test_critic_rounds_are_chief_rounds_and_an_unknown_stays_unknown(self):
        def status(item=None, **record):
            found = critic_rounds({"id": "one", **({"target": 9} if item is None else item), "rounds": [{"at": "2026-01-02", **record}]})
            self.assertEqual(validate_schema(found, {"type": "array", "items": {"$ref": "round.schema.json"}}, schema_path=SCHEMA), [])
            return found[0]["status"]
        full = {"score": 9, "blockers": 0, "majors": 0}
        self.assertEqual(status(**full), "passed")
        self.assertEqual(status(**{**full, "score": 8}), "failed")
        self.assertEqual(status(**{**full, "majors": 1}), "failed")
        self.assertEqual(status(majors=1), "failed")
        self.assertEqual(status(score=9), "unknown")
        self.assertEqual(status(item={}, **full), "unknown")
        self.assertEqual(status(), "unknown")
        bare = critic_rounds({"id": "one", "rounds": [{"at": "2026-01-02"}]})[0]
        self.assertEqual(bare["measurements"], {})
        self.assertNotIn("summary", bare)
        self.assertEqual(critic_rounds({"id": "one"}), [])
        over = {**bare, "measurements": {"score": 11}}
        self.assertTrue(validate_schema(over, json.loads((SCHEMA.parent / "round.schema.json").read_text())))


if __name__ == "__main__":
    unittest.main()
