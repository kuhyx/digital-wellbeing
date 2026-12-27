#!/usr/bin/env python3
"""Quiet hours: 22:30-06:00 the PC stays at sleep-noise level, and keeps working.

kuhy sleeps with his head 1.5 m from the case while todoImplementer and Claude
sessions work. So the fan speed is the fixed limit and the CPU clock gives way:

* every fan header is held at one constant duty, at most ``MAX_RPM`` on the
  header that reports a speed. Constant on purpose: a steady sound disturbs
  sleep less than one that rises and falls with the load.
* heat is held by slowing the parts down, never by more fan: the CPU by its top
  clock, the graphics card by its power limit, the SSD by its temperature limit.
* the graphics card's fans (module gpu-fan) also turn at one constant speed.
  Left alone they start and stop all the time, up to 2000 rpm.
* 05:00-06:00 the desktop is back (night lockdown lifts at 05:00) but kuhy
  still sleeps, so each speaker is muted once, when it appears. The wake alarm
  unmutes only as it starts, so while it rings nothing is muted any more.

``MAX_RPM`` is a calculation, not a measurement. WHO asks for 30 dB(A) or less
in a bedroom at night. Pessimistic start: 40 dB(A) at 1 m for one fan at 1800
rpm, 55*log10(rpm ratio), four such fans (+6 dB), 1.5 m instead of 1 m (-2 dB).
That gives about 25 dB(A) at 800 rpm (the CPU's fan and the graphics card's).

The service always runs and reads the clock itself, so a reboot at 03:00 comes
back quiet. Leaving the window, a stop or a crash hands the fans back to the
BIOS curve (``release``, also run by the unit's ExecStopPost).
"""

from __future__ import annotations

import fcntl
import json
import pwd
import struct
import subprocess
import sys
import time
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

START, END, DESKTOP_BACK = 22 * 60 + 30, 6 * 60, 5 * 60
MAX_RPM = 800
START_DUTY, MIN_DUTY, DUTY_STEP = 84, 40, 4
TARGET_C = 60.0  # the clock returns 5 C below it
# RTX 3090: 841 rpm. The lowest steady duty is 120; at 116 the fans hunt
# between a stop and 1500 rpm. At full load that speed keeps 100 W (the lowest
# limit it takes; normal is 350) at 62 C. Without the limit it passes 86 C.
GPU_DUTY, GPU_POWER_UW, GPU_GIVE_UP_C = 124, 100_000_000, 80.0
# The SSD slows itself down a little from the first and a lot from the second:
# it reached 91 C at full fan speed; its critical limit is 94. Day and night,
# and not taken back by ``release``; the SSD forgets them at power-off.
SSD_LIMITS_C = 65, 70
NVME_HOT_C = 75.0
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
AWAY_CONF = Path("/etc/away-mode.conf")  # "START END", local time
AWAY_STATE = Path("/run/away-mode.json")  # there while away mode has the fans


def away(conf: Path = AWAY_CONF) -> bool:
    """Whether nobody is home: away mode then has the fans, at full speed."""
    try:
        start, end = map(datetime.fromisoformat, conf.read_text().split())
    except (OSError, ValueError):
        return False
    return start <= datetime.now() < end


def in_window(minute: int, start: int = START, end: int = END) -> bool:
    """Whether ``minute`` of the day lies in a window that may cross midnight."""
    if start <= end:
        return start <= minute < end
    return minute >= start or minute < end


def next_khz(khz: int, cpu_c: float, nvme_c: float, target: float = TARGET_C) -> int:
    """The next top clock: down when hot, back up only when clearly cool."""
    if cpu_c > target or nvme_c >= NVME_HOT_C:
        steps = 3 if cpu_c > target + 5 else 1
        return max(MIN_KHZ, khz - steps * STEP_KHZ)
    if cpu_c < target - 5:
        return min(NIGHT_KHZ, khz + STEP_KHZ)
    return khz


def next_duty(duty: int, rpm: int) -> int:
    """Lower the duty while the fan is above the limit; never raise it."""
    return max(MIN_DUTY, duty - DUTY_STEP) if rpm > MAX_RPM else duty


def ssd_limits(first_c: int, second_c: int, device: str = "/dev/nvme0") -> None:
    """Set the SSD's own temperature limits (NVMe feature 0x10)."""
    kelvin = (first_c + 273) << 16 | (second_c + 273)
    # struct nvme_admin_cmd: Set Features, no data.
    cmd = bytearray(struct.pack("<B39x8I", 0x09, 0x10, kelvin, 0, 0, 0, 0, 0, 0))
    try:
        with Path(device).open("rb") as ssd:
            status = fcntl.ioctl(ssd, 0xC0484E41, cmd)
    except OSError as err:
        status = err
    if status:
        log(f"SSD took no temperature limits: {status}")


def log(text: str) -> None:
    """One journal line."""
    print(text, flush=True)


@dataclass
class QuietHours:
    """The machine's knobs, below ``sys_root`` so the tests use a fake tree."""

    sys_root: Path = Path("/sys")
    state: Path = Path("/run/quiet-hours.json")
    start_duty: int = START_DUTY
    gpu_duty: int = GPU_DUTY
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

    def gpu(self) -> Path | None:
        """The graphics card's hwmon folder; None when it does not answer."""
        try:
            card = self.hwmon("gpufan")
            (card / "pwm1_enable").read_text()
        except OSError:
            return None
        return card

    def hold_gpu(self) -> None:
        """Keep the card's fans constant and its power limit low."""
        card = self.gpu()
        if not card:
            return
        mode, power = card / "pwm1_enable", card / "power1_max"
        if str(mode) not in self.saved:  # it may answer only after ``enter``
            self._load()
            self.saved.setdefault(str(power), power.read_text().strip())
            self.saved[str(mode)] = "2"  # automatic
            self._save()
        # Written only when lost (suspend): each write makes the fans hunt.
        if mode.read_text().strip() == "1":
            return
        try:
            power.write_text(str(GPU_POWER_UW))
            for fan in ("pwm1", "pwm2"):
                (card / fan).write_text(str(self.gpu_duty))
        except OSError as err:  # the other fans must stay quiet
            log(f"graphics card's fans not held: {err}")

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
        self.duty, self.khz = self.start_duty, NIGHT_KHZ
        self.over, self.mute_done = 0, False
        self.apply()
        log(f"fans held at duty {self.duty}/255")

    def apply(self) -> None:
        """Write duty and top clock. Repeated each tick: suspend resets them."""
        for header in self.headers():
            Path(f"{header}_enable").write_text("1")
            header.write_text(str(self.duty))
        for path in self.policies("scaling_max_freq"):
            path.write_text(str(self.khz))
        self.hold_gpu()

    def step(self) -> None:
        """One control tick."""
        cpu, nvme, rpm = self.temp("k10temp"), self.temp("nvme"), self.rpm()
        if cpu >= GIVE_UP_C:
            msg = f"CPU at {cpu:.0f} C with the clock cap on: cooling has failed"
            raise RuntimeError(msg)
        if self.gpu() and self.temp("gpufan") >= GPU_GIVE_UP_C:
            msg = f"graphics card over {GPU_GIVE_UP_C:.0f} C at its constant fan speed"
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
        text = f"{self.rpm()} rpm, CPU {cpu:.0f} C, SSD {nvme:.0f} C, top {top:.2f} GHz"
        card = self.gpu()
        if card:
            fans = " and ".join(
                (card / f"fan{i}_input").read_text().strip() for i in (1, 2)
            )
            memory = int((card / "temp3_input").read_text()) / 1000
            text += (
                f"; GPU {self.temp('gpufan'):.0f} C, memory {memory:.0f} C, {fans} rpm"
            )
        return text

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
            card = self.gpu()
            if card:
                (card / "pwm1_enable").write_text("2")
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
    active, last_log, last_ssd = False, 0.0, -600.0
    while True:
        now = time.localtime()
        minute = now.tm_hour * 60 + now.tm_min
        if time.monotonic() - last_ssd >= 600:  # again: suspend resets them
            ssd_limits(*SSD_LIMITS_C)
            last_ssd = time.monotonic()
        if in_window(minute) and not (away() or AWAY_STATE.exists()):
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
