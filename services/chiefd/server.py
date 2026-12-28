#!/usr/bin/env python3
"""Local HTTP/SSE boundary between Chief data sources and observer clients.

chiefd deliberately reads an already-normalized portfolio snapshot. Collection and
agent execution stay outside this process, which makes it safe to run continuously.
"""

from __future__ import annotations

import argparse
import hashlib
import ipaddress
import json
import mimetypes
import os
import platform
import re
import signal
import sqlite3
import sys
import threading
import time
from dataclasses import dataclass
from datetime import datetime, timezone
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, unquote, urlsplit

from .store import HistoryStore
from .collector import PortfolioRefresher

SERVICE_SCHEMA = "chief.observer/v1"
EVENT_SCHEMA = "chief.event/v1"
SERVICE_VERSION = "0.1.0"
DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 4174
ROOT = Path(__file__).resolve().parents[2]


def user_snapshot_path() -> Path:
    if platform.system() == "Darwin":
        data_home = Path.home() / "Library" / "Application Support" / "Chief Observatory"
    else:
        data_home = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share") / "chief-observatory"
    return data_home / "snapshot.json"


def user_database_path() -> Path:
    return user_snapshot_path().with_name("chiefd.sqlite3")


def user_config_path() -> Path:
    return user_snapshot_path().with_name("portfolio.json")


def source_config_path() -> Path:
    configured = ROOT / "collectors" / "portfolio" / "portfolio.json"
    return configured if configured.exists() else configured.with_name("portfolio.example.json")


if getattr(sys, "frozen", False):
    DEFAULT_SNAPSHOT = user_snapshot_path()
    DEFAULT_STATIC_ROOT = Path(getattr(sys, "_MEIPASS")) / "chief-dashboard"
else:
    DEFAULT_SNAPSHOT = ROOT / "apps" / "portfolio" / "public" / "snapshot.json"
    DEFAULT_STATIC_ROOT = ROOT / "apps" / "portfolio" / "public"
ALLOWED_ORIGINS = {
    "http://localhost",
    "http://tauri.localhost",
    "https://tauri.localhost",
    "tauri://localhost",
}


def media_type(head: bytes) -> str | None:
    """What a file is by how it begins, not by its name. Text is text whatever it is written in."""
    for start, kind in ((b"\x89PNG\r\n\x1a\n", "image/png"), (b"\xff\xd8\xff", "image/jpeg"), (b"GIF8", "image/gif"), (b"%PDF-", "application/pdf"), (b"\x1aE\xdf\xa3", "video/webm")):
        if head.startswith(start):
            return kind
    if head[:4] == b"RIFF" and head[8:12] == b"WEBP":
        return "image/webp"
    if head[4:8] == b"ftyp":
        # The same box begins a picture of a phone or a browser.
        pictures = {b"avif": "image/avif", b"avis": "image/avif", b"heic": "image/heic", b"heix": "image/heic", b"mif1": "image/heif"}
        return pictures.get(head[8:12]) or ("video/quicktime" if head[8:10] == b"qt" else "video/mp4")
    if b"\0" in head:
        return None
    try:
        head.decode()
    except UnicodeDecodeError as error:
        if error.start < len(head) - 4:  # it may have been cut inside a letter
            # Text in an older encoding has no control characters either, and a packed file has some.
            return None if re.search(rb"[\x00-\x08\x0e-\x1a\x1c-\x1f]", head) else "text/plain; charset=windows-1252"
    return "text/plain; charset=utf-8"


def utc_now() -> str:
    return datetime.now(timezone.utc).isoformat()


IMAGE_BYTES = 10_000_000


@dataclass(frozen=True)
class Snapshot:
    body: bytes
    document: dict[str, Any]
    etag: str
    modified_ns: int
    modified_at: str


class SnapshotStore:
    """Validates and caches one collector-produced snapshot."""

    def __init__(self, path: Path):
        self.path = path.resolve()
        self._lock = threading.Lock()
        self._cached: Snapshot | None = None
        self._error: str | None = None

    @property
    def error(self) -> str | None:
        self.load()
        return self._error

    def load(self) -> Snapshot | None:
        with self._lock:
            try:
                stat = self.path.stat()
                if self._cached and self._cached.modified_ns == stat.st_mtime_ns:
                    return self._cached
                body = self.path.read_bytes()
                document = json.loads(body)
                if not isinstance(document, dict):
                    raise ValueError("snapshot root must be an object")
                digest = hashlib.sha256(body).hexdigest()
                modified = datetime.fromtimestamp(stat.st_mtime, timezone.utc).isoformat()
                self._cached = Snapshot(body, document, f'"{digest}"', stat.st_mtime_ns, modified)
                self._error = None
            except (OSError, ValueError, json.JSONDecodeError) as exc:
                self._cached = None
                self._error = str(exc)
            return self._cached

    def health(self) -> dict[str, Any]:
        snapshot = self.load()
        return {
            "available": snapshot is not None,
            "location": str(self.path),
            "etag": snapshot.etag if snapshot else None,
            "modifiedAt": snapshot.modified_at if snapshot else None,
            "error": self._error,
        }


def keep(history: HistoryStore, snapshot: Snapshot, event: dict[str, Any]) -> None:
    """A gap in the history must neither end the readings nor keep one from being answered."""
    try:
        history.record(snapshot.etag, event["observedAt"], snapshot.document, event)
    except Exception as exc:  # noqa: BLE001
        print(f"chiefd: this reading was not kept: {exc}", file=sys.stderr, flush=True)


class ChiefdHTTPServer(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True

    def __init__(
        self,
        address: tuple[str, int],
        store: SnapshotStore,
        static_root: Path | None,
        poll_interval: float,
        quiet: bool,
        history: HistoryStore | None,
        refresher: PortfolioRefresher | None,
    ):
        self.store = store
        self.static_root = static_root.resolve() if static_root else None
        self.poll_interval = max(0.1, poll_interval)
        self.quiet = quiet
        self.history = history
        self.refresher = refresher
        self.started_at = time.monotonic()
        self.names = {"localhost", address[0].lower()}
        for given in filter(None, map(str.strip, os.environ.get("CHIEFD_ALLOWED_HOSTS", "").split(","))):
            # As it is copied from the address bar, it may have a port or all of the address.
            try:
                name = (urlsplit(given if "//" in given else f"//{given}").hostname or "").encode("idna").decode().rstrip(".")
            except ValueError:
                name = ""
            if not re.fullmatch(r"[a-z0-9_.:-]+", name):
                raise SystemExit(f"chiefd: CHIEFD_ALLOWED_HOSTS: {given} is not the name of one host; an IP address needs no entry")
            self.names.add(name)
        super().__init__(address, ChiefdHandler)


class ChiefdHandler(BaseHTTPRequestHandler):
    server: ChiefdHTTPServer
    protocol_version = "HTTP/1.1"

    def log_message(self, format: str, *args: object) -> None:
        if not self.server.quiet:
            super().log_message(format, *args)

    def _origin(self) -> str | None:
        origin = self.headers.get("Origin")
        if not origin:
            return None
        if origin in ALLOWED_ORIGINS or origin.startswith("http://127.0.0.1:"):
            return origin
        return None

    def _misaddressed(self) -> bool:
        """Refuse a request sent to a name that is not this service's.

        A web page can point its own name at this machine, and the browser then takes this service
        for a part of that page and lets it read everything. It cannot do that with a number.
        """
        given = self.headers.get("Host", "")
        try:
            name = (urlsplit(f"//{given}").hostname or "").rstrip(".")
            if not given or name in self.server.names or ipaddress.ip_address(name):
                return False
        except ValueError:
            pass
        self.close_connection = True  # what else it sent is not read
        self._json(HTTPStatus.MISDIRECTED_REQUEST, {"error": "host_not_allowed", "message": "Add this name to CHIEFD_ALLOWED_HOSTS if it is yours"})
        return True

    def _headers(self, content_type: str, length: int | None = None) -> None:
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        origin = self._origin()
        if origin:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")
        if length is not None:
            self.send_header("Content-Length", str(length))

    def _json(self, status: HTTPStatus, document: Any, etag: str | None = None) -> None:
        body = json.dumps(document, separators=(",", ":")).encode()
        self.send_response(status)
        self._headers("application/json; charset=utf-8", len(body))
        if etag:
            self.send_header("ETag", etag)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_OPTIONS(self) -> None:  # noqa: N802 - stdlib callback name
        self.send_response(HTTPStatus.NO_CONTENT)
        origin = self._origin()
        if origin:
            self.send_header("Access-Control-Allow-Origin", origin)
            self.send_header("Vary", "Origin")
        self.send_header("Access-Control-Allow-Methods", "GET, HEAD, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Last-Event-ID, If-None-Match")
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_HEAD(self) -> None:  # noqa: N802 - stdlib callback name
        self.do_GET()

    def do_GET(self) -> None:  # noqa: N802 - stdlib callback name
        if self._misaddressed():
            return
        path = urlsplit(self.path).path
        if path == "/health":
            self._health()
        elif path == "/api/v1/snapshot":
            self._snapshot()
        elif path == "/api/v1/events":
            self._events()
        elif path == "/api/v1/history":
            self._history()
        elif path == "/api/v1/image":
            self._image()
        elif path == "/api/v1/evidence":
            self._evidence()
        elif path == "/api/v1":
            self._json(
                HTTPStatus.OK,
                {
                    "schemaVersion": SERVICE_SCHEMA,
                    "endpoints": ["/health", "/api/v1/snapshot", "/api/v1/events", "/api/v1/history", "/api/v1/image", "/api/v1/evidence", "/api/v1/refresh"],
                },
            )
        else:
            self._static(path)

    def do_POST(self) -> None:  # noqa: N802 - stdlib callback name
        if self._misaddressed():
            return
        path = urlsplit(self.path).path
        if path != "/api/v1/refresh":
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        if self.headers.get("Origin") and self._origin() is None:
            self._json(HTTPStatus.FORBIDDEN, {"error": "origin_not_allowed"})
            return
        if self.server.refresher is None:
            self._json(HTTPStatus.CONFLICT, {"error": "collector_not_configured"})
            return
        refreshed = self.server.refresher.refresh()
        self._json(
            HTTPStatus.OK if refreshed else HTTPStatus.SERVICE_UNAVAILABLE,
            {"schemaVersion": SERVICE_SCHEMA, "refreshed": refreshed,
             "error": self.server.refresher.last_error},
        )

    def _health(self) -> None:
        snapshot = self.server.store.health()
        self._json(
            HTTPStatus.OK if snapshot["available"] else HTTPStatus.SERVICE_UNAVAILABLE,
            {
                "schemaVersion": SERVICE_SCHEMA,
                "service": "chiefd",
                "version": SERVICE_VERSION,
                "status": "ok" if snapshot["available"] else "degraded",
                "uptimeSeconds": round(time.monotonic() - self.server.started_at, 3),
                "observedAt": utc_now(),
                "snapshot": snapshot,
            },
        )

    def _snapshot_event(self, snapshot: Snapshot) -> dict[str, Any]:
        return {
            "schemaVersion": EVENT_SCHEMA,
            "kind": "snapshot.updated",
            "observedAt": utc_now(),
            "source": {"kind": "portfolio-snapshot", "location": str(self.server.store.path)},
            "snapshot": {"etag": snapshot.etag, "generatedAt": snapshot.document.get("generatedAt")},
        }

    def _record_snapshot(self, snapshot: Snapshot, event: dict[str, Any] | None = None) -> None:
        if self.server.history:
            record = event or self._snapshot_event(snapshot)
            keep(self.server.history, snapshot, record)

    def _snapshot(self) -> None:
        snapshot = self.server.store.load()
        if snapshot is None:
            self._json(
                HTTPStatus.SERVICE_UNAVAILABLE,
                {
                    "schemaVersion": SERVICE_SCHEMA,
                    "error": "snapshot_unavailable",
                    "message": self.server.store.error,
                },
            )
            return
        self._record_snapshot(snapshot)
        if self.headers.get("If-None-Match") == snapshot.etag:
            self.send_response(HTTPStatus.NOT_MODIFIED)
            self.send_header("ETag", snapshot.etag)
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(HTTPStatus.OK)
        self._headers("application/json; charset=utf-8", len(snapshot.body))
        self.send_header("ETag", snapshot.etag)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(snapshot.body)

    def _events(self) -> None:
        if self.command == "HEAD":
            self.send_response(HTTPStatus.METHOD_NOT_ALLOWED)
            self.send_header("Allow", "GET")
            self.send_header("Content-Length", "0")
            self.end_headers()
            return
        self.send_response(HTTPStatus.OK)
        self._headers("text/event-stream; charset=utf-8")
        self.send_header("Connection", "keep-alive")
        self.send_header("X-Accel-Buffering", "no")
        self.end_headers()
        last_etag = self.headers.get("Last-Event-ID")
        last_heartbeat = 0.0
        try:
            while True:
                snapshot = self.server.store.load()
                if snapshot and snapshot.etag != last_etag:
                    event = self._snapshot_event(snapshot)
                    payload = json.dumps(event, separators=(",", ":"))
                    self._record_snapshot(snapshot, event)
                    self.wfile.write(
                        f"id: {snapshot.etag}\nevent: snapshot.updated\ndata: {payload}\n\n".encode()
                    )
                    self.wfile.flush()
                    last_etag = snapshot.etag
                    last_heartbeat = time.monotonic()
                elif time.monotonic() - last_heartbeat >= 15:
                    self.wfile.write(f": heartbeat {utc_now()}\n\n".encode())
                    self.wfile.flush()
                    last_heartbeat = time.monotonic()
                time.sleep(self.server.poll_interval)
        except (BrokenPipeError, ConnectionResetError, OSError):
            return

    def _history(self) -> None:
        if self.server.history is None:
            self._json(HTTPStatus.OK, {"schemaVersion": SERVICE_SCHEMA, "events": []})
            return
        self._json(
            HTTPStatus.OK,
            {"schemaVersion": SERVICE_SCHEMA, "events": self.server.history.events()},
        )

    def _image(self) -> None:
        snapshot = self.server.store.load()
        name = (parse_qs(urlsplit(self.path).query).get("path") or [""])[0]
        data = snapshot.document if snapshot else {}
        # Only a picture the snapshot names is served, and only from inside what named it: a tracker's
        # repository, a loop page's site, or the directory of a run's manifest.
        named = [(str(Path(tracker["path"]) / shot[side]), Path(tracker["path"])) for tracker in data.get("trackers") or []
                 for item in (tracker.get("state") or {}).get("items") or [] for shot in item.get("shots") or [] for side in ("before", "after") if shot.get(side)]
        named += [(str(media["uri"]), Path(run["source"]).parent.parent) for run in data.get("runs") or [] if run.get("source")
                  for media in run.get("media") or [] if media.get("uri")]
        manifests = [(run, ((run.get("extensions") or {}).get("chief.portfolio") or {}).get("source")) for run in data.get("loopRuns") or []]
        named += [(uri if os.path.isabs(uri) else f"{Path(source).parent}/{uri}", Path(source).parent) for run, source in manifests if source
                  for evidence in run.get("evidence") or [] if evidence.get("kind") == "image" for uri in [str(evidence["uri"])]]
        try:
            root = dict(named)[name]
            file = (Path(name) if os.path.isabs(name) else root / name).resolve(strict=True)
            file.relative_to(root.resolve())
            with file.open("rb") as handle:
                body = handle.read(IMAGE_BYTES + 1)
        except (KeyError, OSError, ValueError):
            body = b""
        # What it is, not what it is called: a tracker could name any file.
        kind = media_type(body)
        if not (kind or "").startswith("image/") or len(body) > IMAGE_BYTES:
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        self.send_response(HTTPStatus.OK)
        self._headers(kind, len(body))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def _evidence(self) -> None:
        """One piece of evidence, by its run and its id: only from the folder that holds the run's record."""
        query = parse_qs(urlsplit(self.path).query)
        run_id, evidence_id = (query.get(key, [""])[0] for key in ("run", "id"))
        snapshot = self.server.store.load()
        found = [(Path(source).parent, str(item["uri"])) for run in (snapshot.document.get("loopRuns") or [] if snapshot else []) if run.get("id") == run_id
                 for source in [((run.get("extensions") or {}).get("chief.portfolio") or {}).get("source")] if source
                 for item in run.get("evidence") or [] if item.get("id") == evidence_id]
        try:
            folder, uri = found[0]
            file = (folder / uri).resolve(strict=True)
            if any(part.startswith(".") for part in file.relative_to(folder.resolve()).parts) or not file.is_file():
                raise ValueError(uri)
            handle = file.open("rb")
        except (IndexError, OSError, ValueError):
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        with handle:
            size = os.fstat(handle.fileno()).st_size
            # A page is shown as its text: what a loop wrote never runs here.
            kind = media_type(handle.read(4096)) or "application/octet-stream"
            first, last = 0, size - 1
            # A player asks for a video in pieces, and Safari plays none that comes whole.
            wanted = re.fullmatch(r"bytes=(\d{0,18})-(\d{0,18})", self.headers.get("Range", ""))
            if wanted and (not any(wanted.groups()) or all(wanted.groups()) and int(wanted[1]) > int(wanted[2])):
                wanted = None  # not a range, so the whole file is the answer
            if wanted:
                start, end = wanted.groups()
                first = int(start) if start else max(0, size - int(end))
                last = min(last, int(end)) if start and end else last
                if first > last:
                    self.send_response(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE)
                    self.send_header("Content-Range", f"bytes */{size}")
                    self._headers("text/plain", 0)
                    self.end_headers()
                    return
            self.send_response(HTTPStatus.PARTIAL_CONTENT if wanted else HTTPStatus.OK)
            if wanted:
                self.send_header("Content-Range", f"bytes {first}-{last}/{size}")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Disposition", "attachment" if kind == "application/octet-stream" else "inline")
            self._headers(kind, last - first + 1)
            self.end_headers()
            if self.command == "HEAD":
                return
            handle.seek(first)
            left = last - first + 1
            try:
                while left > 0 and (piece := handle.read(min(left, 1 << 16))):
                    self.wfile.write(piece)
                    left -= len(piece)
            except (BrokenPipeError, ConnectionResetError):
                self.close_connection = True

    def _static(self, request_path: str) -> None:
        root = self.server.static_root
        if root is None:
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        relative = unquote(request_path).lstrip("/") or "index.html"
        candidate = (root / relative).resolve()
        try:
            candidate.relative_to(root)
        except ValueError:
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        if not candidate.is_file():
            self._json(HTTPStatus.NOT_FOUND, {"error": "not_found"})
            return
        body = candidate.read_bytes()
        content_type = mimetypes.guess_type(candidate.name)[0] or "application/octet-stream"
        if content_type.startswith("text/") or content_type in {"application/javascript", "application/json"}:
            content_type += "; charset=utf-8"
        self.send_response(HTTPStatus.OK)
        self._headers(content_type, len(body))
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)


class ChiefdServer:
    """Small lifecycle wrapper used by the CLI and hermetic tests."""

    def __init__(
        self,
        snapshot: Path = DEFAULT_SNAPSHOT,
        static_root: Path | None = DEFAULT_STATIC_ROOT,
        host: str = DEFAULT_HOST,
        port: int = DEFAULT_PORT,
        poll_interval: float = 1.0,
        quiet: bool = False,
        database: Path | None = None,
        collector_config: Path | None = None,
        bootstrap_config: bool = False,
        collect_interval: float = 30.0,
    ):
        history = None
        try:
            history = HistoryStore(database) if database else None
        except (sqlite3.Error, OSError) as exc:
            print(f"chiefd: no history is kept: {exc}", file=sys.stderr, flush=True)
        self.httpd = ChiefdHTTPServer(
            (host, port), SnapshotStore(snapshot), static_root, poll_interval, quiet,
            history,
            PortfolioRefresher(collector_config, snapshot, bootstrap_config) if collector_config else None,
        )
        if self.httpd.refresher:
            self.httpd.refresher.refresh()
        self.collect_interval = max(5.0, collect_interval)
        self._collector_stop = threading.Event()
        self._collector_thread: threading.Thread | None = None
        self._persist_current()

    @property
    def address(self) -> tuple[str, int]:
        host, port = self.httpd.server_address[:2]
        return str(host), int(port)

    def serve_forever(self) -> None:
        if self.httpd.refresher:
            self._collector_thread = threading.Thread(target=self._collect_forever, daemon=True)
            self._collector_thread.start()
        self.httpd.serve_forever(poll_interval=0.25)

    def _collect_forever(self) -> None:
        while not self._collector_stop.wait(self.collect_interval):
            if self.httpd.refresher:
                self.httpd.refresher.refresh()
                self._persist_current()

    def _persist_current(self) -> None:
        snapshot = self.httpd.store.load()
        if snapshot and self.httpd.history:
            observed_at = utc_now()
            event = {
                "schemaVersion": EVENT_SCHEMA, "kind": "snapshot.updated", "observedAt": observed_at,
                "source": {"kind": "portfolio-snapshot", "location": str(self.httpd.store.path)},
                "snapshot": {"etag": snapshot.etag, "generatedAt": snapshot.document.get("generatedAt")},
            }
            keep(self.httpd.history, snapshot, event)

    def shutdown(self) -> None:
        self._collector_stop.set()
        self.httpd.shutdown()
        self.httpd.server_close()


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="Serve Chief's local observation API")
    parser.add_argument("--host", default=os.environ.get("CHIEFD_HOST", DEFAULT_HOST))
    parser.add_argument("--attached", action="store_true", help="stop when standard input closes, as the desktop app's sidecar does")
    parser.add_argument("--port", type=int, default=int(os.environ.get("CHIEFD_PORT", DEFAULT_PORT)))
    parser.add_argument(
        "--snapshot", type=Path, default=Path(os.environ.get("CHIEFD_SNAPSHOT", DEFAULT_SNAPSHOT))
    )
    parser.add_argument(
        "--static-root",
        type=Path,
        default=Path(os.environ.get("CHIEFD_STATIC_ROOT", DEFAULT_STATIC_ROOT)),
        help="Portfolio web root; pass an empty CHIEFD_STATIC_ROOT to disable it",
    )
    parser.add_argument("--poll-interval", type=float, default=1.0)
    parser.add_argument("--collect-interval", type=float, default=30.0)
    parser.add_argument("--no-collect", action="store_true", help="serve the snapshot as it is and read no source")
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument(
        "--database", type=Path, default=Path(os.environ.get("CHIEFD_DATABASE", user_database_path())),
        help="SQLite history projection",
    )
    parser.add_argument(
        "--collector-config", type=Path,
        default=Path(os.environ.get("CHIEFD_CONFIG", user_config_path() if getattr(sys, "frozen", False) else source_config_path())),
        help="Portfolio and native-observer source configuration",
    )
    return parser


def main(argv: list[str] | None = None) -> None:
    args = build_parser().parse_args(argv)
    static_root = args.static_root if str(args.static_root) else None
    running: list[ChiefdServer] = []
    if args.attached:
        # However the desktop app ends, its end of this pipe closes. A signal would reach only the
        # launcher that a packaged chiefd runs under, and a crash would send none.
        # os.read holds no lock on sys.stdin, which Python would want back when a signal ends it.
        def owner() -> None:
            while os.read(0, 4096):
                pass
            if not running:
                os._exit(0)  # still at its first reading, which nobody waits for any more
            running[0].shutdown()

        threading.Thread(target=owner, daemon=True).start()
    service = ChiefdServer(
        snapshot=args.snapshot,
        static_root=static_root,
        host=args.host,
        port=args.port,
        poll_interval=args.poll_interval,
        quiet=args.quiet,
        database=args.database if str(args.database) else None,
        collector_config=None if args.no_collect else args.collector_config,
        bootstrap_config=getattr(sys, "frozen", False),
        collect_interval=args.collect_interval,
    )
    running.append(service)
    def stop(_signum: int, _frame: object) -> None:
        threading.Thread(target=service.shutdown, daemon=True).start()

    signal.signal(signal.SIGINT, stop)
    signal.signal(signal.SIGTERM, stop)
    # Said last: whoever waits for this line may stop the service at once.
    host, port = service.address
    print(f"chiefd {SERVICE_VERSION}: http://{host}:{port}", flush=True)
    try:
        service.serve_forever()
    finally:
        service.httpd.server_close()


if __name__ == "__main__":
    main(sys.argv[1:])
