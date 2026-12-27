"""Heat, in away mode and when kuhy asks: less work long before a part gets too hot.

The steps, each only when the one before was not enough:

- ease: the clock goes down as soon as any part passes ``EASE_C``.
- crawl: past ``CRAWL_C`` all of kuhy's programs share one slow core.
- pause: at ``LIMITS_C``, or when crawling does not help, they stand still.
- off: still at the limit after ``OFF_S`` of that. The PC makes nearly no heat
  then, so its cooling is broken or the heat comes from outside.

Everything goes on by itself, one step at a time, when the PC is cool again.
"""

from __future__ import annotations

import os
from collections.abc import Callable
from dataclasses import dataclass, field
from pathlib import Path

from fans import on_card
from quiet_hours import log

# Full load reached CPU 74, card 63, its memory 76, SSD 75, memory 50, board 51.
EASE_C = {
    "CPU": 70,
    "graphics card": 70,
    "graphics memory": 84,
    "SSD": 72,
    "memory": 60,
    "mainboard": 60,
}
CRAWL_C = {
    "CPU": 80,
    "graphics card": 77,
    "graphics memory": 92,
    "SSD": 80,
    "memory": 70,
    "mainboard": 68,
}
# Below what harms the part. The CPU limits itself at 89 C.
LIMITS_C = {
    "CPU": 87,
    "graphics card": 85,
    "graphics memory": 100,
    "SSD": 90,
    "memory": 80,
    "mainboard": 75,
}
CPU_FAN, GPU_FAN, STOPPED_RPM = "CPU fan", "graphics card fan", 200
NORMAL, CRAWL, PAUSE = 0, 1, 2
CRAWL_S, PAUSE_S, NO_HELP_S, COOL_S, OFF_S = 9, 30, 180, 180, 600
TEXT = {
    NORMAL: ("The PC is cool again", "All work goes on at normal speed."),
    CRAWL: ("The PC works very slowly now", "It speeds up when it is cool."),
    PAUSE: ("All work on the PC is paused", "It goes on when the PC is cool."),
}

# cpu.max is "microseconds of work, in each so many": 100000 is one core. The
# guard itself runs in system.slice, so that one keeps more.
SLOW = {"user.slice": "100000 100000", "system.slice": "400000 100000"}
FULL = "max 100000"
# Not the user manager and not the parked screen: the guard talks to them.
MANAGER = "user.slice/user-1000.slice/user@1000.service"
JOBS = [f"{MANAGER}/{name}.slice" for name in ("capped", "todoimpl", "app")]

Readings = dict[str, float | None]


def read_sensors(sys_root: Path) -> Readings:
    """Every watched value; None where a sensor does not answer."""

    def read(driver: str, name: str, scale: int = 1000) -> list[float] | None:
        try:
            return [
                int((path / name).read_text()) / scale
                for path in (sys_root / "class/hwmon").glob("hwmon*")
                if (path / "name").read_text().strip().startswith(driver)
            ] or None
        except (OSError, ValueError):
            return None

    def card() -> list[list[float] | None]:
        files = {"temp1_input": 1000, "temp3_input": 1000, "fan1_input": 1}
        files["fan2_input"] = 1
        return [read("gpufan", name, scale) for name, scale in files.items()]

    try:
        temp, memory, *card_fans = on_card(card)
    except TimeoutError:  # the other parts must stay watched
        temp = memory = None
        card_fans = [None]
    temps = {
        "CPU": read("k10temp", "temp1_input"),
        "graphics card": temp,
        "graphics memory": memory,
        "SSD": read("nvme", "temp1_input"),
        "memory": read("spd5118", "temp1_input"),
        "mainboard": read("nct6", "temp1_input"),
    }
    found: Readings = {name: max(got) if got else None for name, got in temps.items()}
    cpu_fan = read("nct6", "fan2_input", 1)
    found[CPU_FAN] = cpu_fan[0] if cpu_fan else None
    found[GPU_FAN] = min(f[0] for f in card_fans) if all(card_fans) else None
    return found


def over(readings: Readings, table: dict[str, int]) -> list[str]:
    """The parts at or past their temperature in the table."""
    return [
        f"{name} {value:.0f} C"
        for name, most in table.items()
        if (value := readings.get(name)) is not None and value >= most
    ]


def excess(readings: Readings) -> float | None:
    """How far the worst part is past its ease mark; None: CPU or SSD unknown."""
    if readings.get("CPU") is None or readings.get("SSD") is None:
        return None
    return max(
        value - most
        for name, most in EASE_C.items()
        if (value := readings.get(name)) is not None
    )


@dataclass
class Heat:
    """Which step is needed now, and the files that make it so."""

    # Title and text; ``True``: send it even if it was sent not long ago.
    tell: Callable[[str, str, bool], bool]
    cgroups: Path = Path("/sys/fs/cgroup")
    level: int = NORMAL
    told: bool = False
    since: dict[str, float] = field(default_factory=dict)

    def held(self, key: str, seconds: float, now: float, *, bad: bool) -> bool:
        """Whether something has been so without a break for that long."""
        if not bad:
            self.since.pop(key, None)
            return False
        return now - self.since.setdefault(key, now) >= seconds

    def step(self, readings: Readings, now: float) -> str | None:
        """One tick. Text: why the PC must switch off, as nothing else helped."""
        fan = readings.get(CPU_FAN)
        still = fan is not None and fan < STOPPED_RPM
        hot, limit = over(readings, CRAWL_C), over(readings, LIMITS_C)
        crawl = self.held("crawl", CRAWL_S, now, bad=bool(hot))
        # Without its fan the CPU can still work this slowly.
        crawl |= self.held("fan", PAUSE_S, now, bad=still)
        pause = self.held("pause", PAUSE_S, now, bad=bool(limit))
        no_help = self.level == CRAWL and bool(hot)
        pause |= self.held("no help", NO_HELP_S, now, bad=no_help)
        cool = self.level > NORMAL and not still and not over(readings, EASE_C)
        if pause or crawl:
            why = [*hot, f"CPU fan {fan:.0f} rpm"] if still else hot
            self.go(max(self.level, PAUSE if pause else CRAWL), why)
        elif self.held("cool", COOL_S, now, bad=cool):
            self.go(self.level - 1, [])
        if pause or crawl or self.level == NORMAL:
            self.since.pop("cool", None)
        self.apply()
        broken = self.level == PAUSE and bool(limit)
        if self.held("off", OFF_S, now, bad=broken):
            return f"{', '.join(limit)}, with all work paused for 10 minutes."
        return None

    def go(self, level: int, why: list[str]) -> None:
        """Change the step. The phone hears of each worse one, and of the end."""
        if level == self.level:
            return
        worse, self.level = level > self.level, level
        self.since.pop("cool", None)
        title, body = TEXT[level]
        body = f"{', '.join(why)}. {body}" if why else body
        log(f"heat: {title}: {body}")
        if worse:
            self.told |= self.tell(title, body, False)
        elif level == NORMAL and self.told:
            self.tell(title, body, True)
            self.told = False

    def apply(self) -> None:
        """Make the step so. Repeated each tick, as systemd may undo it."""
        for name, slow in SLOW.items():
            self.put(f"{name}/cpu.max", slow, FULL, on=self.level >= CRAWL)
        for unit in self.units():
            pause = self.level >= PAUSE and self.busy(unit)
            self.put(f"{unit}/cgroup.freeze", "1", "0", on=pause)

    def busy(self, unit: str) -> bool:
        """Whether programs run in it. A service between two starts has none."""
        try:
            return "populated 1" in (self.cgroups / unit / "cgroup.events").read_text()
        except OSError:
            return False

    def units(self) -> list[str]:
        """Every program group below ``JOBS``, new ones too.

        Not the slices above them, and none without programs: systemd starts a
        program right inside its group, and hangs until that start is over. In a
        frozen group it is over only after the pause.
        """
        return [
            folder
            for name in JOBS
            for folder, _, _ in os.walk(self.cgroups / name)
            if folder.endswith((".service", ".scope"))
        ]

    def put(self, file: str, ours: str, usual: str, *, on: bool) -> None:
        """Set ours, or take back ours."""
        path = self.cgroups / file
        try:
            if (path.read_text().strip() == ours) != on:
                path.write_text(ours if on else usual)
        except FileNotFoundError:  # a group that is not there has no work
            pass
        except OSError as err:
            log(f"heat: {path} not set: {err}")

    def release(self) -> None:
        """Everything runs again."""
        self.level, self.told = NORMAL, False
        self.since.clear()
        self.apply()
