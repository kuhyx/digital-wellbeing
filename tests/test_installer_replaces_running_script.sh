#!/bin/bash
# The hourly maintenance job reinstalls the pacman and makepkg wrappers, also
# while one of them is running. Bash reads a script as it goes, so a copy written
# into the same file moves the text under the running wrapper. On 2026-12-23 that
# turned a finished `pacman -Syuu` into "Command failed with exit code ." This
# checks that both installers put a new file in place and leave the old one alone.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WRAPPER_DIR="$(dirname "$SCRIPT_DIR")/pacman"

failed=0
pass() { echo "✓ $1"; }
fail() {
	echo "✗ $1"
	failed=1
}

fixture="$(mktemp -d)"
trap 'rm -rf "$fixture"' EXIT

# The new version is 5 bytes shorter ahead of the line being run, like the real
# one: the repo copy says pacman where the deployed copy says pacman.orig.
write_version() { # <file> <binary name>
	cat >"$1" <<EOF
#!/bin/bash
BIN="$2"
: >"\$1.started"
while [[ ! -e \$1.go ]]; do sleep 0.05; done
exit_code=\$?
echo "code=[\$exit_code]"
EOF
	chmod 755 "$1"
}

# shellcheck disable=SC2034 # colour vars are read by the sourced code
RED='' YELLOW=''
# shellcheck source=../pacman/lib/managed_copy.sh
source "$WRAPPER_DIR/lib/managed_copy.sh"
# The makepkg installer needs root to run, so only its copy function is loaded.
eval "$(sed -n '/^deploy_file()/,/^}/p' "$WRAPPER_DIR/install_makepkg_wrapper.sh")"

check_installer() { # <label> <command that installs $new over $dest>
	local label="$1" dir="$fixture/$1" pid
	shift
	mkdir "$dir"
	new="$dir/new" dest="$dir/dest"
	write_version "$dest" pacman.orig
	write_version "$new" pacman

	"$dest" "$dir/run" >"$dir/out" 2>&1 &
	pid=$!
	while [[ ! -e $dir/run.started ]]; do sleep 0.05; done
	"$@"
	: >"$dir/run.go"
	wait "$pid" || true

	if [[ "$(cat "$dir/out")" == "code=[0]" ]]; then
		pass "$label: the running script finished as it started"
	else
		fail "$label: the running script broke: $(cat "$dir/out")"
	fi
	if cmp -s "$new" "$dest"; then pass "$label: new version in place"; else fail "$label: new version not in place"; fi
	if [[ "$(stat -c %a "$dest")" == 755 ]]; then pass "$label: mode kept"; else fail "$label: mode is $(stat -c %a "$dest")"; fi
	if [[ -z "$(find "$dir" -name 'dest.*')" ]]; then pass "$label: no temp file left"; else fail "$label: temp file left behind"; fi
}

# shellcheck disable=SC2329 # called through check_installer
install_pacman_way() { copy_managed_file "$new" "$dest" required "test script"; }
# shellcheck disable=SC2329 # called through check_installer
install_makepkg_way() { deploy_file "$new" "$dest" 755; }

echo "[TEST] Installing over a running wrapper..."
check_installer pacman install_pacman_way
check_installer makepkg install_makepkg_way

echo "[TEST] First install, no file there yet..."
write_version "$fixture/src" pacman
copy_managed_file "$fixture/src" "$fixture/fresh" required "test script"
if [[ -x "$fixture/fresh" ]]; then pass "fresh file keeps the source mode"; else fail "fresh file is not executable"; fi

exit "$failed"
