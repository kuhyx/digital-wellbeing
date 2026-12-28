#!/bin/bash
# Away mode against a fake /sys and fake commands: full fans, the desktop kept
# off, and everything given back at the end. Heat: test_away_heat.sh.
# Then the morning unlock, which must do nothing while away mode is on.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$REPO_DIR/lib/payloads/away-mode:$REPO_DIR/tests/lib" \
	python3 - "$TMP_DIR" <<'PY'
import http.server
import json
import sys
import tempfile
import threading
import time
from datetime import datetime, timedelta
from pathlib import Path

import away_mode
import guard
import phone_push
import quiet_hours
from fake_pc import Pc, conf, put, val


def fails(work, kind=BaseException):
    try:
        work()
    except kind:
        return True
    return False


# A PC up for hours: a fresh CI runner, up for a minute, read as a reboot.
read_text = Path.read_text
Path.read_text = lambda self, *a, **k: "9000.0 1.0" if str(self) == "/proc/uptime" else read_text(self, *a, **k)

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

# Warm, but the cooling works: only a lower clock.
put(pc.hw / "hwmon1/temp1_input", 76000)
pc.run(600)
assert val(pc.cpu0 / "scaling_max_freq") == "1500000" and pc.called("poweroff") == 0
put(pc.hw / "hwmon1/temp1_input", 50000)

# What the guard sees is shared with the phone app, in one step.
away_mode.SHARED = Path(pc.hw.parent / "shared/status.json")
again.heat.level = 1
away_mode.share(again)
shared = json.loads(away_mode.SHARED.read_text())
assert shared["readings"] == again.readings() and shared["readings"]["CPU"] == 50
assert shared["limits"] == guard.LIMITS_C and shared["ease"]["CPU"] < shared["crawl"]["CPU"]
assert shared["level"] == 1 and shared["on"] is True, shared
assert shared["window"] == f"{stamp(-1)} {stamp(1)}" and time.time() - shared["at"] < 60
assert [file.name for file in away_mode.SHARED.parent.iterdir()] == ["status.json"]
again.heat.level = 0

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

# --- no reading, or a graphics card fan stands still: told once, stays on ---
for file, value, title in [
    ("hwmon1/temp1_input", "x", "Heat guard: no reading from: CPU"),
    ("hwmon3/fan2_input", 0, "Heat guard: a graphics card fan stands still"),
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

# --- the message itself: a login, then one write that app-store understands ---
seen = []


class Google(http.server.BaseHTTPRequestHandler):
    def answer(self):
        sent = self.rfile.read(int(self.headers["Content-Length"])).decode()
        seen.append((self.command, self.path, sent))
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b'{"id_token": "T"}')

    do_POST = do_PUT = answer

    def log_message(self, *_):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Google)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_port}"
folder = Path(tempfile.mkdtemp(dir=sys.argv[1]))
phone_push.DATABASE_FILE, phone_push.LOGIN_FILE = folder / "database", folder / "login"
phone_push.TOKEN_URL = f"{url}/token"
phone_push.DATABASE_FILE.write_text(json.dumps({"apiKey": "K", "databaseUrl": f"{url}/"}))
phone_push.LOGIN_FILE.write_text(json.dumps({"refresh_token": "R"}))
phone_push.push("Hot", "CPU 95", "too-hot: CPU")
(_, login, form), (method, path, sent) = seen
assert (login, form) == ("/token?key=K", "grant_type=refresh_token&refresh_token=R")
assert (method, path) == ("PUT", "/wake/v1/com-kuhy-app_store-note-too_hot_CPU.json?auth=T")
event = json.loads(sent)
assert event["data"] == {"title": "Hot", "body": "CPU 95"} and event["id"] == str(event["at"])
assert abs(event["at"] / 1000 - time.time()) < 60
print("away mode: all checks passed")
PY

# The unlock script ends at once while away mode is on, and says nothing.
out="$(AWAY_MODE=/bin/true DRY_RUN=1 bash "$REPO_DIR/lib/payloads/night-lockdown-unlock.sh" 2>&1)"
[[ -z $out ]] || {
	printf 'FAIL: the unlock ran in away mode: %s\n' "$out" >&2
	exit 1
}
echo "away mode: the unlock waits"
