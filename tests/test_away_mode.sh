#!/bin/bash
# Away mode against a fake /sys and fake commands: full fans, the desktop kept
# off, switch-off only for lasting heat, and everything given back at the end.
# Then the morning unlock, which must do nothing while away mode is on.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO_DIR/lib/payloads/away-mode" \
	python3 - "$TMP_DIR" <<'PY'
import sys
import time
from datetime import datetime, timedelta
from pathlib import Path

import away_mode
import guard
import phone_push
import quiet_hours

tmp = Path(sys.argv[1])
conf = tmp / "away-mode.conf"
guard.AWAY_CONF = away_mode.CONF = conf


def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"{value}\n")


def val(path):
    return path.read_text().strip()


def fails(work, kind=BaseException):
    try:
        work()
    except kind:
        return True
    return False


# The clock of the guard, moved by hand.
class Clock:
    now = 1000.0


guard.time = type("T", (), {"monotonic": lambda: Clock.now, "sleep": time.sleep})


class Phone:
    def __init__(self):
        self.sent = []

    def put(self, title, body, tag):
        self.sent.append((title, body, tag))

    def flush(self, seconds):
        self.sent.append(("flush", seconds, ""))

    def titles(self):
        return [title for title, _, _ in self.sent]


class Pc:
    """A fake machine: the sensors in files, the units in a set."""

    def __init__(self, name):
        self.root, self.calls, self.clock = tmp / name, [], 1000.0
        self.hw = hw = self.root / "sys/class/hwmon"
        for i, (driver, temp) in enumerate(
            [("nvme", 60), ("k10temp", 57), ("nct6799", 45), ("gpufan", 55),
             ("spd5118", 46), ("spd5118", 49)]
        ):
            put(hw / f"hwmon{i}/name", driver)
            put(hw / f"hwmon{i}/temp1_input", temp * 1000)
        for n in (1, 2):
            put(hw / f"hwmon2/pwm{n}", 120)
            put(hw / f"hwmon2/pwm{n}_enable", 5)
        put(hw / "hwmon2/fan1_input", 0)
        put(hw / "hwmon2/fan2_input", 1900)
        for file, value in {
            "pwm1": 0, "pwm2": 0, "pwm1_enable": 2, "power1_max": 350000000,
            "fan1_input": 1500, "fan2_input": 1510, "temp3_input": 70000,
        }.items():
            put(hw / "hwmon3" / file, value)
        self.cpu0 = self.root / "sys/devices/system/cpu/cpu0/cpufreq"
        put(self.cpu0 / "scaling_min_freq", 3002233)
        put(self.cpu0 / "scaling_max_freq", 5663303)
        self.up = {"lightdm.service", "cups.socket", "pipewire.socket",
                   "wake-alarm-trigger.timer"}
        put(self.root / "lock", "UNLOCKED")
        self.parked = False
        self.away = self.start()

    def start(self, **more):
        """A new process of the guard."""
        (self.root / "run").mkdir(exist_ok=True)
        return guard.Away(
            knobs=guard.full_fans(self.root / "sys", self.root / "run"),
            outbox=Phone(), sh=self.sh, sleep=lambda seconds: None,
            notes_file=self.root / "var/notes.json",
            lock_state=self.root / "lock", **more,
        )

    def sh(self, *cmd, seconds=20):
        self.calls.append(" ".join(cmd))
        if cmd[0] == guard.PARK:
            return (0 if self.parked else 1), ""
        if "is-active" in cmd:
            units = [c for c in cmd if c.endswith((".service", ".socket", ".path", ".timer"))]
            states = ["active" if u in self.up else "inactive" for u in units]
            return (0 if "active" in states else 3), "\n".join(states)
        if "stop" in cmd:
            self.up -= set(cmd)
        if "start" in cmd:
            self.up |= {c for c in cmd if c.endswith((".service", ".socket", ".timer"))}
        if cmd[-1] == guard.ENTER:
            self.up.discard("lightdm.service")
            put(self.root / "lock", "LOCKED")
        if cmd[-1] == guard.UNLOCK:
            self.up.add("lightdm.service")
        return 0, ""

    def run(self, seconds, away=None):
        for _ in range(seconds // guard.TICK_S):
            (away or self.away).tick()
            Clock.now += guard.TICK_S

    def called(self, text):
        return sum(text in call for call in self.calls)


# --- the window ---
now = datetime.now()
stamp = lambda hours: f"{now + timedelta(hours=hours):%Y-%m-%dT%H:%M}"
for text, want in {
    f"{stamp(-1)} {stamp(1)}": True, f"{stamp(1)} {stamp(2)}": False,
    f"{stamp(-2)} {stamp(-1)}": False, "": False, "nonsense": False, stamp(-1): False,
}.items():
    conf.write_text(text)
    assert quiet_hours.away(conf) is want, text
assert fails(lambda: away_mode.arm(stamp(2), stamp(1)))
assert fails(lambda: away_mode.arm(stamp(-2), stamp(-1)))
away_mode.arm(stamp(-1), stamp(1))
assert conf.read_text() == f"{stamp(-1)} {stamp(1)}\n"

# --- a normal window ---
pc = Pc("normal")
pc.run(300)
card = pc.hw / "hwmon3"
assert val(pc.hw / "hwmon2/pwm1") == val(pc.hw / "hwmon2/pwm2") == "255"
assert val(pc.hw / "hwmon2/pwm1_enable") == "1"
assert val(card / "pwm1") == "200" and val(card / "power1_max") == "100000000"
assert val(pc.cpu0 / "scaling_max_freq") == "4200000"
assert pc.up == set(), pc.up
assert pc.called(guard.ENTER) == 1
assert pc.called("poweroff") == 0
(title, body, _), = pc.away.outbox.sent
assert title == f"Away mode is on until {stamp(1).replace('T', ' ')}", title
assert body.startswith("Desktop off. ") and "CPU 57," in body and "memory 49" in body

# The desktop or the sound comes back by itself: off again within a minute.
pc.up |= {"lightdm.service", "wake-alarm-trigger.timer"}
pc.run(66)
assert pc.up == set() and pc.called(guard.ENTER) == 2

# A parked desktop still runs, but nobody can reach it: that counts as off.
pc.parked = True
pc.up |= {"lightdm.service"}
pc.run(66)
assert pc.called(guard.ENTER) == 2 and pc.away.summary().startswith("Desktop off. ")
pc.parked = False
pc.up.clear()

# Its programs keep their sound; it goes when the desktop is really gone.
pc.parked = True
pc.up |= {"lightdm.service", "pipewire.socket", "wake-alarm-trigger.timer"}
pc.run(66)
assert pc.up == {"lightdm.service", "pipewire.socket"}, pc.up
pc.parked = False
pc.up.discard("lightdm.service")
pc.run(66)
assert pc.up == set(), pc.up

# A crash: the next process keeps full speed, and the first values.
again = pc.away = pc.start()
pc.run(180)
assert val(pc.hw / "hwmon2/pwm1") == "255"
assert again.outbox.titles() == ["Away mode's guard restarted, and works again"]

# Hot, but the cooling works: only slower.
put(pc.hw / "hwmon1/temp1_input", 80000)
pc.run(600)
assert val(pc.cpu0 / "scaling_max_freq") == "1500000" and pc.called("poweroff") == 0
put(pc.hw / "hwmon1/temp1_input", 50000)

# The end: all as before, and what was stopped runs again.
again.leave()
assert val(pc.hw / "hwmon2/pwm1_enable") == "5" and val(card / "pwm1_enable") == "2"
assert val(card / "power1_max") == "350000000"
assert val(pc.cpu0 / "scaling_max_freq") == "5663303"
assert val(pc.cpu0 / "scaling_min_freq") == "3002233"
assert pc.up == {"lightdm.service", "cups.socket", "pipewire.socket",
                 "wake-alarm-trigger.timer"}, pc.up
assert again.outbox.titles()[-1] == "Away mode ended"
assert not again.knobs.state.exists() and not again.notes_file.exists()

# --- too hot: every sensor, only when it lasts ---
for index, file, bad, name in [
    (1, "temp1_input", 88000, "CPU"), (3, "temp1_input", 86000, "graphics card"),
    (3, "temp3_input", 101000, "graphics memory"), (0, "temp1_input", 91000, "SSD"),
    (5, "temp1_input", 81000, "memory"), (2, "temp1_input", 76000, "mainboard"),
    (2, "fan2_input", 0, "CPU fan"),
]:
    pc = Pc(f"hot-{name}")
    sensor = pc.hw / f"hwmon{index}" / file
    good = val(sensor)
    pc.run(30)
    for _ in range(3):  # short peaks do not count
        put(sensor, bad)
        pc.run(27)
        put(sensor, good)
        pc.run(9)
    assert pc.called("poweroff") == 0, name
    put(sensor, bad)
    pc.run(33)
    # The phone first, then no switch-on by the wake alarm, then off.
    last = [c for c in pc.calls if "poweroff" in c or "rtcwake" in c]
    assert last == ["rtcwake -m disable", "systemctl poweroff -i",
                    "systemctl poweroff --force --force"], (name, last)
    (title, body, _), flush = pc.away.outbox.sent[-2:]
    assert title == "The PC switched itself off" and name in body, body
    assert flush[0] == "flush"

# --- no reading, or a graphics card fan stands still: told once, stays on ---
for file, value, title in [
    ("hwmon1/temp1_input", "x", "Away mode: no reading from: CPU"),
    ("hwmon3/fan2_input", 0, "Away mode: a graphics card fan stands still"),
]:
    pc = Pc(f"told-{value}")
    put(pc.hw / file, value)
    pc.run(600)
    assert pc.away.outbox.titles().count(title) == 1, pc.away.outbox.sent
    assert pc.called("poweroff") == 0
    assert val(pc.hw / "hwmon2/pwm1") == "255"
    # An unknown CPU temperature: the slowest clock.
    assert (val(pc.cpu0 / "scaling_max_freq") == "1500000") == (value == "x")

# One duty that breaks does not stop the others.
pc = Pc("broken")
pc.away.notes_file = Path("/proc/nothing/notes.json")
pc.run(90)
assert "Away mode: a part does not work" in pc.away.outbox.titles()
assert val(pc.hw / "hwmon2/pwm1") == "255" and pc.called(guard.ENTER)

# --- the daily message ---
pc = Pc("daily")
pc.run(180)
real = guard.datetime


class At(real):
    at = None

    @classmethod
    def now(cls):
        return cls.at


guard.datetime = At
pc.away.last_report = real(2026, 12, 24, 8, 59, 30)
pc.away.outbox.sent.clear()
for minute in range(3):
    At.at = real(2026, 12, 24, 9, minute, 20)
    pc.away.report()
assert pc.away.outbox.titles() == ["The PC is fine"]
guard.datetime = real

# The test hook leaves the desktop and the sound alone.
pc = Pc("hook")
pc.run(90, pc.start(keep_desktop=True))
assert pc.up == {"lightdm.service", "pipewire.socket"} and not pc.called(guard.ENTER)

# --- the outbox: tried again, in order, and never in the way ---
tries = []


def send(*message):
    tries.append(message)
    if len(tries) == 1:
        raise OSError("no network")


box = phone_push.Outbox(send)
box.put("one", "", "")
time.sleep(0.3)
box.flush(0.3)
box.put("two", "", "")
box.flush(5)
assert [title for title, *_ in tries] == ["one", "one", "two"] and not box.queue
print("away mode: all checks passed")
PY

# The unlock script ends at once while away mode is on, and says nothing.
out="$(AWAY_MODE=/bin/true DRY_RUN=1 bash "$REPO_DIR/lib/payloads/night-lockdown-unlock.sh" 2>&1)"
[[ -z $out ]] || {
	printf 'FAIL: the unlock ran in away mode: %s\n' "$out" >&2
	exit 1
}
echo "away mode: the unlock waits"
