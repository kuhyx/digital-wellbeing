#!/bin/bash
# Managed by setup_night_lockdown.sh — do not edit by hand.
#
# Park the running desktop instead of ending it (kuhy, 2026-12-23: "can you make
# it restore exactly?"). X and every program keep running; the PC shows an empty
# console, and the kernel refuses every console switch (Ctrl+Alt+Fn too), so
# nobody gets back to the desktop until `unpark`.
#
#   park     0 = parked; 1 = not possible, the caller stops the desktop instead
#   unpark   0 = the same desktop is back; 1 = none is left, start a new one
#            (console switches are allowed again either way)
#   parked   0 = a parked desktop is there and out of reach
set -uo pipefail

CONF_FILE="${CONF_FILE:-/etc/night-lockdown.conf}"
# shellcheck source=/dev/null
[[ -r "$CONF_FILE" ]] && source "$CONF_FILE"
STATE_DIR="${STATE_DIR:-/var/lib/night-lockdown}"
PARK_FILE="$STATE_DIR/parked"
LOCK_USER="${LOCK_USER:-}"
LOCK_UID="${LOCK_UID:-}"
MONITORED_USER_UNITS="${MONITORED_USER_UNITS:-}"
DISPLAY_MANAGER_UNIT="${DISPLAY_MANAGER_UNIT:-lightdm.service}"
SESSION_RESUME="${SESSION_RESUME:-/usr/local/bin/session-resume}"
PARK_VT="${PARK_VT:-1}"
ACTIVE_VT_FILE="${ACTIVE_VT_FILE:-/sys/class/tty/tty0/active}"

logg() { logger -t night-lockdown "$*"; printf 'night-lockdown: %s\n' "$*"; }
active_vt() { local t && read -r t <"$ACTIVE_VT_FILE" && echo "${t#tty}"; }
as_user() { timeout --kill-after=3 20 sudo -u "$LOCK_USER" env "XDG_RUNTIME_DIR=/run/user/$LOCK_UID" DISPLAY=:0 "$@"; }

# VT_LOCKSWITCH 0x560B / VT_UNLOCKSWITCH 0x560C (linux/vt.h), root only.
vt_switching() {
	local code=0x560C
	[[ $1 == off ]] && code=0x560B
	python3 -c 'import fcntl,sys; fcntl.ioctl(open("/dev/tty0","wb",buffering=0), int(sys.argv[1],16), 0)' "$code"
}

# "PID START-TIME": a reused PID, or one of an earlier boot, never matches.
proc_id() {
	local stat boot
	stat="$(cat "/proc/$1/stat" 2>/dev/null)" || return 1
	read -r boot </proc/sys/kernel/random/boot_id
	# shellcheck disable=SC2086
	set -- "$1" ${stat##*) }
	echo "$1 ${21} $boot"
}

# "VT PID": the X server that shows kuhy's session; a login screen does not count.
desktop() {
	local pid tty
	[[ -n $LOCK_USER ]] && pgrep -u "$LOCK_USER" -x i3 >/dev/null || return 1
	while read -r pid tty; do
		[[ $tty == tty[0-9]* ]] && echo "${tty#tty} $pid" && return 0
	done < <(ps -o pid=,tty= -C Xorg)
	return 1
}

switch_to() {
	timeout 15 chvt "$1"
	[[ "$(active_vt)" == "$1" ]]
}

# The units that show the desktop elsewhere (VNC) stop while it is parked, and
# the ones that ran come back with it.
stop_units() {
	local unit
	for unit in $MONITORED_USER_UNITS; do
		as_user systemctl --user is-active --quiet "$unit" || continue
		echo "$unit" >>"$PARK_FILE"
		as_user systemctl --user stop "$unit"
	done
}
start_units() {
	local unit
	sed 1d "$PARK_FILE" | sort -u | while read -r unit; do
		as_user systemctl --user start "$unit" </dev/null
	done
}

# Films and music pause, or they would play on unseen all night. They stay
# paused after the unlock too: no sudden sound at 05:00.
pause_players() {
	local name
	as_user busctl --user --acquired --no-legend list 2>/dev/null |
		awk '/^org\.mpris\.MediaPlayer2\./ { print $1 }' | while read -r name; do
		as_user busctl --user --timeout=3 call "$name" /org/mpris/MediaPlayer2 \
			org.mpris.MediaPlayer2.Player Pause </dev/null >/dev/null 2>&1
	done
}

# Only no answer at all (timeout: 124, 137) is a hang; a missing xrandr is not.
answers() {
	local code=0
	as_user xrandr --current >/dev/null 2>&1 || code=$?
	[[ $code -ne 124 && $code -ne 137 ]]
}

# After a graphics fault X can still answer, but its picture stays frozen.
# gpu-hang-recover.sh cannot help then: the lock masks what it would restart.
frozen() {
	local _vt pid _rest
	read -r _vt pid _rest <"$PARK_FILE"
	timeout 20 journalctl -k -b -o cat --no-pager 2>/dev/null |
		grep -E "nouveau [^ ]+: Xorg\\[$pid\\]: channel [0-9]+ killed" >/dev/null
}

alive() {
	local _vt id
	{ read -r _vt id <"$PARK_FILE"; } 2>/dev/null || return 1
	[[ "$(proc_id "${id%% *}")" == "$id" ]] && desktop >/dev/null
}

# One at a time. The end of away mode and the minute timer both unlock in the
# same second; the later one must not take the mark that just went for a crash.
if [[ ${1:-} == park || ${1:-} == unpark ]]; then
	exec 9>"$STATE_DIR/park.lock" && flock -w 90 9
fi

case "${1:-}" in
park)
	read -r vt pid < <(desktop) || { logg "no open desktop to park"; exit 1; }
	[[ $vt != "$PARK_VT" ]] || exit 1
	vt_switching on
	units="$(sed 1d "$PARK_FILE" 2>/dev/null)" # parked again: these are down already
	printf '%s\n' "$vt $(proc_id "$pid")" ${units:+"$units"} >"$PARK_FILE"
	if switch_to "$PARK_VT" && vt_switching off && [[ "$(active_vt)" == "$PARK_VT" ]]; then
		stop_units
		pause_players
		logg "desktop parked: it runs on behind the locked console"
		exit 0
	fi
	logg "WARN: could not park the desktop"
	vt_switching on
	rm -f "$PARK_FILE"
	exit 1
	;;
unpark)
	vt_switching on || logg "WARN: could not allow console switches again"
	[[ -e $PARK_FILE ]] || exit 1
	read -r vt _ <"$PARK_FILE"
	if alive && ! frozen && answers && switch_to "$vt"; then
		start_units
		rm -f "$PARK_FILE"
		logg "the parked desktop is back"
		exit 0
	fi
	# What is left of it is "active", and would keep a new one from starting.
	logg "WARN: the parked desktop is gone; a new one starts and reopens its windows"
	rm -f "$PARK_FILE"
	systemctl stop "$DISPLAY_MANAGER_UNIT"
	[[ ! -x $SESSION_RESUME ]] || as_user "$SESSION_RESUME" close # its last minute
	exit 1
	;;
parked) alive && [[ "$(active_vt)" == "$PARK_VT" ]] ;;
*)
	echo "usage: $0 park|unpark|parked" >&2
	exit 2
	;;
esac
