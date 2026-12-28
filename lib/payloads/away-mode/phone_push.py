"""Messages from the PC to kuhy's phone, through his own app store app.

One small write to his Realtime Database for each message. The store on the
phone holds a stream open on it and shows the message with a sound (app-store:
WakeStream.kt, TapNote.kt). A phone that was offline reads the last message of
each kind when it is back, for four days.
"""

from __future__ import annotations

import json
import re
import threading
import time
import urllib.parse
import urllib.request
from collections import deque
from collections.abc import Callable
from pathlib import Path
from typing import Any

from quiet_hours import USER, log

CONFIG = Path(f"/home/{USER}/.config")
# Both belong to other programs and are only read here.
DATABASE_FILE = CONFIG / "crdt-sync/firebase.json"
LOGIN_FILE = CONFIG / "todoImplementer/firebase_auth.json"
TOKEN_URL = "https://securetoken.googleapis.com/v1/token"
NODE = "wake/v1/com-kuhy-app_store-note-"


def _send(method: str, url: str, query: dict[str, str], body: bytes) -> dict[str, Any]:
    full = f"{url}?{urllib.parse.urlencode(query)}"
    request = urllib.request.Request(full, body, method=method)
    with urllib.request.urlopen(request, timeout=10) as answer:
        return json.load(answer)


def push(title: str, body: str, tag: str) -> None:
    """Show a message on the phone. Raises when it was not taken."""
    database = json.loads(DATABASE_FILE.read_text())
    login = json.loads(LOGIN_FILE.read_text())
    form = {"grant_type": "refresh_token", "refresh_token": login["refresh_token"]}
    token = _send(
        "POST",
        TOKEN_URL,
        {"key": database["apiKey"]},
        urllib.parse.urlencode(form).encode(),
    )["id_token"]
    now = time.time_ns() // 1_000_000
    event = {"id": str(now), "at": now, "data": {"title": title, "body": body}}
    # A new one replaces the old one with the same tag.
    node = NODE + (re.sub(r"[^A-Za-z0-9]+", "_", tag) or "pc")
    url = f"{database['databaseUrl'].rstrip('/')}/{node}.json"
    _send("PUT", url, {"auth": token}, json.dumps(event).encode())


class Outbox:
    """Sends in its own thread, so a dead network never delays the guard."""

    def __init__(self, send: Callable[[str, str, str], None] = push) -> None:
        """Start the thread."""
        self.send, self.queue, self.new = send, deque(), threading.Event()
        threading.Thread(target=self._run, daemon=True).start()

    def put(self, title: str, body: str, tag: str) -> None:
        """Send this now, or each minute until it works."""
        log(f"phone: {title}: {body}")
        self.queue.append((title, body, tag))
        self.new.set()

    def flush(self, seconds: float) -> None:
        """Wait until all is sent, but not longer than this."""
        end = time.monotonic() + seconds
        while self.queue and time.monotonic() < end:
            time.sleep(0.2)

    def _run(self) -> None:
        while True:
            self.new.wait(timeout=60)
            self.new.clear()
            while self.queue:
                try:
                    self.send(*self.queue[0])
                except Exception as err:  # noqa: BLE001 - whatever it was: again
                    # Not its text: that can hold the address, and so the token.
                    why = f"{type(err).__name__} {getattr(err, 'code', '')}".strip()
                    log(f"phone not reached, again in a minute: {why}")
                    break
                self.queue.popleft()
