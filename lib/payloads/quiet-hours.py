#!/usr/bin/env python3
"""Quiet hours: 22:30-06:00 the PC stays at sleep-noise level, and keeps working.

kuhy sleeps with his head 1.5 m from the case while todoImplementer and Claude
sessions work. So the fan speed is the fixed limit and the CPU clock gives way:

* every fan header is held at one constant duty, at most ``MAX_RPM`` on the
  header that reports a speed. Constant on purpose: a steady sound disturbs
  sleep less than one that rises and falls with the load.
* heat is held by lowering the CPU's top clock, never by more fan.
* 05:00-06:00 the desktop is back (night lockdown lifts at 05:00) but kuhy
  still sleeps, so each speaker is muted once, when it appears. The wake alarm
  unmutes only as it starts, so while it rings nothing is muted any more.

``MAX_RPM`` is a calculation, not a measurement. WHO asks for 30 dB(A) or less
in a bedroom at night. Pessimistic start: 40 dB(A) at 1 m for one fan at 1800
rpm, 55*log10(rpm ratio), four such fans (+6 dB), 1.5 m instead of 1 m (-2 dB).
That gives about 25 dB(A) at 800 rpm.

The service always runs and reads the clock itself, so a reboot at 03:00 comes
back quiet. Leaving the window, a stop or a crash hands the fans back to the
BIOS curve (``release``, also run by the unit's ExecStopPost).
"""

from __future__ import annotations

import json
import pwd
import subprocess
import sys
import time
from dataclasses import dataclass, field
from pathlib import Path

START, END, DESKTOP_BACK = 22 * 60 + 30, 6 * 60, 5 * 60
MAX_RPM = 800
START_DUTY, MIN_DUTY, DUTY_STEP = 84, 40, 4
TARGET_C, COOL_C = 78.0, 72.0
# The SSD reached 91 C at full fan speed before this existed; critical is 94.
NVME_HOT_C = 91.0
# Past this the cooling has failed: the CPU limits itself at 89.
GIVE_UP_C = 95.0
MIN_KHZ, NIGHT_KHZ, STEP_KHZ = 1_500_000, 4_200_000, 150_000
TICK_S, IDLE_S = 3, 15
# A fan needs seconds to spin down to a new duty: only a lasting excess counts.
OVER_TICKS = 5
USER = "kuhy"
# The wake alarm's players, on PipeWire or straight on ALSA.
RING = r"^([^ ]*/)?(pw-play|aplay) .*/wake[-_]alarm/ring(_loop)?\.wav$"
AUTO = "5"  # nct6775 "Smart Fan IV": the BIOS curve


def in_window(minute: int, start: int = START, end: int = END) -> bool:
    """Whether ``minute`` of the day lies in a window that may cross midnight."""
    if start <= end:
        return start <= minute < end
    return minute >= start or minute < end


def next_khz(khz: int, cpu_c: float, nvme_c: float) -> int:
    """The next top clock: down when hot, back up only when clearly cool."""
    if cpu_c > TARGET_C or nvme_c >= NVME_HOT_C:
        steps = 3 if cpu_c > TARGET_C + 5 else 1
        return max(MIN_KHZ, khz - steps * STEP_KHZ)
    if cpu_c < COOL_C:
        return min(NIGHT_KHZ, khz + STEP_KHZ)
    return khz


def next_duty(duty: int, rpm: int) -> int:
    """Lower the duty while the fan is above the limit; never raise it."""
    return max(MIN_DUTY, duty - DUTY_STEP) if rpm > MAX_RPM else duty


def log(text: str) -> None:
    """One journal line."""
    print(text, flush=True)


@dataclass
class QuietHours:
    """The machine's knobs, below ``sys_root`` so the tests use a fake tree."""

    sys_root: Path = Path("/sys")
    state: Path = Path("/run/quiet-hours.json")
    duty: int = START_DUTY
    khz: int = NIGHT_KHZ
    over: int = 0
    saved: dict[str, str] = field(default_factory=dict)
    muted: list[str] = field(default_factory=list)
    mute_done: bool = False

    def hwmon(self, name: str) -> Path:
        """The hwmon folder of a driver; the numbers change between boots."""
        for path in sorted(self.sys_root.glob("class/hwmon/hwmon*")):
            if (path / "name").read_text().strip().startswith(name):
                return path
        msg = f"no hwmon '{name}'"
        raise FileNotFoundError(msg)

    def temp(self, name: str) -> float:
        """First temperature of a driver, in C."""
        return int((self.hwmon(name) / "temp1_input").read_text()) / 1000

    def headers(self) -> list[Path]:
        """Every fan header that can be set."""
        return sorted(self.hwmon("nct6").glob("pwm[0-9]"))

    def policies(self, name: str) -> list[Path]:
        """One cpufreq file for each core."""
        return sorted(
            self.sys_root.glob(f"devices/system/cpu/cpu[0-9]*/cpufreq/{name}")
        )

    def rpm(self) -> int:
        """The fastest fan that reports a speed."""
        fans = self.hwmon("nct6").glob("fan*_input")
        return max((int(f.read_text()) for f in fans), default=0)

    def _save(self) -> None:
        """Note the values to give back, on disk so a crash cannot lose them."""
        self.state.write_text(json.dumps({"saved": self.saved, "muted": self.muted}))

    def _load(self) -> None:
        if self.state.exists():
            data = json.loads(self.state.read_text())
            self.saved, self.muted = data["saved"], data["muted"] or []

    def enter(self) -> None:
        """Take the fans and the clock, noting what they were."""
        self._load()
        touched = [Path(f"{h}_enable") for h in self.headers()]
        touched += self.policies("scaling_min_freq") + self.policies("scaling_max_freq")
        for path in touched:
            self.saved.setdefault(str(path), path.read_text().strip())
        self._save()
        for path in self.policies("scaling_min_freq"):
            path.write_text(str(MIN_KHZ))
        self.duty, self.khz = START_DUTY, NIGHT_KHZ
        self.over, self.mute_done = 0, False
        self.apply()
        log(f"quiet: fans held at duty {self.duty}/255, limit {MAX_RPM} rpm")

    def apply(self) -> None:
        """Write duty and top clock. Repeated each tick: suspend resets them."""
        for header in self.headers():
            Path(f"{header}_enable").write_text("1")
            header.write_text(str(self.duty))
        for path in self.policies("scaling_max_freq"):
            path.write_text(str(self.khz))

    def step(self) -> None:
        """One control tick."""
        cpu, nvme, rpm = self.temp("k10temp"), self.temp("nvme"), self.rpm()
        if cpu >= GIVE_UP_C:
            msg = f"CPU at {cpu:.0f} C with the clock cap on: cooling has failed"
            raise RuntimeError(msg)
        self.over = self.over + 1 if rpm > MAX_RPM else 0
        duty = self.duty
        if self.over >= OVER_TICKS:
            self.over, duty = 0, next_duty(duty, rpm)
        if duty != self.duty:
            log(f"fan at {rpm} rpm, over {MAX_RPM}: duty {self.duty} -> {duty}")
        self.duty, self.khz = duty, next_khz(self.khz, cpu, nvme)
        self.apply()

    def status(self) -> str:
        """One line of readings."""
        cpu, nvme = self.temp("k10temp"), self.temp("nvme")
        top = int(self.policies("scaling_max_freq")[0].read_text()) / 1e6
        return f"{self.rpm()} rpm, CPU {cpu:.0f} C, SSD {nvme:.0f} C, top {top:.2f} GHz"

    def pactl(self, *args: str) -> str | None:
        """Run ``pactl`` in kuhy's session; None when it did not work."""
        kuhy = pwd.getpwnam(USER)
        try:
            done = subprocess.run(
                ["pactl", *args],
                check=False,
                capture_output=True,
                text=True,
                timeout=10,
                user=kuhy.pw_uid,
                group=kuhy.pw_gid,
                extra_groups=[],
                env={"XDG_RUNTIME_DIR": f"/run/user/{kuhy.pw_uid}"},
            )
        except (OSError, subprocess.SubprocessError):
            return None
        return done.stdout.strip() if done.returncode == 0 else None

    def ringing(self) -> bool:
        """Whether the wake alarm sounds on this PC now."""
        cmd = ["pgrep", "-f", RING]
        return subprocess.run(cmd, check=False, capture_output=True).returncode == 0

    def unmute(self) -> None:
        """Unmute what was muted; a speaker that did not answer stays noted."""
        self.muted = [
            sink
            for sink in self.muted
            if self.pactl("set-sink-mute", sink, "0") is None
        ]
        self._save()

    def mute_tail(self, minute: int) -> None:
        """Mute the speakers when the desktop is back but kuhy still sleeps."""
        if self.mute_done or not in_window(minute, DESKTOP_BACK, END):
            return
        if self.ringing():  # the night is over
            self.unmute()
            self.mute_done = not self.muted
            log("wake alarm rings: speakers left alone")
            return
        # One minute late: the unlock and the login set the volume at 05:00.
        if minute == DESKTOP_BACK:
            return
        sink = self.pactl("get-default-sink")
        # auto_null is PipeWire's stand-in until the desktop's sound is up.
        if not sink or sink == "auto_null" or sink in self.muted:
            return
        if self.pactl("set-sink-mute", sink, "1") is not None:
            self.muted.append(sink)
            self._save()
            log(f"muted until 06:00: {sink}")

    def release(self) -> None:
        """Give everything back: BIOS fan curve, clocks, sound."""
        self._load()
        # Highest clock first: a minimum above the maximum is refused.
        for path, value in sorted(self.saved.items(), key=lambda i: "min_freq" in i[0]):
            try:
                Path(path).write_text(value)
            except OSError as err:
                log(f"could not restore {path}: {err}")
        if not self.saved:  # state lost: the BIOS curve is still the safe place
            for header in self.headers():
                if Path(f"{header}_enable").read_text().strip() == "1":
                    Path(f"{header}_enable").write_text(AUTO)
        self.saved = {}
        self.unmute()
        # Kept while a speaker is away: the day loop tries again until it is back.
        if not self.muted:
            self.state.unlink(missing_ok=True)


def main(argv: list[str]) -> int:
    """``run`` (the service), ``release`` or ``status``."""
    quiet = QuietHours()
    if argv[1:] == ["status"]:
        print(quiet.status())
        return 0
    if argv[1:] == ["release"]:
        quiet.release()
        return 0
    active, last_log = False, 0.0
    while True:
        now = time.localtime()
        minute = now.tm_hour * 60 + now.tm_min
        if in_window(minute):
            if not active:
                quiet.enter()
                active = True
            quiet.step()
            quiet.mute_tail(minute)
            if time.monotonic() - last_log > 600:
                log(quiet.status())
                last_log = time.monotonic()
        elif active or quiet.state.exists():
            quiet.release()
            if active:
                log("day: fans back on the BIOS curve")
            active = False
        time.sleep(TICK_S if active else IDLE_S)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
