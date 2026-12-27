"""A fake PC for the tests of away mode: the sensors in files, the units in a set.

Used as ``import fake_pc`` with a folder as the program's first argument.
"""

import sys
import time
from pathlib import Path

import away_mode
import fans
import guard
import heat

tmp = Path(sys.argv[1])
conf = tmp / "away-mode.conf"
guard.AWAY_CONF = away_mode.CONF = conf
switch = away_mode.SWITCH = tmp / "away-mode-heat.conf"


def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"{value}\n")


def val(path):
    return path.read_text().strip()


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
        self.groups = self.root / "sys/fs/cgroup"
        for group in heat.SLOW:
            put(self.groups / group / "cpu.max", heat.FULL)
        self.units = [f"{group}/{unit}" for group in heat.JOBS
                      for unit in ("a.service", "one.slice/b.scope")]
        for group in (*heat.JOBS, *self.units, f"{heat.JOBS[0]}/one.slice"):
            put(self.groups / group / "cgroup.freeze", 0)
            put(self.groups / group / "cgroup.events", "populated 1\nfrozen 0")
        self.away = self.start()

    def work(self):
        """How much kuhy's programs may do; the files must agree."""
        slow = {val(self.groups / n / "cpu.max") == v for n, v in heat.SLOW.items()}
        still = {val(self.groups / n / "cgroup.freeze") for n in self.units}
        # A frozen slice would hang the user manager.
        for slice_ in (*heat.JOBS, f"{heat.JOBS[0]}/one.slice"):
            assert val(self.groups / slice_ / "cgroup.freeze") == "0", slice_
        return {(False, "0"): "normal", (True, "0"): "slow", (True, "1"): "paused"}[
            (*slow, *still)
        ]

    def pause_all(self):
        for name, slow in heat.SLOW.items():
            put(self.groups / name / "cpu.max", slow)
        for unit in self.units:
            put(self.groups / unit / "cgroup.freeze", 1)

    def start(self, **more):
        """A new process of the guard."""
        (self.root / "run").mkdir(exist_ok=True)
        return guard.Away(
            knobs=fans.full_fans(self.root / "sys", self.root / "run"),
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
