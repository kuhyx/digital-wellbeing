#!/bin/bash
# Test for daily-limits/install.sh: which PC may talk to Firebase. There is one
# status and one queue of phone requests, so on the standby PC the installer
# must set up the local cache only. Dry runs with a scratch HOME: nothing is
# installed and no systemctl is called.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DAILY="$(dirname "$SCRIPT_DIR")/daily-limits"

fail() {
	printf 'FAIL: %s\n' "$1" >&2
	exit 1
}

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
DROP_IN=daily-limits.service.d/local-only.conf

# plan ROLE: what the installer would run on a PC with that role ('' = none).
plan() {
	local home="$TMP_DIR/home-${1:-none}"
	mkdir -p "$home/.config/failover"
	[[ -z $1 ]] || printf '%s\n' "$1" >"$home/.config/failover/role"
	HOME="$home" bash "$DAILY/install.sh" --dry-run 2>&1
}

standby="$(plan standby)"
[[ $standby == *"daily-limits --write-cache"* ]] || fail "standby: the first run must write the cache"
[[ $standby != *"--sync"* ]] || fail "standby: --sync would overwrite the status of the main PC"
[[ $standby == *"systemd/local-only.conf"*"$DROP_IN"*"daemon-reload"*"enable --now"* ]] ||
	fail "standby: the drop-in must be there before the timer starts"

for role in main ''; do
	out="$(plan "$role")"
	[[ $out == *"daily-limits --sync"* ]] || fail "role '$role': the main PC must publish"
	[[ $out == *"rm -f"*"$DROP_IN"* ]] || fail "role '$role': an old drop-in must go"
	[[ $out != *"systemd/local-only.conf"* ]] || fail "role '$role': got the drop-in"
done

# The drop-in clears ExecStart first: without that systemd would run both.
[[ "$(grep '^ExecStart=' "$DAILY/systemd/local-only.conf")" == $'ExecStart=\nExecStart=%h/.local/bin/daily-limits --write-cache' ]] ||
	fail "the drop-in must replace --sync, not add to it"

printf 'daily-limits installer: all checks passed\n'
