"""The guard of away mode: what it holds, what it watches, what it does."""

from __future__ import annotations

import json
import shutil
import subprocess
import time
from collections.abc import Callable
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Any

from heat import CPU_FAN, GPU_FAN, LIMITS_C, PAUSE, STOPPED_RPM, Heat, excess
from phone_push import Outbox
from quiet_hours import (
    AWAY_CONF,
    AWAY_STATE,
    MIN_KHZ,
    USER,
    QuietHours,
    log,
    next_khz,
)

NOTES = Path("/var/lib/away-mode/notes.json")
LOCK_STATE = Path("/var/lib/night-lockdown/state")
# When the desktop may be used from afar until: seconds since 1970. In /run, so
# a reboot ends it.
STREAM = Path("/run/away-mode/stream")
ENTER = "/usr/local/bin/night-lockdown-enter.sh"
UNLOCK = "/usr/local/bin/night-lockdown-unlock.sh"
PARK = "/usr/local/bin/night-lockdown-park.sh"
DESKTOP = "lightdm.service"

FULL_DUTY, GPU_FAST_DUTY = 255, 200
TICK_S, PATIENCE_S, HELLO_S = 3, 30, 120
ALERT_AGAIN_S = 6 * 3600
REPORT_HOURS = 9, 20
DISK_FULL = 0.95

# Stopped in the window, started again after it. In the order of starting. The
# automatic update is not here: its unit asks ``away-mode active`` itself.
HOLD = {
    "system": ["cups.socket", "cups.path", "cups.service"],
    "user": [
        "pipewire.socket",
        "pipewire-pulse.socket",
        "pipewire.service",
        "wireplumber.service",
        "pipewire-pulse.service",
        "music-parallelism.service",
        "opentabletdriver.service",
        "cs2-coach-inputrec.service",
        "wake-alarm-trigger.timer",
        "wake-alarm-fallback.timer",
        "wake-alarm-rtc.timer",
        "omniroute-update.timer",
        "pkgsync.timer",
        "wallpaper-rotator.timer",
    ],
}
CTL = {
    "system": ["systemctl"],
    "user": ["systemctl", "--user", "-M", f"{USER}@"],
}


def sh(*cmd: str, seconds: int = 20) -> tuple[int, str]:
    """Run a command: exit code and output. -1 when it hung or is missing."""
    try:
        done = subprocess.run(
            cmd, check=False, capture_output=True, text=True, timeout=seconds
        )
    except (OSError, subprocess.SubprocessError) as err:
        log(f"{cmd[0]} did not work: {err}")
        return -1, ""
    return done.returncode, done.stdout


def streaming() -> bool:
    """Whether kuhy uses the desktop from afar now (``away-mode stream``)."""
    try:
        return datetime.now().timestamp() < float(STREAM.read_text())
    except (OSError, ValueError):
        return False


class FullFans(QuietHours):
    """The same knobs as in quiet hours, turned the other way."""

    # How far the worst part is past its ease mark. None: the lowest clock.
    past: float | None = None

    def step(self) -> None:
        """One tick: hold the fans, and slow the CPU down when a part is warm."""
        known = self.past is not None
        self.khz = next_khz(self.khz, self.past, 0, 0) if known else MIN_KHZ
        self.apply()


def full_fans(sys_root: Path = Path("/sys"), run: Path = Path("/run")) -> FullFans:
    """The real machine's knobs."""
    return FullFans(
        sys_root=sys_root,
        state=run / AWAY_STATE.name,
        start_duty=FULL_DUTY,
        duty=FULL_DUTY,  # a restart after a crash goes on without ``enter``
        gpu_duty=GPU_FAST_DUTY,
    )


@dataclass
class Away:
    """The guard. The tests use other knobs, ``outbox``, ``sh`` and ``sleep``."""

    knobs: FullFans
    outbox: Outbox
    sh: Callable[..., tuple[int, str]] = sh
    sleep: Callable[[float], None] = time.sleep
    notes_file: Path = NOTES
    lock_state: Path = LOCK_STATE
    # Test hook: a real window without touching the desktop or the sound.
    keep_desktop: bool = False
    since: dict[str, float] = field(default_factory=dict)
    alerted: dict[str, float] = field(default_factory=dict)
    entered: float | None = None
    greeted: bool = False
    next_minute: float = 0.0
    next_smart: float = 0.0
    last_report: datetime = field(default_factory=datetime.now)
    heat: Heat = field(init=False)

    def __post_init__(self) -> None:
        """Heat acts on the same machine, and tells through the same phone."""
        self.heat = Heat(self.tell_heat, self.knobs.sys_root / "fs/cgroup")

    # --- what the machine says ---

    def readings(self) -> dict[str, float | None]:
        """Every watched value; None where a sensor does not answer."""
        hwmon = self.knobs.sys_root / "class/hwmon"

        def read(driver: str, name: str, scale: int = 1000) -> list[float] | None:
            try:
                return [
                    int((path / name).read_text()) / scale
                    for path in hwmon.glob("hwmon*")
                    if (path / "name").read_text().strip().startswith(driver)
                ] or None
            except (OSError, ValueError):
                return None

        temps = {
            "CPU": read("k10temp", "temp1_input"),
            "graphics card": read("gpufan", "temp1_input"),
            "graphics memory": read("gpufan", "temp3_input"),
            "SSD": read("nvme", "temp1_input"),
            "memory": read("spd5118", "temp1_input"),
            "mainboard": read("nct6", "temp1_input"),
        }
        found = {name: max(got) if got else None for name, got in temps.items()}
        cpu_fan = read("nct6", "fan2_input", 1)
        card = [read("gpufan", f"fan{i}_input", 1) for i in (1, 2)]
        found[CPU_FAN] = cpu_fan[0] if cpu_fan else None
        found[GPU_FAN] = min(c[0] for c in card) if all(card) else None
        return found

    def desktop_on(self) -> bool:
        """Whether a graphical login or session can be used."""
        if self.sh("systemctl", "is-active", "--quiet", DESKTOP)[0] != 0:
            return False
        return self.sh(PARK, "parked")[0] != 0  # parked: it runs, out of reach

    def summary(self) -> str:
        """The real state now, for the phone."""
        now = {k: "?" if v is None else f"{v:.0f}" for k, v in self.readings().items()}
        temps = ", ".join(f"{name} {now[name]}" for name in LIMITS_C)
        return (
            f"{['', 'Work is very slow. ', 'All work is paused. '][self.heat.level]}"
            f"Desktop {'ON' if self.desktop_on() else 'off'}. "
            f"Temperatures in C: {temps}. "
            f"Fans: CPU {now[CPU_FAN]}, graphics card {now[GPU_FAN]} rpm."
        )

    # --- telling kuhy ---

    def alert(self, key: str, title: str, body: str, tag: str = "") -> bool:
        """Tell about a problem, and again only after hours."""
        now = time.monotonic()
        if now - self.alerted.get(key, -ALERT_AGAIN_S) < ALERT_AGAIN_S:
            return False
        self.alerted[key] = now
        self.outbox.put(title, body, tag or key.replace(" ", "-"))
        return True

    def tell_heat(self, title: str, body: str, always: bool) -> bool:
        """Tell about the heat; one message, so the newest is what counts."""
        if always:
            self.alerted.pop(title, None)
        return self.alert(title, title, body, "heat")

    def part(self, work: Callable[[], Any]) -> Any:
        """Run one duty; its failure is told, and never stops the others."""
        try:
            return work()
        except Exception as err:  # noqa: BLE001 - the guard must go on
            log(f"{work.__name__} failed: {type(err).__name__}: {err}")
            self.alert(
                f"failed {work.__name__}",
                "Away mode: a part does not work",
                f"{work.__name__}: {err}. The rest goes on.",
            )
            return None

    # --- the duties ---

    def danger(self) -> str | None:
        """Work less when it is hot. Text: why the PC must switch off now."""
        self.knobs.past = None  # stays so if this fails
        now, seen = time.monotonic(), self.readings()
        for name, value in seen.items():
            # A hot part or a CPU without its fan is for ``heat``.
            bad = value is None or (name == GPU_FAN and value < STOPPED_RPM)
            if not bad:
                self.since.pop(name, None)
            elif now - self.since.setdefault(name, now) < PATIENCE_S:
                continue
            elif value is None:
                self.alert(
                    f"no {name}",
                    f"Away mode: no reading from: {name}",
                    "The other sensors still work. The PC stays on.",
                )
            else:
                self.alert(
                    name,
                    "Away mode: a graphics card fan stands still",
                    "The PC stays on, and works less if the card gets hot.",
                )
        why = self.heat.step(seen, now)
        self.knobs.past = None if self.heat.level else excess(seen)
        return why

    def power_off(self, why: str) -> None:
        """Tell the phone, then switch off so that nothing switches it on."""
        self.outbox.put(
            "The PC switched itself off",
            f"{why} It stays off until you press the power button. "
            "Look at it before you use it.",
            "power-off",
        )
        self.outbox.flush(20)
        self.sh("rtcwake", "-m", "disable")  # the wake alarm's switch-on time
        self.sh("systemctl", "poweroff", "-i")  # -i: no program may block it
        self.sleep(120)  # the shutdown ends this process long before
        self.sh("sync")
        self.sh("systemctl", "poweroff", "--force", "--force")

    def darken(self) -> None:
        """Keep the desktop off: the night lockdown, all day.

        Not while kuhy streams from it. The curfew still locks it at night.
        """
        if streaming():
            return
        locked = self.lock_state.exists() and (
            self.lock_state.read_text().strip() == "LOCKED"
        )
        if self.keep_desktop or (locked and not self.desktop_on()):
            return
        # Its own unit: it may take minutes, and the guard must not wait.
        self.sh("systemd-run", "--collect", "--unit=away-lockdown", ENTER)

    def notes(self) -> dict[str, Any]:
        """What must outlive a crash or a reboot."""
        try:
            return json.loads(self.notes_file.read_text())
        except (OSError, ValueError):
            return {}

    def note(self, **new: Any) -> None:
        """Add to the notes, in one step."""
        self.notes_file.parent.mkdir(parents=True, exist_ok=True)
        fresh = self.notes_file.with_suffix(".new")
        fresh.write_text(json.dumps({**self.notes(), **new}))
        fresh.replace(self.notes_file)

    def hold_units(self) -> None:
        """Stop what nobody needs now, noting it first."""
        # The programs of a desktop that runs, parked too, need their services:
        # without the sound, what plays in them breaks and never goes on.
        runs = self.sh("systemctl", "is-active", "--quiet", DESKTOP)[0] == 0
        for scope, units in HOLD.items():
            if runs and scope == "user":
                units = [unit for unit in units if unit.endswith(".timer")]
            # One word for each unit, in the same order.
            states = self.sh(*CTL[scope], "is-active", *units)[1].split()
            up = [
                unit
                for unit, state in zip(units, states, strict=False)
                if state in ("active", "activating")
            ]
            if up:
                known = [*self.notes().get(scope, []), *up]
                self.note(**{scope: [unit for unit in units if unit in known]})
                log(f"stopping: {' '.join(up)}")
                self.sh(*CTL[scope], "stop", *up, seconds=60)

    def disks(self) -> None:
        """Tell when the disk is nearly full or reports that it fails."""
        disk = shutil.disk_usage("/")
        if disk.used >= DISK_FULL * (disk.used + disk.free):
            free = f"{disk.free / 1e9:.0f} GB are free."
            self.alert("disk-full", "Away mode: the disk is nearly full", free)
        if time.monotonic() >= self.next_smart:
            self.next_smart = time.monotonic() + 3600
            code, _ = self.sh("smartctl", "-H", "/dev/nvme0")
            if code > 0 and code & 8:  # bit 3: the disk says it is failing
                self.alert(
                    "disk-bad",
                    "Away mode: the SSD reports that it fails",
                    "Backups first when you are back.",
                )

    def report(self) -> None:
        """The hello after the start, and the two daily messages."""
        clock = datetime.now()
        slots = [clock.replace(hour=h, minute=0, second=0) for h in REPORT_HOURS]
        due = any(self.last_report < slot <= clock for slot in slots)
        self.last_report = clock
        if not self.greeted and time.monotonic() - self.entered >= HELLO_S:
            self.greeted = True
            window = AWAY_CONF.read_text().strip()
            uptime = float(Path("/proc/uptime").read_text().split()[0])
            if self.notes().get("told") != window:
                self.note(told=window)
                title = f"Away mode is on until {window[-16:].replace('T', ' ')}"
            elif uptime < 600:
                title = "The PC restarted by itself, away mode is on again"
            else:
                title = "Away mode's guard restarted, and works again"
            self.outbox.put(title, self.summary(), "state")
        elif due:
            fine = "The PC is fine"
            if self.since or self.heat.level:
                fine = "The PC needs a look"
            self.outbox.put(fine, self.summary(), "state")

    # --- the window ---

    def tick(self) -> None:
        """One round inside the window."""
        if self.entered is None:
            self.entered = time.monotonic()
            self.greeted, self.last_report = False, datetime.now()
            log("away: the guard starts")
        why = self.part(self.danger)
        if why:
            self.power_off(why)
        if not self.knobs.state.exists():
            self.part(self.knobs.enter)
        self.part(self.knobs.step)
        if time.monotonic() >= self.next_minute:
            self.next_minute = time.monotonic() + 60
            chores = [self.disks, self.report]
            if self.heat.level < PAUSE:  # in a pause the user's systemd may hang
                chores = [self.darken, self.hold_units, *chores]
            for chore in chores:
                self.part(chore)

    def leave(self) -> None:
        """Give everything back. Also after a crash or a reboot past the end."""
        log("away mode ends")
        self.part(self.heat.release)
        self.part(self.knobs.release)
        notes = self.notes()
        for scope, ctl in CTL.items():
            if notes.get(scope):
                self.sh(*ctl, "start", "--no-block", *notes[scope])
        self.sh("systemd-run", "--collect", "--unit=away-unlock", UNLOCK)
        self.notes_file.unlink(missing_ok=True)
        self.entered, self.next_minute = None, 0.0
        self.since.clear()
        self.alerted.clear()
        self.sleep(45)  # so that the message tells what really came back
        self.outbox.put("Away mode ended", self.summary(), "state")
