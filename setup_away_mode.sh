#!/bin/bash
# Installs away mode: in a window you set, the PC runs with no desktop and no
# sound, all fans at full speed, and works less and less when it gets warm.
# What it does and why: lib/payloads/away-mode/away_mode.py.
#
# Usage:
#   sudo ./setup_away_mode.sh           # install or refresh (idempotent)
#   sudo away-mode on 2026-12-23T20:00 2026-12-27T12:00
#   away-mode status
#   sudo away-mode off                  # end it now
#   sudo away-mode stream 3             # desktop on for 3 hours, to stream from it

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly PAYLOADS="$SCRIPT_DIR/lib/payloads"
readonly PROGRAM_DIR="/usr/local/lib/away-mode"
readonly COMMAND="/usr/local/bin/away-mode"
readonly UNIT="/etc/systemd/system/away-mode.service"
readonly NO_UPDATES="/etc/systemd/system/auto-system-update.service.d/away-mode.conf"
readonly BANNER="# Managed by setup_away_mode.sh -- do not edit by hand."

[[ $EUID -eq 0 ]] || exec sudo -- "$SCRIPT_DIR/setup_away_mode.sh" "$@"

# Both take part: quiet hours leave the fans alone, and no trigger lifts the
# night lockdown.
"$SCRIPT_DIR/setup_quiet_hours.sh" setup
install -m 755 "$PAYLOADS/night-lockdown-unlock.sh" /usr/local/bin/night-lockdown-unlock.sh

install -Dm 755 -t "$PROGRAM_DIR" "$PAYLOADS/away-mode/away_mode.py"
install -m 644 -t "$PROGRAM_DIR" "$PAYLOADS"/away-mode/{guard,heat,phone_push}.py
ln -sfn /usr/local/bin/quiet-hours.py "$PROGRAM_DIR/quiet_hours.py"
ln -sfn "$PROGRAM_DIR/away_mode.py" "$COMMAND"

# An update can break things, and nobody is there to repair them.
mkdir -p "$(dirname "$NO_UPDATES")"
cat >"$NO_UPDATES" <<EOF
$BANNER
[Service]
ExecCondition=/bin/sh -c '! $COMMAND active'
EOF

cat >"$UNIT" <<EOF
$BANNER
[Unit]
Description=Away mode: no desktop, full fans, and a guard against heat
After=quiet-hours.service
StartLimitIntervalSec=0

[Service]
ExecStart=$COMMAND run
# Nothing stays paused without its guard. The fans do stay at full speed.
ExecStopPost=-$COMMAND resume
Restart=always
RestartSec=5
WatchdogSec=300
NotifyAccess=main
# The guard comes before all other work.
Nice=-10
OOMScoreAdjust=-900

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable --quiet away-mode.service
systemctl restart away-mode.service
sleep 5
systemctl is-active --quiet away-mode.service || {
	journalctl -u away-mode.service -n 20 --no-pager >&2
	exit 1
}
"$COMMAND" status
