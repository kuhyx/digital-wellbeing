#!/usr/bin/env python3
"""Serve the built dashboard with made-up data, for the WCAG browser check.

Nothing here reads this PC: every answer below is invented, and a POST is
refused. ``[wcag]`` in ``repo-contract.toml`` starts it.
"""

from __future__ import annotations

from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from typing import override
from urllib.parse import urlsplit

PORT = 8797
DIST = Path(__file__).resolve().parent.parent / "web" / "dist"
WHEN = "2026-01-15T07:00:00+00:00"


def _unit(name: str, arming: str) -> dict[str, object]:
    state = dict.fromkeys(
        (
            "active_state",
            "exec_start",
            "exec_start_exists",
            "last_trigger",
            "next_elapse",
            "preset",
            "result",
            "sub_state",
            "unit_file_state",
        )
    )
    state |= {"active_state": "active", "next_elapse": WHEN}
    return {
        "arming": arming,
        "arming_reason": ["made up for the check"],
        "declared_retired": False,
        "installed": arming != "NOT_INSTALLED",
        "login_oneshot": False,
        "name": name,
        "restartable": True,
        "scope": "user",
        "state": state,
    }


def _probe(*, up: bool) -> dict[str, object]:
    return {
        "detail": None if up else "connection refused",
        "kind": "http",
        "latency_ms": 12 if up else None,
        "status": 200 if up else None,
        "target": "http://127.0.0.1:9000/health",
        "up": up,
    }


def _subsystem(ident: str, title: str, state: str) -> dict[str, object]:
    return {
        "category": "enforcement",
        "containers": [
            {
                "arming": "ARMED",
                "name": f"{ident}-web",
                "restartable": True,
                "state": "running",
                "status": "Up 2 days",
            }
        ],
        "dashboards": [
            {
                "clash": None,
                "label": "Example dashboard",
                "on_demand": False,
                "probe": _probe(up=True),
                "stopped": False,
                "url": "http://127.0.0.1:9000/",
            },
            {
                "clash": "port 9001 is taken",
                "label": "Second dashboard",
                "on_demand": True,
                "probe": _probe(up=False),
                "stopped": True,
                "url": "http://127.0.0.1:9001/",
            },
        ],
        "facts": {"installer": "~/example/install.sh"},
        "id": ident,
        "important": True,
        "logs": [
            {
                "bytes": 2048,
                "id": f"{ident}-log",
                "kind": "file",
                "mtime": WHEN,
                "path": f"/var/log/{ident}.log",
                "rotated": False,
                "scope": None,
                "unit": None,
            }
        ],
        "probes": [_probe(up=True), _probe(up=False)],
        "read_at": WHEN,
        "reason": "disarmed on purpose: made up for the check",
        "source": "systemd",
        "state": state,
        "title": title,
        "units": [
            _unit(f"{ident}.service", "ARMED"),
            _unit(f"{ident}-daily.timer", "NOT_INSTALLED"),
        ],
    }


STATUS = {
    "anomalies": [
        {
            "detail": "declared in the manifest; not in the list of units",
            "evidence": ["scope=user"],
            "id": "shutdown-timer",
            "severity": severity,
            "subsystem": "shutdown",
            "title": f"shutdown-daily.timer: {severity}",
        }
        for severity in ("danger", "warn", "info")
    ],
    "collected_at": WHEN,
    "collector": {
        "degraded": False,
        "duration_ms": 1200,
        "journal_readable": True,
        "warnings": [],
    },
    "generated_at": WHEN,
    "host": "demo-pc",
    "port": PORT,
    "rollup": {
        "ARMED": 12,
        "BAD": 1,
        "DEGRADED": 1,
        "DISARMED": 1,
        "NOT_INSTALLED": 2,
        "RETIRED": 1,
        "UNARMED": 3,
        "UNKNOWN": 1,
    },
    "schema_version": 1,
    "subsystems": [
        _subsystem("shutdown", "Bedtime shutdown", "UNARMED"),
        _subsystem("hosts", "Blocked sites", "ARMED"),
        _subsystem("example", "Example server", "NOT_INSTALLED"),
    ],
}
LINES = ["15 Jan 07:00:00 demo-pc example: started", "done"]


def answer(path: str) -> dict[str, object] | None:
    """The made-up reply for one API path; None when there is none."""
    parts = path.strip("/").split("/")[1:]
    if parts == ["status"]:
        return STATUS
    if parts == ["unknown"]:
        return {
            "listeners": [{"address": "127.0.0.1", "port": 5000, "process": "demo"}],
            "units": [{"name": "demo-extra.service", "scope": "user"}],
        }
    if parts[:1] == ["why"]:
        return {
            "artifacts": [
                {
                    "excerpt": "curfew = 21",
                    "kind": "config",
                    "label": "Example configuration",
                    "source": "/etc/example.conf",
                }
            ],
            "rules": [
                {
                    "added": "2026-01-01",
                    "cost_of_bypass": "A short night.",
                    "id": "example-rule",
                    "ratchet": "It only moves earlier.",
                    "supersedes": [],
                    "why": "Sleep comes before one more page.",
                }
            ],
            "signals": [
                {"code": level, "level": level, "message": f"A {level} signal"}
                for level in ("danger", "warn", "info")
            ],
            "subsystem": parts[-1],
        }
    if parts[:1] == ["journal"]:
        return {
            "error": "",
            "lines": LINES,
            "name": parts[-1],
            "ok": True,
            "source": parts[1],
        }
    if parts[:1] == ["logs"]:
        return {
            "id": parts[-1],
            "lines": LINES,
            "path": "/var/log/example.log",
            "total_bytes": 2048,
            "truncated": True,
        }
    return None


class Handler(SimpleHTTPRequestHandler):
    """The built page, plus the made-up API."""

    def _json(self, body: dict[str, object], status: int = 200) -> None:
        raw = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    @override
    def do_GET(self) -> None:
        path = urlsplit(self.path).path
        if path.startswith("/go/"):
            # The app routes by fragment. The check must load a whole new
            # document for each view, and a change of fragment alone is none.
            self.send_response(302)
            self.send_header("Location", "/#/" + path.removeprefix("/go/"))
            self.end_headers()
            return
        if not path.startswith("/api/"):
            super().do_GET()
            return
        body = answer(path)
        self._json(body or {"error": "unknown"}, 200 if body else 404)

    def do_POST(self) -> None:
        """Refuse: the demo changes nothing."""
        self._json(
            {
                "argv": [],
                "ok": False,
                "refused": True,
                "stderr": "",
                "stdout": "",
                "summary": "This is the demo: nothing is changed.",
            }
        )

    @override
    def log_message(self, format: str, *args: object) -> None:
        """Keep the check's output short."""


def main() -> None:
    """Serve on the loopback port until stopped."""
    handler = partial(Handler, directory=str(DIST))
    ThreadingHTTPServer(("127.0.0.1", PORT), handler).serve_forever()


if __name__ == "__main__":
    main()
