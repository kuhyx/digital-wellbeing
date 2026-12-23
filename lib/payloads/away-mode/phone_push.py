"""Messages from the PC to kuhy's phone, through his own app store app."""

from __future__ import annotations

import base64
import json
import subprocess
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from collections import deque
from collections.abc import Callable
from pathlib import Path
from typing import Any

from quiet_hours import USER, log

TOPIC_FILE = Path(f"/home/{USER}/data/cloud/apps/push.json")
KEY_FILE = Path(f"/home/{USER}/.config/todoImplementer/fcm-service-account.json")
SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
GRANT = "urn:ietf:params:oauth:grant-type:jwt-bearer"
SEND_URL = "https://fcm.googleapis.com/v1/projects/{}/messages:send"


def _post(url: str, body: bytes, headers: dict[str, str]) -> dict[str, Any]:
    request = urllib.request.Request(url, body, headers)
    with urllib.request.urlopen(request, timeout=10) as answer:
        return json.load(answer)


def _token(key: dict[str, str]) -> str:
    """Google's access token for the key: a JWT, signed RS256 by openssl."""

    def b64(raw: bytes) -> str:
        return base64.urlsafe_b64encode(raw).rstrip(b"=").decode()

    now = int(time.time())
    claims = {
        "iss": key["client_email"],
        "scope": SCOPE,
        "aud": key["token_uri"],
        "iat": now,
        "exp": now + 3600,
    }
    head = {"alg": "RS256", "typ": "JWT"}
    text = ".".join(b64(json.dumps(part).encode()) for part in (head, claims))
    with tempfile.NamedTemporaryFile("w", encoding="utf-8") as pem:  # mode 0600
        pem.write(key["private_key"])
        pem.flush()
        signed = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", pem.name],
            input=text.encode(),
            capture_output=True,
            check=True,
            timeout=10,
        )
    form = {"grant_type": GRANT, "assertion": f"{text}.{b64(signed.stdout)}"}
    body = urllib.parse.urlencode(form).encode()
    return _post(key["token_uri"], body, {})["access_token"]


def push(title: str, body: str, tag: str) -> None:
    """Show a message on the phone. Raises when it was not taken."""
    key = json.loads(KEY_FILE.read_text())
    message = {
        "topic": json.loads(TOPIC_FILE.read_text())["topic"],
        "notification": {"title": title, "body": body},
        "android": {
            "priority": "HIGH",
            "ttl": "345600s",  # four days: the phone may be offline
            "notification": {
                "tag": f"away-{tag}",  # a new one replaces the old one
                "notification_priority": "PRIORITY_MAX",
                "default_sound": True,
            },
        },
    }
    _post(
        SEND_URL.format(key["project_id"]),
        json.dumps({"message": message}).encode(),
        {"Authorization": f"Bearer {_token(key)}", "Content-Type": "application/json"},
    )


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
                    log(f"phone not reached, again in a minute: {err}")
                    break
                self.queue.popleft()
