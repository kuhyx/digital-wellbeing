#!/bin/bash
# Installs quiet hours: 22:30-06:00 the fans stay at sleep-noise level and the
# PC slows down instead. What it does and why: lib/payloads/quiet-hours.py.
#
# Usage:
#   sudo ./setup_quiet_hours.sh setup   # install or refresh (idempotent)
#   ./setup_quiet_hours.sh status       # current rpm, temperatures, clock
#   sudo ./setup_quiet_hours.sh off     # stop it and restore the BIOS curve

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly PROGRAM="/usr/local/bin/quiet-hours.py"
readonly GPU_FAN="/usr/local/lib/gpu-fan"
readonly UNIT="/etc/systemd/system/quiet-hours.service"
readonly MODULES="/etc/modules-load.d/quiet-hours.conf"
readonly BANNER="# Managed by setup_quiet_hours.sh -- do not edit by hand."

need_root() {
	[[ $EUID -eq 0 ]] || exec sudo -- "$SCRIPT_DIR/setup_quiet_hours.sh" "$@"
}

setup() {
	# The board's fan chip (NCT6799); without the driver the BIOS curve rules.
	printf '%s\nnct6775\n' "$BANNER" >"$MODULES"
	modprobe nct6775
	# The graphics card's fan driver is built on this PC, at the service's start.
	pacman -T pahole linux-headers >/dev/null || pacman -S --needed --noconfirm pahole linux-headers
	systemctl stop quiet-hours.service 2>/dev/null || true
	if [[ -d /sys/module/gpu_fan ]]; then rmmod gpu_fan; fi
	install -Dm 755 -t "$GPU_FAN" "$SCRIPT_DIR/lib/payloads/gpu-fan/load.sh"
	install -m 644 -t "$GPU_FAN" "$SCRIPT_DIR"/lib/payloads/gpu-fan/{gpu-fan.c,Makefile}
	install -m 755 "$SCRIPT_DIR/lib/payloads/quiet-hours.py" "$PROGRAM"
	cat >"$UNIT" <<EOF
$BANNER
[Unit]
Description=Quiet hours: PC at sleep-noise level 22:30-06:00
After=systemd-modules-load.service
StartLimitIntervalSec=0

[Service]
# "-": without it the card's fans stay automatic, and the rest still works.
ExecStartPre=-$GPU_FAN/load.sh
ExecStart=$PROGRAM run
# However it ends, the fans go back to the BIOS curve.
ExecStopPost=$PROGRAM release
Restart=always
# Long enough for the BIOS curve to cool a PC whose cooling fell behind.
RestartSec=300
# The PC is often fully loaded at night; the fan limit must not wait its turn.
Nice=-10

[Install]
WantedBy=multi-user.target
EOF
	systemctl daemon-reload
	systemctl enable --quiet quiet-hours.service
	systemctl start quiet-hours.service
	sleep 8
	systemctl is-active --quiet quiet-hours.service || {
		journalctl -u quiet-hours.service -n 20 --no-pager >&2
		exit 1
	}
	"$PROGRAM" status
}

case "${1:-setup}" in
setup)
	need_root "$@"
	setup
	;;
status) "$PROGRAM" status ;;
off)
	need_root "$@"
	systemctl disable --now quiet-hours.service
	"$PROGRAM" status
	;;
*)
	sed -n '5,8p' "${BASH_SOURCE[0]}"
	exit 1
	;;
esac
