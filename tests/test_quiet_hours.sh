#!/bin/bash
# quiet-hours.py against a fake /sys: the fan limit holds however hot it gets,
# heat lowers the clock, and every way out restores what was there.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 python3 - "$REPO_DIR/lib/payloads/quiet-hours.py" "$TMP_DIR" <<'PY'
import importlib.util
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location("quiet_hours", sys.argv[1])
q = importlib.util.module_from_spec(spec)
sys.modules["quiet_hours"] = q
spec.loader.exec_module(q)
tmp = Path(sys.argv[2])


def put(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(f"{value}\n")


def machine(name):
    root = tmp / name
    hw = root / "class/hwmon"
    for i, (driver, temp) in enumerate(
        [("nvme", 60000), ("k10temp", 57000), ("nct6799", 40000), ("gpufan", 60000)]
    ):
        put(hw / f"hwmon{i}/name", driver)
        put(hw / f"hwmon{i}/temp1_input", temp)
    for n in (1, 2):
        put(hw / f"hwmon2/pwm{n}", 245)
        put(hw / f"hwmon2/pwm{n}_enable", 5)
    put(hw / "hwmon2/fan1_input", 0)
    put(hw / "hwmon2/fan2_input", 780)
    for name_, value in {
        "pwm1": 0, "pwm2": 0, "pwm1_enable": 2, "power1_max": 350000000,
        "fan1_input": 841, "fan2_input": 842, "temp3_input": 72000,
    }.items():
        put(hw / "hwmon3" / name_, value)
    for c in (0, 1):
        put(root / f"devices/system/cpu/cpu{c}/cpufreq/scaling_min_freq", 3002233)
        put(root / f"devices/system/cpu/cpu{c}/cpufreq/scaling_max_freq", 5663303)
    return q.QuietHours(sys_root=root, state=tmp / f"{name}.json"), hw


def val(path):
    return path.read_text().strip()


# The window: both edges, midnight, day.
want = {22 * 60 + 29: 0, 22 * 60 + 30: 1, 0: 1, 5 * 60 + 59: 1, 6 * 60: 0, 720: 0}
assert {m: int(q.in_window(m)) for m in want} == want

# Hot for an hour: the clock falls to its floor, the fan duty never rises.
pc, hw = machine("hot")
pc.enter()
assert val(hw / "hwmon2/pwm1_enable") == "1"
card = hw / "hwmon3"
assert val(card / "pwm1") == val(card / "pwm2") == str(q.GPU_DUTY)
assert val(card / "power1_max") == str(q.GPU_POWER_UW)
assert pc.status().endswith("GPU 60 C, memory 72 C, 841 and 842 rpm")
# The card takes no second write while it holds the speed, and one when it lost it.
put(card / "pwm1_enable", 1)
put(card / "pwm1", 7)
pc.step()
assert val(card / "pwm1") == "7"
put(card / "pwm1_enable", 2)
pc.step()
assert val(card / "pwm1") == str(q.GPU_DUTY)
put(card / "pwm1_enable", 1)
put(hw / "hwmon1/temp1_input", 88000)
for _ in range(1200):
    pc.step()
    assert int(val(hw / "hwmon2/pwm2")) <= q.START_DUTY
assert pc.khz == q.MIN_KHZ
# Cool again: the clock returns, not above the night limit.
put(hw / "hwmon1/temp1_input", 50000)
for _ in range(1200):
    pc.step()
assert pc.khz == q.NIGHT_KHZ

# A fan over the limit is slowed until it is under it.
# A short excess is only the spin-down from the BIOS speed.
put(hw / "hwmon2/fan2_input", 900)
for _ in range(q.OVER_TICKS - 1):
    pc.step()
assert pc.duty == q.START_DUTY
pc.step()
assert pc.duty < q.START_DUTY
# A hot SSD lowers the clock too.
put(hw / "hwmon0/temp1_input", 76000)
pc.step()
assert pc.khz < q.NIGHT_KHZ

# Broken cooling stops the service; release (ExecStopPost, a new process)
# restores the first values, also after a crash and a second enter.
put(hw / "hwmon1/temp1_input", 96000)
try:
    pc.step()
except RuntimeError:
    pass
else:
    raise AssertionError("95 C must stop the service")
put(hw / "hwmon1/temp1_input", 50000)
put(card / "temp1_input", 81000)
try:
    pc.step()
except RuntimeError:
    pass
else:
    raise AssertionError("a hot graphics card must stop the service")
q.QuietHours(sys_root=pc.sys_root, state=pc.state).enter()
q.QuietHours(sys_root=pc.sys_root, state=pc.state).release()
cpu0 = pc.sys_root / "devices/system/cpu/cpu0/cpufreq"
assert val(hw / "hwmon2/pwm1_enable") == val(hw / "hwmon2/pwm2_enable") == "5"
assert val(cpu0 / "scaling_max_freq") == "5663303"
assert val(cpu0 / "scaling_min_freq") == "3002233"
assert val(card / "pwm1_enable") == "2" and val(card / "power1_max") == "350000000"
assert not pc.state.exists()

# Without the module the rest works the same.
pc, hw = machine("no-card")
put(hw / "hwmon3/name", "other")
pc.enter()
pc.step()
pc.release()
assert "GPU" not in pc.status() and val(hw / "hwmon3/pwm1_enable") == "2"


# Sound: untouched at night. After 05:00 it waits for a real speaker, mutes each
# one once, and unmutes those same ones, again until they answer.
def sound(name):
    pc, _ = machine(name)
    pc.sink, pc.answer, pc.ring, pc.calls = "auto_null", "", False, []

    def pactl(verb, *args):
        if verb == "get-default-sink":
            return pc.sink
        pc.calls.append(args)
        return pc.answer

    pc.pactl, pc.ringing = pactl, lambda: pc.ring
    pc.enter()
    return pc


pc = sound("sound")
for minute in (23 * 60, 60, 5 * 60, 5 * 60 + 1):
    pc.mute_tail(minute)
assert pc.calls == []
for pc.sink in ("hdmi", "hdmi", "analog", "hdmi"):
    pc.mute_tail(5 * 60 + 2)
assert pc.calls == [("hdmi", "1"), ("analog", "1")]
pc.answer = None
pc.release()
assert pc.state.exists()
pc.answer, pc.calls[:] = "", []
pc.release()
assert pc.calls == [("hdmi", "0"), ("analog", "0")]
assert not pc.state.exists()

# The alarm rings from 05:00: nothing is muted, also after it stops.
pc = sound("ring-first")
pc.sink, pc.ring = "hdmi", True
pc.mute_tail(5 * 60)
pc.ring = False
pc.mute_tail(5 * 60 + 1)
assert pc.calls == []
# It rings after the mute: the speaker comes back at once and stays.
pc = sound("ring-later")
pc.sink = "hdmi"
pc.mute_tail(5 * 60 + 1)
pc.ring = True
pc.mute_tail(5 * 60 + 30)
pc.ring = False
pc.mute_tail(5 * 60 + 31)
assert pc.calls == [("hdmi", "1"), ("hdmi", "0")]
print("quiet hours: all checks passed")
PY
