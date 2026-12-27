from __future__ import annotations

import http.client
import json
import runpy
import sys
import subprocess
import tempfile
import threading
import unittest
import unittest.mock
from pathlib import Path
from unittest.mock import patch
from urllib.error import HTTPError
from urllib.parse import quote
from urllib.request import Request, urlopen

from collectors.portfolio.collect import collect
from services.chiefd.collector import PortfolioRefresher, default_config
from services.chiefd.server import ChiefdServer, media_type
from services.chiefd.store import HistoryStore


class ChiefdServerTest(unittest.TestCase):
    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        root = Path(self.temp.name)
        self.snapshot = root / "snapshot.json"
        self.snapshot.write_text(
            json.dumps(
                {
                    "schemaVersion": "chief.portfolio/v1",
                    "generatedAt": "2026-10-21T00:00:00Z",
                    "workspace": {"name": "Test", "root": str(root)},
                    "projects": [],
                    "roadmap": [],
                    "gauntlets": [],
                    "competitors": [],
                    "ideas": [],
                    "runs": [],
                    "research": [],
                    "sources": [],
                }
            )
        )
        self.static_root = root / "public"
        self.static_root.mkdir()
        (self.static_root / "index.html").write_text("<h1>Chief</h1>")
        self.service = ChiefdServer(
            snapshot=self.snapshot,
            static_root=self.static_root,
            host="127.0.0.1",
            port=0,
            poll_interval=0.05,
            quiet=True,
            database=root / "chiefd.sqlite3",
        )
        self.thread = threading.Thread(target=self.service.serve_forever, daemon=True)
        self.thread.start()
        host, port = self.service.address
        self.base = f"http://{host}:{port}"

    def tearDown(self) -> None:
        self.service.shutdown()
        self.thread.join(timeout=2)
        self.temp.cleanup()

    def get_json(self, path: str) -> tuple[dict, object]:
        with urlopen(f"{self.base}{path}", timeout=2) as response:
            return json.load(response), response.headers

    def test_a_name_that_is_not_its_own_is_refused(self) -> None:
        def ask(host: str, path: str = "/api/v1/snapshot", method: str = "GET") -> int:
            connection = http.client.HTTPConnection(*self.service.address, timeout=5)
            self.addCleanup(connection.close)
            connection.request(method, path, headers={"Host": host} if host else {})
            return connection.getresponse().status

        for host in ("evil.example", "evil.example:4174", "127.0.0.1.evil.example", "localhost.evil.example", "[bad", "evil.example@", "a b"):
            self.assertEqual([ask(host), ask(host, "/"), ask(host, "/health", "HEAD"), ask(host, "/api/v1/refresh", "POST")], [421] * 4, host)
        for host in ("", "localhost", "LOCALHOST:4174", "localhost.", "127.0.0.1:1", "[::1]:4174", "192.168.1.7:4174"):
            self.assertEqual(ask(host), 200, host)
        with patch.dict("os.environ", {"CHIEFD_ALLOWED_HOSTS": "desk.example:4196, Chief.test,, https://tunnel.example/, b\u00fccher.example"}):
            own = ChiefdServer(snapshot=self.snapshot, port=0, quiet=True)
        self.addCleanup(own.httpd.server_close)
        self.assertLessEqual({"desk.example", "chief.test", "tunnel.example", "xn--bcher-kva.example", "127.0.0.1", "localhost"}, own.httpd.names)
        for wrong in (":4174", "[bad", "*.example.com", "desk example"):
            with patch.dict("os.environ", {"CHIEFD_ALLOWED_HOSTS": wrong}), self.assertRaisesRegex(SystemExit, "CHIEFD_ALLOWED_HOSTS"):
                ChiefdServer(snapshot=self.snapshot, port=0, quiet=True)
        self.service.httpd.names.add("desk.example")
        self.assertEqual(ask("desk.example:4196"), 200)

    def test_the_portfolio_command_is_this_service(self) -> None:
        root = Path(__file__).resolve().parents[3]
        with patch("services.chiefd.server.ChiefdServer") as started, patch("signal.signal"), patch("builtins.print"), \
                patch.object(sys, "argv", ["serve.py", "--no-collect", "--port", "4999"]), patch.dict("os.environ", {"CHIEFD_SNAPSHOT": "/elsewhere"}):
            started.return_value.address = ("127.0.0.1", 4999)
            runpy.run_path(str(root / "collectors/portfolio/serve.py"), run_name="__main__")
        given = started.call_args.kwargs
        self.assertEqual((given["host"], given["port"], given["collector_config"], given["snapshot"]), ("127.0.0.1", 4999, None, root / "apps/portfolio/public/snapshot.json"))

    def test_images_come_only_from_what_a_source_named_and_from_inside_it(self) -> None:
        root = Path(self.temp.name)
        repo = root / "repo"
        (repo / "shots").mkdir(parents=True)
        png = b"\x89PNG\r\n\x1a\n rest"
        for name, body in {"repo/shots/a.png": png, "repo/shots/unnamed.png": png, "repo/shots/notes.png": b"SECRET=1", "outside.png": png}.items():
            (root / name).write_bytes(body)
        (repo / "shots/link.png").symlink_to(root / "outside.png")
        document = json.loads(self.snapshot.read_text())
        named = ["shots/a.png", "shots/notes.png", "shots/link.png", "../outside.png", str(root / "outside.png"), "shots/gone.png"]
        document["trackers"] = [{"path": str(repo), "state": {"items": [{"id": "x", "shots": [{"before": None, "after": name} for name in named]}]}}]
        self.snapshot.write_text(json.dumps(document))

        def status(path: str) -> int:
            try:
                with urlopen(f"{self.base}/api/v1/image?path={quote(path)}", timeout=2) as response:
                    self.assertEqual(response.headers["Content-Type"], "image/png")
                    return response.status
            except HTTPError as error:
                return error.code

        self.assertEqual(status(f"{repo}/shots/a.png"), 200)
        for refused in [f"{repo}/shots/{name}" for name in ("unnamed.png", "notes.png", "link.png", "gone.png")] + [f"{repo}/../outside.png", f"{root}/outside.png", "/etc/hosts", "", "\0"]:
            self.assertEqual(status(refused), 404, refused)

    def test_evidence_comes_only_from_beside_its_record(self) -> None:
        folder = Path(self.temp.name) / "loop-runs"
        (folder / "r").mkdir(parents=True)
        (folder / "r/page.html").write_text("<script>1</script>")
        (folder / "r/film.mp4").write_bytes(b"\0\0\0\x18ftypmp42" + bytes(range(100)))
        (folder / "r/.env").write_text("SECRET=1")
        (Path(self.temp.name) / "outside.log").write_text("x")
        uris = {"page": "r/page.html", "film": "r/film.mp4", "env": "r/.env", "out": "../outside.log", "gone": "r/gone", "far": "https://example.org/a", "dir": "r"}
        document = json.loads(self.snapshot.read_text())
        document["loopRuns"] = [{"id": "one:1", "evidence": [{"id": key, "kind": "log", "uri": uri} for key, uri in uris.items()], "extensions": {"chief.portfolio": {"source": str(folder / "r.json")}}}]
        self.snapshot.write_text(json.dumps(document))

        def get(key: str, **headers: str):
            try:
                with urlopen(Request(f"{self.base}/api/v1/evidence?run=one%3A1&id={key}", headers=headers), timeout=2) as response:
                    return response.status, response.headers, response.read()
            except HTTPError as error:
                return error.code, error.headers, b""

        status, headers, body = get("page")
        self.assertEqual((status, headers["Content-Type"], body), (200, "text/plain; charset=utf-8", b"<script>1</script>"))
        for key in ("env", "out", "gone", "far", "dir", "nobody"):
            self.assertEqual(get(key)[0], 404, key)
        status, headers, body = get("film", Range="bytes=2-5")
        self.assertEqual((status, headers["Content-Type"], headers["Content-Range"], body), (206, "video/mp4", "bytes 2-5/112", b"\0\x18ft"))
        self.assertEqual(get("film", Range="bytes=-2")[2], b"bc")
        self.assertEqual(get("film", Range="bytes=110-")[2], b"bc")
        self.assertEqual(get("film", Range="bytes=500-")[0], 416)
        self.assertEqual(get("film", Range="bytes=" + "9" * 5000 + "-")[0], 200)
        self.assertEqual(get("film", Range="bytes=5-2")[0], 200)
        self.assertEqual([media_type(b"\0\0\0\x18ftyp" + brand) for brand in (b"avif", b"heic", b"isom", b"qt  ")], ["image/avif", "image/heic", "video/mp4", "video/quicktime"])
        self.assertEqual([media_type(head) for head in (b"caf\xe9 passed, 0 failed\n", b"\x1f\x8b\x08\xe9 packed data")], ["text/plain; charset=windows-1252", None])
        self.assertEqual(len(get("film", Range="nonsense")[2]), 112)

    def test_health_and_snapshot_are_available(self) -> None:
        health, _ = self.get_json("/health")
        self.assertEqual(health["service"], "chiefd")
        self.assertEqual(health["status"], "ok")
        self.assertTrue(health["snapshot"]["available"])

        snapshot, headers = self.get_json("/api/v1/snapshot")
        self.assertEqual(snapshot["workspace"]["name"], "Test")
        self.assertTrue(headers["ETag"].startswith('"'))

    def test_snapshot_supports_conditional_reads(self) -> None:
        _, headers = self.get_json("/api/v1/snapshot")
        request = Request(f"{self.base}/api/v1/snapshot", headers={"If-None-Match": headers["ETag"]})
        with self.assertRaises(HTTPError) as result:
            urlopen(request, timeout=2)
        self.assertEqual(result.exception.code, 304)

    def test_static_assets_and_traversal_guard(self) -> None:
        with urlopen(f"{self.base}/", timeout=2) as response:
            self.assertEqual(response.read(), b"<h1>Chief</h1>")
        with self.assertRaises(HTTPError) as result:
            urlopen(f"{self.base}/%2e%2e/snapshot.json", timeout=2)
        self.assertEqual(result.exception.code, 404)

    def test_tauri_origin_receives_cors_headers(self) -> None:
        request = Request(f"{self.base}/health", headers={"Origin": "tauri://localhost"})
        with urlopen(request, timeout=2) as response:
            self.assertEqual(response.headers["Access-Control-Allow-Origin"], "tauri://localhost")

    def test_event_stream_emits_current_snapshot(self) -> None:
        host, port = self.service.address
        connection = http.client.HTTPConnection(host, port, timeout=2)
        connection.request("GET", "/api/v1/events")
        response = connection.getresponse()
        self.assertEqual(response.status, 200)
        lines = [response.readline().decode().rstrip("\n") for _ in range(4)]
        self.assertTrue(lines[0].startswith("id: "))
        self.assertEqual(lines[1], "event: snapshot.updated")
        self.assertTrue(lines[2].startswith("data: "))
        event = json.loads(lines[2].removeprefix("data: "))
        self.assertEqual(event["schemaVersion"], "chief.event/v1")
        self.assertEqual(event["kind"], "snapshot.updated")
        connection.close()

        history, _ = self.get_json("/api/v1/history")
        self.assertEqual(history["events"][0]["kind"], "snapshot.updated")


class MissingSnapshotTest(unittest.TestCase):
    def test_missing_snapshot_makes_health_degraded(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            service = ChiefdServer(
                snapshot=Path(temporary) / "missing.json",
                static_root=None,
                host="127.0.0.1",
                port=0,
                quiet=True,
            )
            thread = threading.Thread(target=service.serve_forever, daemon=True)
            thread.start()
            host, port = service.address
            try:
                with self.assertRaises(HTTPError) as result:
                    urlopen(f"http://{host}:{port}/health", timeout=2)
                self.assertEqual(result.exception.code, 503)
                body = json.loads(result.exception.read())
                self.assertEqual(body["status"], "degraded")
            finally:
                service.shutdown()
                thread.join(timeout=2)


class CollectorBootstrapTest(unittest.TestCase):
    def test_a_configuration_of_the_wrong_shape_is_reported_and_not_fatal(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            config = Path(temporary) / "portfolio.json"
            config.write_text(json.dumps({"workspace": "~/Development"}))
            refresher = PortfolioRefresher(config, Path(temporary) / "snapshot.json")
            self.assertFalse(refresher.refresh())
            self.assertIn("portfolio.json", refresher.last_error)

    def test_a_market_record_that_breaks_leaves_the_last_whole_one_in_place(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            config, snapshot, record = root / "portfolio.json", root / "snapshot.json", root / "market.json"
            good = json.loads((Path(__file__).parents[3] / "packages/contracts/fixtures/market.json").read_text())
            bad = json.loads(json.dumps(good))
            bad["competitors"][0]["projects"][0]["verdict"] = "scary"
            config.write_text(json.dumps({"workspace": {"root": str(root)}, "private": {"root": str(root), "market": "market.json"}}))
            refresher = PortfolioRefresher(config, snapshot)

            def read(written: dict) -> tuple[dict, dict]:
                record.write_text(json.dumps(written))
                self.assertTrue(refresher.refresh())
                document = json.loads(snapshot.read_text())
                return document, next(source for source in document["sources"] if source["kind"] == "market-record")

            document, source = read(bad)
            self.assertIsNone(document["market"], "there is no earlier one to show")
            self.assertNotIn("heldFrom", source)
            whole = read(good)[0]["generatedAt"]
            for _ in range(2):
                document, source = read(bad)
                self.assertEqual(good, document["market"])
                self.assertEqual((whole, "degraded"), (source["heldFrom"], source["status"]))
                self.assertIn("scary", source["message"])
            good["competitors"][0]["name"] = "Renamed"
            document, source = read(good)
            self.assertEqual("Renamed", document["market"]["competitors"][0]["name"])
            self.assertNotIn("heldFrom", source)

    def test_a_failed_reading_keeps_the_last_one_and_says_why(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            config, snapshot = root / "portfolio.json", root / "snapshot.json"
            good = json.dumps({"workspace": {"root": str(root)}})
            sources = lambda: {source["id"]: source for source in json.loads(snapshot.read_text())["sources"]}  # noqa: E731
            refresher = PortfolioRefresher(config, snapshot)
            config.write_text(good + ",")
            self.assertFalse(refresher.refresh())
            self.assertEqual(["reading"], list(sources()), "a first reading that fails still answers")
            config.write_text(good)
            self.assertTrue(refresher.refresh())
            self.assertNotIn("reading", sources())
            read_at = json.loads(snapshot.read_text())["generatedAt"]
            config.write_text(good + ",")
            for _ in range(2):
                self.assertFalse(refresher.refresh())
            kept = snapshot.read_bytes()
            for damaged in (b"\xff", b'{"sources": null}', b'{"sources": [{}]}'):
                snapshot.write_bytes(damaged)
                self.assertFalse(refresher.refresh())
                self.assertIn("reading", [source.get("id") for source in json.loads(snapshot.read_text())["sources"]])
            snapshot.write_bytes(kept)
            self.assertIn("portfolio.json could not be read", sources()["reading"]["message"])
            self.assertIn("workspace", sources())
            self.assertEqual(read_at, json.loads(snapshot.read_text())["generatedAt"], "its age is the age of what was read")

    def test_configured_service_builds_and_refreshes_snapshot(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            workspace = root / "Development"
            workspace.mkdir()
            config = root / "portfolio.json"
            config.write_text(json.dumps({
                "workspace": {"name": "Fresh install", "root": str(workspace)},
                "scan": {"exclude": [], "roadmap_names": ["ROADMAP.md"]},
            }))
            snapshot = root / "snapshot.json"
            service = ChiefdServer(
                snapshot=snapshot, static_root=None, host="127.0.0.1", port=0,
                quiet=True, collector_config=config, database=root / "history.sqlite3",
            )
            thread = threading.Thread(target=service.serve_forever, daemon=True)
            thread.start()
            host, port = service.address
            try:
                self.assertTrue(snapshot.exists())
                request = Request(f"http://{host}:{port}/api/v1/refresh", method="POST")
                with urlopen(request, timeout=2) as response:
                    self.assertTrue(json.load(response)["refreshed"])
                blocked = Request(
                    f"http://{host}:{port}/api/v1/refresh", method="POST",
                    headers={"Origin": "https://untrusted.example"},
                )
                with self.assertRaises(HTTPError) as result:
                    urlopen(blocked, timeout=2)
                self.assertEqual(result.exception.code, 403)
                with urlopen(f"http://{host}:{port}/api/v1/snapshot", timeout=2) as response:
                    document = json.load(response)
                self.assertEqual(document["workspace"]["name"], "Fresh install")
                self.assertIn("nativeSessions", document)
            finally:
                service.shutdown()
                thread.join(timeout=2)


class HistoryStoreTest(unittest.TestCase):
    def test_half_an_emoji_is_kept(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            store = HistoryStore(Path(temporary) / "history.sqlite3")
            native = {"id": "n", "title": "rocket \ud83d"}
            self.assertTrue(store.record("a", "2026-01-01T00:00:00Z", {"events": [native]}, {"kind": "snapshot.updated"}))
            self.assertIn(native, store.events())

    def test_a_damaged_database_is_set_aside(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / "history.sqlite3"
            path.write_bytes(b"not a database" * 100)
            self.assertEqual([], HistoryStore(path).events())
            self.assertTrue(path.with_name("history.sqlite3.damaged").exists())

    def test_native_events_deduplicate_across_snapshot_etags(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            store = HistoryStore(Path(temporary) / "history.sqlite3")
            native = {
                "schemaVersion": "chief.normalized-event/v1", "id": "provider:event-1",
                "eventType": "stage.completed", "observedAt": "2026-10-21T12:00:00Z",
            }
            document = {"generatedAt": "2026-10-21T12:00:00Z", "events": [native]}
            store.record('"etag-1"', "2026-10-21T12:00:00Z", document, {"kind": "snapshot.updated"})
            document["generatedAt"] = "2026-10-21T12:01:00Z"
            store.record('"etag-2"', "2026-10-21T12:01:00Z", document, {"kind": "snapshot.updated"})
            events = store.events()
            self.assertEqual(sum(item.get("id") == "provider:event-1" for item in events), 1)
            self.assertEqual(sum(item.get("kind") == "snapshot.updated" for item in events), 1)


class FirstStartTests(unittest.TestCase):
    def test_a_first_start_follows_the_folder_that_holds_the_repositories(self):
        with tempfile.TemporaryDirectory() as home:
            with unittest.mock.patch.object(Path, "home", return_value=Path(home)):
                self.assertEqual(default_config(Path("x"))["workspace"]["root"], f"{home}/Development")
                for repo in ("Development/one", "Projects/two", "Projects/three"):
                    (Path(home) / repo / ".git").mkdir(parents=True)
                config = default_config(Path("x"))
            self.assertEqual(config["workspace"], {"name": "Projects", "root": f"{home}/Projects"})
            # Branches are read from the same folder, so following another one is a single change.
            path = Path(home) / "portfolio.json"
            path.write_text(json.dumps({"workspace": config["workspace"], "observers": {"git": True}}))
            document = collect(path)
            self.assertEqual(document["workspace"]["config"], str(path))
            self.assertIn("observer-git", [source["id"] for source in document["sources"]])


class AttachedTests(unittest.TestCase):
    def test_an_attached_service_stops_when_its_owner_goes(self):
        with tempfile.TemporaryDirectory() as folder:
            snapshot = Path(folder) / "snapshot.json"
            snapshot.write_text("{}")
            argv = [sys.executable, "-m", "services.chiefd", "--snapshot", str(snapshot), "--database", str(Path(folder) / "h.sqlite3"), "--no-collect", "--quiet", "--port", "0", "--attached"]
            with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=Path(__file__).resolve().parents[3]) as service:
                self.assertIn(b"http://", service.stdout.readline())
                self.assertIsNone(service.poll())
                service.stdin.close()
                self.assertEqual(service.wait(timeout=20), 0)
            with subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, cwd=Path(__file__).resolve().parents[3]) as service:
                service.stdout.readline()
                service.terminate()
                self.assertEqual(service.wait(timeout=20), 0, "a signal ends it cleanly while its owner lives")


if __name__ == "__main__":
    unittest.main()
