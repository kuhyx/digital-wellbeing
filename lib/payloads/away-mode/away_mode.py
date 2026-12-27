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

The heat guard (the fans and "the warmer, the less work") can also be switched
alone, at any time; the app "PC status" does it. The desktop, the sound and the
alarm then stay as they are. At night quiet hours have the fans and the clock,
and the guard only adds its slower steps. Switched off in a window it stays off
until that window ends; the next one is guarded again.

    away-mode on 2026-12-23T20:00 2026-12-27T12:00
    away-mode off           # end it now, and the heat guard too
    away-mode heat on [2026-12-27T20:00]    # no end: until it is switched off
    away-mode heat off
    away-mode resume        # what paused for heat goes on (when the service stops)
    away-mode status | active | test-alert
"""

from __future__ import annotations

import json
import os
import socket
import sys
import time
from datetime import datetime
from pathlib import Path

from fans import full_fans
from guard import CTL, TICK_S, Away, sh
from heat import CRAWL_C, EASE_C, LIMITS_C
from phone_push import Outbox, push
from quiet_hours import AWAY_CONF as CONF
from quiet_hours import QuietHours, in_window
from quiet_hours import away as in_away_window

# "on" or "off", and until when, if not for good. It goes before the window.
SWITCH = Path("/etc/away-mode-heat.conf")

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


def heat_guard() -> tuple[bool, str]:
    """Whether the heat guard is on now, and until when; empty: no end."""
    gone = in_away_window(CONF)
    usual = gone, window().split()[-1] if gone else ""
    try:
        word, *until = SWITCH.read_text().split()
        over = until and datetime.fromisoformat(until[0]) <= datetime.now()
    except (OSError, ValueError):
        return usual
    if over or word not in ("on", "off"):
        return usual
    return word == "on", until[0] if until and word == "on" else ""


def share(away: Away) -> None:
    """Write what the guard sees now, in one step."""
    SHARED.parent.mkdir(parents=True, exist_ok=True)
    heat, heat_until = heat_guard()
    now = {
        "at": time.time(),
        "on": in_away_window(CONF),
        "window": window(),
        "heat": heat,
        "heat_until": heat_until,
        "level": away.heat.level,
        "readings": away.readings(),
        "ease": EASE_C,
        "crawl": CRAWL_C,
        "limits": LIMITS_C,
    }
    fresh = SHARED.with_suffix(".new")
    fresh.write_text(json.dumps(now))
    fresh.replace(SHARED)


def one_round(away: Away, quiet_state: Path, minute: int) -> None:
    """What the window and the switch ask for now. ``minute``: of the day."""
    gone, heat = in_away_window(CONF), heat_guard()[0]
    if not gone and (away.entered is not None or away.notes_file.exists()):
        away.leave(heat=heat)
    # With somebody at home the nights are quiet.
    fans = heat and (gone or not in_window(minute))
    waiting = fans and quiet_state.exists() and not away.knobs.state.exists()
    if waiting and away.waited < 10:
        # Quiet hours give the fans back first, else their values are noted.
        away.waited, fans = away.waited + 1, False
    else:
        away.waited = 0
    away.tick(gone=gone, heat=heat, fans=fans)


def run() -> None:
    """The service: always runs, and reads the window and the switch itself."""
    away = Away(
        knobs=full_fans(),
        outbox=Outbox(),
        keep_desktop=os.environ.get("AWAY_KEEP_DESKTOP") == "1",
    )
    quiet_state = QuietHours().state

    def share_state() -> None:
        share(away)

    while True:
        ping()
        clock = datetime.now()
        one_round(away, quiet_state, clock.hour * 60 + clock.minute)
        away.part(share_state)
        time.sleep(TICK_S)


def write(conf: Path, text: str) -> None:
    """Write a setting, in one step."""
    fresh = conf.with_suffix(".new")
    fresh.write_text(f"{text}\n")
    fresh.replace(conf)


def arm(start: str, end: str) -> str:
    """Set the window."""
    first, last = datetime.fromisoformat(start), datetime.fromisoformat(end)
    if first.tzinfo or last.tzinfo or not max(first, datetime.now()) < last:
        msg = "need START < END, END in the future, both in local time"
        raise SystemExit(msg)
    if SWITCH.exists() and SWITCH.read_text().startswith("off"):
        SWITCH.unlink()  # that was for the window before
    write(CONF, f"{first:%Y-%m-%dT%H:%M} {last:%Y-%m-%dT%H:%M}")
    return f"away mode: {first:%a %d %b %H:%M} to {last:%a %d %b %H:%M}"


def turn_on(until: str = "") -> str:
    """Switch the heat guard on, alone; the window stays as it is."""
    if not until:
        write(SWITCH, "on")
        return "heat guard: on until you switch it off"
    last = datetime.fromisoformat(until)
    if last.tzinfo or last <= datetime.now():
        msg = "need an END in the future, in local time"
        raise SystemExit(msg)
    write(SWITCH, f"on {last:%Y-%m-%dT%H:%M}")
    return f"heat guard: on until {last:%a %d %b %H:%M}"


def turn_off() -> str:
    """Switch the heat guard off, alone. The next window is guarded again."""
    if in_away_window(CONF):
        write(SWITCH, f"off {window().split()[-1]}")
    else:
        SWITCH.unlink(missing_ok=True)
    return "heat guard: off"


def status() -> str:
    """The window, the service, and the readings."""
    service = sh("systemctl", "is-active", "away-mode.service")[1].strip()
    away = Away(knobs=full_fans(), outbox=Outbox())
    if SHARED.exists():  # the step is known only to the guard that runs
        away.heat.level = json.loads(SHARED.read_text())["level"]
    now = "ON" if in_away_window() else "not now"
    heat, until = heat_guard()
    guard = ("ON" + (f" until {until}" if until else "")) if heat else "off"
    held = [unit for scope in CTL for unit in away.notes().get(scope, [])]
    return (
        f"window: {window() or 'not set'} ({now}); service: {service}\n"
        f"heat guard: {guard}\n{away.summary()}\n"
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
            SWITCH.unlink(missing_ok=True)
            print("away mode: off, everything is back in a minute")
        case ["heat", "on"] | ["heat", "on", _]:
            print(turn_on(*argv[3:]))
        case ["heat", "off"]:
            print(turn_off())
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
