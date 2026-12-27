#!/bin/bash
# The heat guard's own switch (away_mode.py, guard.py), against a fake PC: on
# and off at any time, next to an away window and to the quiet nights.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO_DIR/lib/payloads/away-mode:$REPO_DIR/tests/lib" \
	python3 - "$TMP_DIR" <<'PY'
from datetime import datetime, timedelta
from pathlib import Path

import away_mode
import guard
from away_mode import heat_guard, turn_off, turn_on
from fake_pc import Clock, Pc, conf, put, switch, val

read_text = Path.read_text
Path.read_text = lambda self, *a, **k: "9000.0 1.0" if str(self) == "/proc/uptime" else read_text(self, *a, **k)

now = datetime.now()
stamp = lambda hours: f"{now + timedelta(hours=hours):%Y-%m-%dT%H:%M}"
NOW_WINDOW = f"{stamp(-1)} {stamp(1)}"
NOON, NIGHT = 12 * 60, 23 * 60


def refused(work):
    try:
        work()
    except (SystemExit, ValueError):
        return True
    return False


# --- which one counts: the switch, else the window ---
for window, text, want in [
    ("", None, (False, "")),
    (NOW_WINDOW, None, (True, stamp(1))),
    ("", "on", (True, "")),
    ("", f"on {stamp(2)}", (True, stamp(2))),
    ("", f"on {stamp(-2)}", (False, "")),
    (NOW_WINDOW, f"off {stamp(1)}", (False, "")),
    (NOW_WINDOW, f"off {stamp(-2)}", (True, stamp(1))),
    (NOW_WINDOW, "", (True, stamp(1))),
    ("", "nonsense", (False, "")),
    ("", "on nonsense", (False, "")),
]:
    conf.write_text(window)
    switch.unlink(missing_ok=True) if text is None else switch.write_text(text)
    assert heat_guard() == want, (window, text, heat_guard())

conf.unlink()
switch.unlink(missing_ok=True)
assert "until you switch it off" in turn_on() and heat_guard() == (True, "")
turn_on(stamp(3))
assert switch.read_text() == f"on {stamp(3)}\n" and heat_guard() == (True, stamp(3))
assert refused(lambda: turn_on(stamp(-1))) and refused(lambda: turn_on("soon"))
assert heat_guard() == (True, stamp(3))
turn_off()
assert not switch.exists() and heat_guard() == (False, "")
turn_off()  # twice does no harm

# Off in a window: until its end, and never for a window set later.
away_mode.arm(stamp(-1), stamp(1))
turn_off()
assert switch.read_text() == f"off {stamp(1)}\n" and heat_guard() == (False, "")
away_mode.arm(stamp(-1), stamp(4))
assert heat_guard() == (True, stamp(4))
conf.unlink()


def rounds(pc, seconds, minute=NOON):
    for _ in range(seconds // guard.TICK_S):
        away_mode.one_round(pc.away, quiet, minute)
        Clock.now += guard.TICK_S


# --- on, with somebody at home: the fans and the clock, and nothing else ---
pc = Pc("home")
quiet = pc.root / "run/quiet-hours.json"
before = set(pc.up)
fan, clock = pc.hw / "hwmon2/pwm1", pc.cpu0 / "scaling_max_freq"
rounds(pc, 60)
assert val(fan) == "120" and val(clock) == "5663303" and pc.calls == [], "off: untouched"

turn_on()
rounds(pc, 300)
assert val(fan) == "255" and val(clock) == "4200000"
assert pc.up == before and pc.calls == [], pc.calls
assert pc.away.outbox.sent == [], "no message about away mode"

# Hot: it slows down as in a window. Switched off: all work goes on at once.
put(pc.hw / "hwmon1/temp1_input", 81000)
rounds(pc, 30)
assert pc.work() == "slow" and pc.away.outbox.titles() == ["The PC works very slowly now"]
turn_off()
rounds(pc, 3)
assert pc.work() == "normal" and not pc.away.heat.since
assert val(pc.hw / "hwmon2/pwm1_enable") == "5" and val(clock) == "5663303"
assert val(pc.hw / "hwmon3/pwm1_enable") == "2" and not pc.away.knobs.state.exists()
rounds(pc, 60)
assert pc.work() == "normal" and pc.up == before, "off stays off, hot or not"
put(pc.hw / "hwmon1/temp1_input", 57000)

# --- the night is quiet: no full fans, but heat still means less work ---
turn_on()
rounds(pc, 30)
rounds(pc, 3, NIGHT)
assert val(pc.hw / "hwmon2/pwm1_enable") == "5" and not pc.away.knobs.state.exists()
put(quiet, "{}")  # quiet hours have them now
put(fan, 84)
put(pc.hw / "hwmon1/temp1_input", 81000)
rounds(pc, 30, NIGHT)
assert val(fan) == "84" and pc.work() == "slow"
put(pc.hw / "hwmon1/temp1_input", 57000)
# The morning: only when quiet hours gave them back, or half a minute late.
rounds(pc, 15)
assert val(fan) == "84"
quiet.unlink()
rounds(pc, 3)
assert val(fan) == "255"
rounds(pc, 3, NIGHT)
put(quiet, "{}")
rounds(pc, 27)
assert not pc.away.knobs.state.exists()
rounds(pc, 6)
assert pc.away.knobs.state.exists()
quiet.unlink()
turn_off()
rounds(pc, 3)

# --- off and on in a window: the desktop stays off all the time ---
pc = Pc("window")
quiet = pc.root / "run/quiet-hours.json"
fan = pc.hw / "hwmon2/pwm1"
away_mode.arm(stamp(-1), stamp(1))
rounds(pc, 90, NIGHT)
assert val(fan) == "255" and pc.up == set(), "nobody home: full fans at night too"
turn_off()
rounds(pc, 90)
assert val(pc.hw / "hwmon2/pwm1_enable") == "5" and pc.up == set()
turn_on()
rounds(pc, 90)
assert val(fan) == "255" and pc.up == set()
# The window ends, the guard was switched on: the desktop is back, it stays.
conf.unlink()
rounds(pc, 90)
assert "lightdm.service" in pc.up and "cups.socket" in pc.up, pc.up
assert val(fan) == "255" and pc.away.outbox.titles().count("Away mode ended") == 1
assert pc.away.entered is None and not pc.away.notes_file.exists()

# A restart past the end of a window, with the guard off, gives all back.
turn_off()
away_mode.arm(stamp(-1), stamp(1))
rounds(pc, 90)
pc.away = pc.start()
conf.unlink()
rounds(pc, 3)
assert "lightdm.service" in pc.up and val(pc.hw / "hwmon2/pwm1_enable") == "5"

# --- the phone sees it, and the command line sets it ---
import json

away_mode.SHARED = pc.root / "shared/status.json"
for argv, heat, until in [
    (["heat", "on"], True, ""),
    (["heat", "on", stamp(2)], True, stamp(2)),
    (["heat", "off"], False, ""),
    (["heat", "on"], True, ""),
    (["off"], False, ""),
]:
    assert away_mode.main(["away-mode", *argv]) == 0
    away_mode.share(pc.away)
    shared = json.loads(away_mode.SHARED.read_text())
    assert (shared["heat"], shared["heat_until"], shared["on"]) == (heat, until, False), argv
assert away_mode.main(["away-mode", "heat", "maybe"]) == 1
print("away switch: all checks passed")
PY
