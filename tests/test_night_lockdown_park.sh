#!/bin/bash
# The lock parks a desktop that is in use instead of ending it, and the unlock
# shows that same desktop again (kuhy, 2026-12-23: "can you make it restore
# exactly?"). Only what is really gone (a crash, a reboot) starts anew.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
PAYLOADS="$SCRIPT_DIR/../lib/payloads"

passed=0
fail() {
	printf 'FAIL: %s\n' "$1" >&2
	cat "$TMP_DIR/out" "$CALLS_FILE" >&2
	exit 1
}
ok() {
	printf '  OK: %s\n' "$1"
	passed=$((passed + 1))
}

TMP_DIR=$(mktemp -d)
xorg=""
cleanup() {
	[[ -z $xorg ]] || kill "$xorg" 2>/dev/null || true
	rm -rf "${TMP_DIR:?}"
}
trap cleanup EXIT
mkdir -p "$TMP_DIR/bin" "$TMP_DIR/state"
export CALLS_FILE="$TMP_DIR/calls" FAKE="$TMP_DIR" ACTIVE_VT_FILE="$TMP_DIR/vt"
export STATE_DIR="$TMP_DIR/state" CONF_FILE="$TMP_DIR/conf" SESSION_RESUME=/bin/true
export PARK_SCRIPT="$PAYLOADS/night-lockdown-park.sh"

cat >"$CONF_FILE" <<CONF
LOCK_USER="someone"
LOCK_UID="4242"
MONITORED_USER_UNITS="vnc.service other.service"
MONITORED_PROCS="aw-qt"
RGB_ENABLE="0"
POWER_SAVE_ENABLE="0"
ALSA_CARDS=""
CONSOLE_TTY="$TMP_DIR/tty"
CONF
for name in enter unlock cosmetics; do
	sed -e "s#^readonly STATE_DIR=.*#readonly STATE_DIR=\"$STATE_DIR\"#" \
		-e "s#^readonly CONF_FILE=.*#readonly CONF_FILE=\"$CONF_FILE\"#" \
		-e "s#^readonly COSMETICS_SCRIPT=.*#readonly COSMETICS_SCRIPT=\"$TMP_DIR/cosmetics.sh\"#" \
		-e "s#^readonly GUI_RECOVER_SCRIPT=.*#readonly GUI_RECOVER_SCRIPT=\"$TMP_DIR/none\"#" \
		-e "s#/sys/class/graphics#$TMP_DIR/graphics#" \
		"$PAYLOADS/night-lockdown-$name.sh" >"$TMP_DIR/$name.sh"
done
chmod +x "$TMP_DIR/cosmetics.sh"

# One stub for every tool. The kernel: `vt` is the console shown, and while
# `vt_locked` is there chvt changes nothing.
cat >"$TMP_DIR/bin/stub" <<'STUB'
#!/bin/bash
tool="$(basename "$0")"
printf '%s %s\n' "$tool" "$*" >>"$CALLS_FILE"
case "$tool $*" in
"chvt "*) [[ -e $FAKE/vt_locked || -e $FAKE/chvt_broken ]] || echo "tty$1" >"$FAKE/vt" ;;
"python3 "*0x560B) touch "$FAKE/vt_locked" ;;
"python3 "*0x560C) rm -f "${FAKE:?}/vt_locked" ;;
"pgrep "*i3) [[ -e $FAKE/i3 ]] ;;
"ps "*Xorg) echo "$(cat "$FAKE/xorg") tty7" ;;
"away-mode active") exit 1 ;;
"sudo "*" list") printf '%s 1 x\n' :1.7 org.mpris.MediaPlayer2.film org.other ;;
"journalctl "*) cat "$FAKE/kernel" ;;
"systemctl is-enabled "*) grep -qx "$2" "$FAKE/masked" && echo masked ;;
"systemctl mask "*) echo "$2" >>"$FAKE/masked" ;;
"systemctl unmask "*) sed -i "/^$2\$/d" "$FAKE/masked" ;;
"systemctl is-active --quiet lightdm.service") [[ -e $FAKE/dm ]] ;;
"systemctl stop lightdm.service") rm -f "${FAKE:?}/dm" "${FAKE:?}/i3" ;;
"systemctl start lightdm.service") touch "$FAKE/dm" ;;
"sudo "*"is-active --quiet other.service") exit 3 ;;
"sudo "*"xrandr --current") [[ ! -e $FAKE/x_hangs ]] || exit 124 ;;
esac
STUB
chmod +x "$TMP_DIR/bin/stub"
for tool in chvt python3 pgrep pkill ps systemctl sudo logger sysctl setterm systemd-run away-mode journalctl; do
	ln -s stub "$TMP_DIR/bin/$tool"
done
export PATH="$TMP_DIR/bin:$PATH" AWAY_MODE="$TMP_DIR/bin/away-mode"

# A desktop in use on console 7; the argument is one more flag file.
desktop() {
	rm -f "${TMP_DIR:?}/vt_locked" "${TMP_DIR:?}/chvt_broken" "${TMP_DIR:?}/x_hangs" \
		"${STATE_DIR:?}/state" "${STATE_DIR:?}/parked"
	: >"$TMP_DIR/masked"
	: >"$TMP_DIR/kernel"
	touch "$TMP_DIR/dm" "$TMP_DIR/i3" "$@"
	echo tty7 >"$TMP_DIR/vt"
	[[ -z $xorg ]] || kill "$xorg" 2>/dev/null || true
	sleep 600 &
	xorg=$!
	echo "$xorg" >"$TMP_DIR/xorg"
}
run() {
	: >"$CALLS_FILE"
	bash "$TMP_DIR/$1.sh" >"$TMP_DIR/out" 2>&1 || fail "$1 exited $?"
}
called() { grep -q -- "$1" "$CALLS_FILE"; }
state() { [[ "$(cat "$STATE_DIR/state")" == "$1" ]] || fail "state is not $1"; }

printf '\nthe lock parks a desktop in use\n'
desktop
run enter
state LOCKED
[[ -e $TMP_DIR/dm && -e $TMP_DIR/i3 ]] || fail "the desktop must run on"
ok "the desktop runs on"
[[ $(cat "$TMP_DIR/vt") == tty1 && -e $TMP_DIR/vt_locked ]] || fail "console 1 must show, locked"
ok "an empty console shows, and it is locked"
grep -qx lightdm.service "$TMP_DIR/masked" || fail "a reboot must not give the desktop back"
ok "a reboot does not give the desktop back"
called "true close --keep$" || fail "it must be saved for a crash"
called "true close$\|true background" && fail "its programs must not be ended"
called "pkill" && fail "its tray programs must run on"
ok "it is saved for a crash, and no program is ended"
called "systemctl --user stop vnc.service" || fail "nobody may use it over VNC"
grep -qx other.service "$STATE_DIR/parked" && fail "a stopped unit must not be noted"
ok "it cannot be used over VNC"
called "call org.mpris.MediaPlayer2.film .* Pause$" || fail "a film must pause"
[[ $(grep -c " Pause$" "$CALLS_FILE") == 1 ]] || fail "only players can pause"
ok "a film that plays pauses"
run enter
grep -q 'already LOCKED and enforced' "$TMP_DIR/out" || fail "parked must count as locked"
ok "the next minute's lock does nothing"

printf '\nthe unlock shows the same desktop\n'
run unlock
state UNLOCKED
[[ $(cat "$TMP_DIR/vt") == tty7 && ! -e $TMP_DIR/vt_locked ]] || fail "console 7 must show again"
called "systemctl st[a-z]* lightdm" && fail "the desktop must not start anew"
called " Play" && fail "no sudden sound"
ok "it is back, not started anew"
[[ ! -s $TMP_DIR/masked ]] || fail "the masks must be gone"
called "systemctl --user start vnc.service" || fail "VNC ran before"
called "systemctl --user start other.service" && fail "other.service did not run before"
called "true close --forget$" || fail "the saved copy must go, or the next login doubles it"
[[ ! -e $STATE_DIR/parked ]] || fail "it is not parked any more"
ok "all as before, and the saved copy is gone"

desktop
run enter
: >"$CALLS_FILE"
exec 8>"$STATE_DIR/park.lock"
flock 8 # another unlock is at work
bash "$TMP_DIR/unlock.sh" >"$TMP_DIR/out" 2>&1 8>&- &
second=$!
sleep 1
called "^chvt\|^python3" && fail "a second unlock must wait for the first"
rm "${STATE_DIR:?}/parked" # the first one is done
exec 8>&-
wait "$second" || fail "the second unlock failed"
called "systemctl stop lightdm.service" && fail "a second unlock ended the desktop"
[[ -e $TMP_DIR/i3 ]] || fail "the desktop must be there"
ok "two unlocks at the same moment do not end it"

printf '\nthe parked desktop crashed\n'
desktop
run enter
kill "$xorg"
wait "$xorg" 2>/dev/null || true
run enter
grep -q 'enforcement is NOT in effect' "$TMP_DIR/out" || fail "a new login screen is not locked"
ok "the lock looks again"
desktop
run enter
rm "${TMP_DIR:?}/i3"
run unlock
called "systemctl stop lightdm.service" || fail "the rest of it must end first"
called "true close --forget" && fail "the saved copy is needed now"
called "true close$" || fail "the saved copy must be of its last minute"
[[ -e $TMP_DIR/dm && ! -e $TMP_DIR/vt_locked ]] || fail "a new desktop must start"
state UNLOCKED
ok "a new one starts, with the saved copy"
desktop
run enter
touch "$TMP_DIR/x_hangs"
run unlock
called "systemctl stop lightdm.service" || fail "a hung screen must be replaced"
called "systemctl start lightdm.service" || fail "a hung screen must be replaced"
ok "one that hangs is replaced"
desktop
echo "nouveau 0000:01:00.0: firefox[$xorg]: channel 9 killed!" >"$TMP_DIR/kernel"
run enter
run unlock
called "systemctl stop lightdm.service" && fail "only X's own fault counts"
desktop
run enter
echo "nouveau 0000:01:00.0: Xorg[$xorg]: channel 2 killed!" >"$TMP_DIR/kernel"
run unlock
called "systemctl stop lightdm.service" || fail "a frozen picture must be replaced"
ok "one with a frozen picture is replaced"

printf '\nit cannot be parked: closed as before\n'
desktop "$TMP_DIR/chvt_broken"
run enter
[[ ! -e $TMP_DIR/dm && ! -e $STATE_DIR/parked && ! -e $TMP_DIR/vt_locked ]] || fail "it must be closed"
called "true close$" || fail "it must be saved"
called "true background$" || fail "Claude must go on"
ok "the console does not switch"
desktop
rm "${TMP_DIR:?}/i3"
run enter
[[ ! -e $TMP_DIR/dm && ! -e $STATE_DIR/parked ]] || fail "a login screen must be closed"
ok "only the login screen is open"
state LOCKED

printf '\ntest_night_lockdown_park: %d passed, 0 failed\n' "$passed"
