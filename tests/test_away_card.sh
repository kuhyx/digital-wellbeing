#!/bin/bash
# A graphics card whose driver hangs for minutes (fans.py), against a fake PC:
# the guard watches the other parts, and gives the card back when it answers.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO_DIR/lib/payloads/away-mode:$REPO_DIR/tests/lib" \
	python3 - "$TMP_DIR" <<'PY'
import json
import threading
import time
from pathlib import Path

import fans
import guard
from fake_pc import Clock, Pc, put, val

fans.CARD_S = 0.1
answers = threading.Event()
answers.set()
read_text, write_text = Path.read_text, Path.write_text


def slow(work):
    """The kernel's way: a call to the card returns only when the card answers."""

    def call(self, *args, **kwargs):
        if self.parent.name == "hwmon3" and self.name != "name":
            assert answers.wait(20)
        return work(self, *args, **kwargs)

    return call


Path.read_text, Path.write_text = slow(read_text), slow(write_text)


def rounds(pc, seconds, *, heat=True):
    start = time.monotonic()
    for _ in range(seconds // guard.TICK_S):
        pc.away.tick(gone=False, heat=heat)
        Clock.now += guard.TICK_S
    assert time.monotonic() - start < 5, "the guard waited for the card"


def card_answers():
    answers.set()
    for call in list(fans._calls):
        call.join(10)
        assert not call.is_alive()


def failed(work):
    try:
        work()
    except ZeroDivisionError:
        return True
    return False


assert fans.on_card(lambda: 7) == 7 and failed(lambda: fans.on_card(lambda: 1 / 0))

# --- it hangs from the start: the fans and the other parts are guarded ---
pc = Pc("start")
fan, mode = pc.hw / "hwmon2/pwm1", pc.hw / "hwmon3/pwm1_enable"
answers.clear()
rounds(pc, 60)
seen = pc.away.readings()
assert seen["CPU"] == 57 and seen["CPU fan"] == 1900 and seen["SSD"] == 60
assert [k for k, v in seen.items() if v is None] == [
    "graphics card", "graphics memory", "graphics card fan"
]
assert val(fan) == "255" and pc.work() == "normal"
assert sorted(pc.away.outbox.titles()) == [
    f"Heat guard: no reading from: {part}"
    for part in ("graphics card", "graphics card fan", "graphics memory")
], pc.away.outbox.titles()
put(pc.hw / "hwmon1/temp1_input", 81000)
rounds(pc, 30)
assert pc.work() == "slow", "a hot CPU counts while the card hangs"
put(pc.hw / "hwmon1/temp1_input", 57000)

# It answers: held like the other fans, and what it was is noted.
card_answers()
rounds(pc, 6)
assert pc.away.readings()["graphics card"] == 55
assert val(pc.hw / "hwmon3/pwm1") == val(pc.hw / "hwmon3/pwm2") == "200"
saved = json.loads(pc.away.knobs.state.read_text())["saved"]
assert saved[str(mode)] == "2" and saved[f"{fan}_enable"] == "5"
assert saved[str(pc.hw / "hwmon3/power1_max")] == "350000000"
put(mode, 1)  # as the real card says now

# --- a restarted guard whose card lost it all keeps the notes of the others ---
pc.away = pc.start()
put(mode, 2)
rounds(pc, 3)
assert json.loads(pc.away.knobs.state.read_text())["saved"] == saved
put(mode, 1)

# --- switched off while it hangs: the CPU's fans at once, the card later ---
answers.clear()
rounds(pc, 9, heat=False)
assert val(Path(f"{fan}_enable")) == "5" and pc.away.knobs.state.exists()
# On again before the end: nothing is taken, or the guard's values were noted.
rounds(pc, 9)
assert val(Path(f"{fan}_enable")) == "5" and pc.away.knobs.leaving
card_answers()
assert val(mode) == "2" and val(pc.hw / "hwmon3/power1_max") == "350000000"
assert val(pc.cpu0 / "scaling_max_freq") == "5663303"
assert not pc.away.knobs.state.exists() and not pc.away.knobs.leaving
rounds(pc, 3)
assert val(Path(f"{fan}_enable")) == "1" and val(fan) == "255"
assert json.loads(pc.away.knobs.state.read_text())["saved"] == saved
rounds(pc, 3, heat=False)
assert val(Path(f"{fan}_enable")) == "5" and not pc.away.knobs.state.exists()
print("away mode, a card that hangs: all checks passed")
PY
