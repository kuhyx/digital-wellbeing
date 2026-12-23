#!/bin/bash
# Away mode against a fake PC that gets warm: less and less work the hotter it
# gets, a switch-off only when no work at all did not help, and all of it undone
# when it is cool.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO_DIR/lib/payloads/away-mode:$REPO_DIR/tests/lib" \
	python3 - "$TMP_DIR" <<'PY'
import shutil
from datetime import datetime, timedelta

import heat
from fake_pc import Pc, conf, put, val

now = datetime.now()
conf.write_text(" ".join(
    f"{now + timedelta(hours=h):%Y-%m-%dT%H:%M}" for h in (-1, 1)
))

# --- warm: every part slows the clock, long before its limit ---
for index, file, warm in [
    (1, "temp1_input", 71000), (3, "temp1_input", 71000), (3, "temp3_input", 85000),
    (0, "temp1_input", 73000), (5, "temp1_input", 61000), (2, "temp1_input", 61000),
]:
    pc = Pc(f"warm-{index}-{file}")
    put(pc.hw / f"hwmon{index}" / file, warm)
    pc.run(3600)
    assert val(pc.cpu0 / "scaling_max_freq") == "1500000", (index, file)
    assert pc.work() == "normal" and pc.called("poweroff") == 0
    assert len(pc.away.outbox.sent) == 1  # only the hello

# --- hot: every sensor. First slow, then paused, off only when that fails ---
for index, file, bad, name in [
    (1, "temp1_input", 88000, "CPU"), (3, "temp1_input", 86000, "graphics card"),
    (3, "temp3_input", 101000, "graphics memory"), (0, "temp1_input", 91000, "SSD"),
    (5, "temp1_input", 81000, "memory"), (2, "temp1_input", 76000, "mainboard"),
]:
    pc = Pc(f"hot-{name}")
    sensor = pc.hw / f"hwmon{index}" / file
    good = val(sensor)
    pc.run(30)
    for _ in range(3):  # a peak of a few seconds changes nothing
        put(sensor, bad)
        pc.run(9)
        put(sensor, good)
        pc.run(9)
        assert pc.work() == "normal", name
    put(sensor, bad)
    pc.run(12)
    assert pc.work() == "slow", name
    pc.run(21)
    assert pc.work() == "paused", name
    pc.run(540)
    assert pc.work() == "paused" and pc.called("poweroff") == 0, name
    assert pc.away.summary().startswith("All work is paused. ")
    # That helped: one step at a time, and the clock starts low.
    put(sensor, good)
    pc.run(180)
    assert pc.work() == "paused", name
    pc.run(6)
    assert pc.work() == "slow", name
    pc.run(183)
    assert pc.work() == "normal", name
    assert int(val(pc.cpu0 / "scaling_max_freq")) < 2000000, name
    pc.run(120)
    assert val(pc.cpu0 / "scaling_max_freq") == "4200000", name
    told = [(t, tag) for t, _, tag in pc.away.outbox.sent if tag == "heat"]
    assert told == [("The PC works very slowly now", "heat"),
                    ("All work on the PC is paused", "heat"),
                    ("The PC is cool again", "heat")], told
    # That did not help. The phone first, then no switch-on by the wake alarm.
    put(sensor, bad)
    pc.run(627)
    assert pc.called("poweroff") == 0, name
    pc.run(9)
    last = [c for c in pc.calls if "poweroff" in c or "rtcwake" in c]
    assert last[:3] == ["rtcwake -m disable", "systemctl poweroff -i",
                        "systemctl poweroff --force --force"], (name, last)
    title, body, _ = [m for m in pc.away.outbox.sent if m[0] != "flush"][-1]
    assert title == "The PC switched itself off" and name in body, body
    assert ("flush", 20, "") in pc.away.outbox.sent

# Under the limit, but one slow core is still too much: paused, never off.
pc = Pc("no-help")
cpu = pc.hw / "hwmon1/temp1_input"
put(cpu, 82000)
pc.run(150)
assert pc.work() == "slow"
pc.run(60)
assert pc.work() == "paused"
pc.run(7200)
assert pc.work() == "paused" and pc.called("poweroff") == 0

# The guard dies: its unit's stop command lets all go on; the next one pauses it.
pc.start().heat.release()
assert pc.work() == "normal"
pc.away = pc.start()
put(cpu, 88000)
pc.run(33)
assert pc.work() == "paused"
pc.away.leave()  # the end of the window
assert pc.work() == "normal"
# Even without that command, the next guard finds what the last one paused.
pc.pause_all()
pc.away = pc.start()
put(cpu, 50000)
pc.run(3)
assert pc.work() == "normal"

# Hot again and again: the phone hears it once in 6 hours, but each end of it.
pc = Pc("again")
cpu = pc.hw / "hwmon1/temp1_input"
for _ in range(5):
    put(cpu, 81000)
    pc.run(30)
    assert pc.work() == "slow"
    put(cpu, 50000)
    pc.run(200)
    assert pc.work() == "normal"
told = [title for title, _, tag in pc.away.outbox.sent if tag == "heat"]
assert told == ["The PC works very slowly now", "The PC is cool again"], told

# The CPU fan stands still: slow for as long as it does, the heat decides more.
pc = Pc("fan")
fan = pc.hw / "hwmon2/fan2_input"
put(fan, 0)
pc.run(27)
assert pc.work() == "normal"
pc.run(3600)
assert pc.work() == "slow" and pc.called("poweroff") == 0
assert any("CPU fan 0 rpm" in body for _, body, _ in pc.away.outbox.sent)
put(fan, 1900)
pc.run(186)
assert pc.work() == "normal"

# Limits that somebody else set stay, and a group that is not there is no error.
pc = Pc("others")
put(pc.groups / "system.slice/cpu.max", "200000 100000")
shutil.rmtree(pc.groups / heat.JOBS[0])
pc.run(60)
assert val(pc.groups / "system.slice/cpu.max") == "200000 100000"
put(pc.hw / "hwmon1/temp1_input", 88000)
pc.run(60)
assert not (pc.groups / heat.JOBS[0]).exists()
# A program that starts in the pause is paused with the next look.
# One without programs is not: its next start would hang the user's systemd.
for unit, programs in (("new.service", 1), ("empty.service", 0)):
    put(pc.groups / heat.JOBS[1] / unit / "cgroup.freeze", 0)
    put(pc.groups / heat.JOBS[1] / unit / "cgroup.events", f"populated {programs}")
pc.calls.clear()
pc.run(120)
assert not pc.called("--user"), pc.calls
assert val(pc.groups / heat.JOBS[1] / "empty.service/cgroup.freeze") == "0"
for unit in ("a.service", "new.service"):
    assert val(pc.groups / heat.JOBS[1] / unit / "cgroup.freeze") == "1"
print("away mode, heat: all checks passed")
PY
