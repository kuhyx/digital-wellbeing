#!/usr/bin/env bash
# Tests for lib/hosts_current.sh: when may a browser start skip the rebuild?
#
# Skipping wrongly would leave a tampered or outdated /etc/hosts in place, so
# most of this is about the cases that must NOT skip. lsattr, findmnt and
# systemctl are shimmed; files and hashes are real, in a tmpdir.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# shellcheck source=hosts_harness.sh
. "${SCRIPT_DIR}/hosts_harness.sh"
# shellcheck source=../hosts_guard_setup.sh
. "${REPO_DIR}/lib/hosts_guard_setup.sh"
# shellcheck source=../hosts_current.sh
. "${REPO_DIR}/lib/hosts_current.sh"

cat >"${FAKE_BIN}/lsattr" <<'SHIM'
#!/usr/bin/env bash
echo "${T_ATTRS:-----i---------e-------} ${*: -1}"
SHIM
cat >"${FAKE_BIN}/findmnt" <<'SHIM'
#!/usr/bin/env bash
[[ ${T_MOUNT-ro,relatime} ]] || exit 1
echo "${T_MOUNT-ro,relatime}"
SHIM
# Like the real one: a line per unit, exit 0 when any of them is active.
cat >"${FAKE_BIN}/systemctl" <<'SHIM'
#!/usr/bin/env bash
printf '%b\n' "${T_UNITS:-active\nactive}"
SHIM
chmod +x "${FAKE_BIN}"/{lsattr,findmnt,systemctl}

ROOT="${TEST_TMPDIR}/src"
HOSTS_FILE="${TEST_TMPDIR}/hosts"
HOSTS_STAMP_FILE="${TEST_TMPDIR}/stamp"
LOCAL_CACHE="${TEST_TMPDIR}/cache"
GUARD_SETUP_TARGETS_DIR="${TEST_TMPDIR}/targets"

# A finished full install: every file in place and stamped.
installed() {
	rm -rf "$ROOT" "$GUARD_SETUP_TARGETS_DIR"
	mkdir -p "$ROOT/lib" "$ROOT/guard/plugins" "$GUARD_SETUP_TARGETS_DIR"
	local f
	for f in install.sh custom_entries.hosts unblock_entries.local lib/a.sh lib/b.awk guard/plugins/p.sh; do
		echo "$f" >"$ROOT/$f"
	done
	for f in "${GUARD_SETUP_INSTANCES[@]}"; do : >"$GUARD_SETUP_TARGETS_DIR/$f.conf"; done
	echo "0.0.0.0 blocked.example" >"$HOSTS_FILE"
	echo feed >"$LOCAL_CACHE"
	echo custom >"$CUSTOM_ENTRIES_STATE_FILE"
	echo unblock >"$UNBLOCK_STATE_FILE"
	save_hosts_stamp "$(hosts_source_hashes "$ROOT")" "$(sha256sum -- "$LOCAL_CACHE")"
}

current() { hosts_install_is_current "$(hosts_source_hashes "$ROOT")"; }
skips() { if current; then _t_pass "$1"; else _t_fail "$1"; fi; }
rebuilds() { if current; then _t_fail "$1"; else _t_pass "$1"; fi; }

echo "== nothing changed =="
installed
skips "an unchanged, guarded install is current"

echo "== any changed file =="
for f in "$HOSTS_FILE" "$LOCAL_CACHE" "$CUSTOM_ENTRIES_STATE_FILE" "$UNBLOCK_STATE_FILE" \
	"$ROOT/install.sh" "$ROOT/custom_entries.hosts" "$ROOT/unblock_entries.local" "$ROOT/lib/a.sh" "$ROOT/lib/b.awk" \
	"$ROOT/guard/plugins/p.sh"; do
	installed
	echo edited >>"$f"
	rebuilds "an edited ${f#"${TEST_TMPDIR}"/} rebuilds"
	installed
	rm -f "$f"
	rebuilds "a missing ${f#"${TEST_TMPDIR}"/} rebuilds"
done
installed
echo new >"$ROOT/lib/c.sh"
rebuilds "a new lib rebuilds"

echo "== no usable stamp =="
installed
rm -f "$HOSTS_STAMP_FILE"
rebuilds "no stamp rebuilds"
: >"$HOSTS_STAMP_FILE"
rebuilds "an empty stamp rebuilds"
installed
if hosts_install_is_current ""; then _t_fail "unknown sources rebuild"; else _t_pass "unknown sources rebuild"; fi
save_hosts_stamp "" "x"
if [[ -e $HOSTS_STAMP_FILE ]]; then _t_fail "unknown sources leave no stamp"; else _t_pass "unknown sources leave no stamp"; fi

echo "== an edit made while the install ran =="
installed
before="$(hosts_source_hashes "$ROOT")"
echo "0.0.0.0 late.example" >>"$ROOT/custom_entries.hosts"
save_hosts_stamp "$before" "$(sha256sum -- "$LOCAL_CACHE")"
rebuilds "it is picked up by the next run"

echo "== a guard that is not fully up =="
installed
T_ATTRS="--------------e-------" rebuilds "no immutable bit rebuilds"
T_MOUNT="" rebuilds "no bind mount rebuilds"
T_MOUNT="rw,relatime" rebuilds "a writable bind mount rebuilds"
T_UNITS="active\ninactive" rebuilds "one stopped unit rebuilds"
T_UNITS="inactive\ninactive" rebuilds "both units stopped rebuilds"
rm -f "$GUARD_SETUP_TARGETS_DIR/resolved.conf"
rebuilds "an unregistered guard rebuilds"

_t_summary
