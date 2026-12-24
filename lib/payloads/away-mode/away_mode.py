#!/usr/bin/env python3
"""Away mode: nobody is home, so the PC runs dark, cool and guarded.

The opposite of quiet-hours.py (which steps aside meanwhile). In the window of
``/etc/away-mode.conf`` ("START END", local time):

* every fan runs at full speed, the CPU is capped at 4.2 GHz, the graphics card
  keeps its lowest power limit;
* the desktop is off (night lockdown, held all day), and so are the sound, the
  wake alarm, printing and automatic updates;
* every 3 s all sensors are read. The warmer a part gets, the less the PC works:
  a lower clock, then one slow core, then nothing at all (heat.py). It switches
  off only when 10 minutes of nothing did not help, and nothing switches it on;
* the phone is told: at the start and the end, at 09:00 and 20:00 that all is
  well (no message = the PC or the network is down), and at every problem.

A crash leaves the fans at full speed, and the service starts again. A reboot
inside the window comes back into the mode. At the end everything returns.

    away-mode on 2026-12-23T20:00 2026-12-27T12:00
    away-mode off           # end it now
    away-mode stream 3      # the desktop is on for 3 hours, to stream from it
    away-mode stream off    # locked again within a minute
    away-mode resume        # what paused for heat goes on (when the service stops)
    away-mode status | active | streaming | test-alert

``stream`` changes only the desktop: the fans, the lower clocks and the guard
against heat stay, and so does the curfew at night. Programs that draw with
OpenGL, Steam too, hang while the desktop is locked.
"""

from __future__ import annotations

import json
import os
import socket
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

import guard
from guard import CTL, TICK_S, Away, full_fans, sh, streaming
from heat import CRAWL_C, EASE_C, LIMITS_C
from phone_push import Outbox, push
from quiet_hours import AWAY_CONF as CONF
from quiet_hours import QuietHours
from quiet_hours import away as in_away_window

# Written at every tick, also outside the window. The app "PC status"
# (kuhyx/pc-status) shows it, so the phone sees exactly what the guard sees.
SHARED = Path("/run/away-mode/status.json")


def ping() -> None:
    """Tell systemd's watchdog that the loop runs."""
    address = os.environ.get("NOTIFY_SOCKET")
    if address:
        with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as channel:
            channel.sendto(b"WATCHDOG=1", address.replace("@", "\0", 1))


def window() -> str:
    """The window as text; empty: not set."""
    return CONF.read_text().strip() if CONF.exists() else ""


def share(away: Away) -> None:
    """Write what the guard sees now, in one step."""
    SHARED.parent.mkdir(parents=True, exist_ok=True)
    now = {
        "at": time.time(),
        "on": in_away_window(CONF),
        "window": window(),
        "level": away.heat.level,
        "readings": away.readings(),
        "ease": EASE_C,
        "crawl": CRAWL_C,
        "limits": LIMITS_C,
    }
    fresh = SHARED.with_suffix(".new")
    fresh.write_text(json.dumps(now))
    fresh.replace(SHARED)


def run() -> None:
    """The service: always runs, and reads the window itself."""
    away = Away(
        knobs=full_fans(),
        outbox=Outbox(),
        keep_desktop=os.environ.get("AWAY_KEEP_DESKTOP") == "1",
    )
    quiet_state, waited = QuietHours().state, 0

    def share_state() -> None:
        share(away)

    while True:
        ping()
        if in_away_window():
            # Quiet hours give the fans back first, else their values are noted.
            if away.entered is None and quiet_state.exists() and waited < 10:
                waited += 1
            else:
                away.tick()
        elif away.entered or away.knobs.state.exists() or away.notes_file.exists():
            away.leave()
            waited = 0
        away.part(share_state)
        time.sleep(TICK_S)


def arm(start: str, end: str) -> str:
    """Set the window."""
    first, last = datetime.fromisoformat(start), datetime.fromisoformat(end)
    if first.tzinfo or last.tzinfo or not max(first, datetime.now()) < last:
        msg = "need START < END, END in the future, both in local time"
        raise SystemExit(msg)
    fresh = CONF.with_suffix(".new")
    fresh.write_text(f"{first:%Y-%m-%dT%H:%M} {last:%Y-%m-%dT%H:%M}\n")
    fresh.replace(CONF)
    return f"away mode: {first:%a %d %b %H:%M} to {last:%a %d %b %H:%M}"


def stream(hours: str) -> str:
    """Turn the desktop on for some hours; "off": lock it again."""
    if hours == "off":
        guard.STREAM.unlink(missing_ok=True)
        return "streaming: off, the desktop locks within a minute"
    try:
        end = datetime.now() + timedelta(hours=float(hours))
    except (ValueError, OverflowError):
        end = datetime.min
    if not datetime.now() < end <= datetime.now() + timedelta(hours=12):
        msg = "need a number of hours, 12 at most, or: off"
        raise SystemExit(msg)
    if not in_away_window(CONF):
        msg = "away mode is not on, so nothing holds the desktop"
        raise SystemExit(msg)
    guard.STREAM.parent.mkdir(parents=True, exist_ok=True)
    fresh = guard.STREAM.with_suffix(".new")
    fresh.write_text(f"{end.timestamp():.0f}\n")
    fresh.replace(guard.STREAM)
    return (
        f"streaming: until {end:%H:%M}. The desktop is on within a minute, "
        "but never in the curfew."
    )


def status() -> str:
    """The window, the service, and the readings."""
    service = sh("systemctl", "is-active", "away-mode.service")[1].strip()
    away = Away(knobs=full_fans(), outbox=Outbox())
    if SHARED.exists():  # the step is known only to the guard that runs
        away.heat.level = json.loads(SHARED.read_text())["level"]
    now = "ON" if in_away_window() else "not now"
    now += ", streaming" if streaming() else ""
    held = [unit for scope in CTL for unit in away.notes().get(scope, [])]
    return (
        f"window: {window() or 'not set'} ({now}); service: {service}\n{away.summary()}\n"
        f"stopped for now: {' '.join(held) or 'nothing'}"
    )


def main(argv: list[str]) -> int:
    """See the top of the file."""
    match argv[1:]:
        case ["run"]:
            run()
        case ["active"]:
            return 0 if in_away_window() else 1
        case ["on", start, end]:
            print(arm(start, end))
        case ["off"]:
            CONF.unlink(missing_ok=True)
            print("away mode: off, everything is back in a minute")
        case ["stream", hours]:
            print(stream(hours))
        case ["streaming"]:
            return 0 if streaming() else 1
        case ["resume"]:
            Away(knobs=full_fans(), outbox=Outbox()).heat.release()
        case ["status"]:
            print(status())
        case ["test-alert"]:
            push("Away mode: test", "Messages from the PC arrive.", "test")
        case _:
            print(__doc__)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
