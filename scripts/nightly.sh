#!/bin/bash
# The full checks, run each night on this PC (no GitHub Actions). Every check
# runs even when an earlier one is red; the exit status names the red ones.
# tests/run_all.sh also runs every */lib/tests/run_all.sh (hosts-blocker too).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
# Tests must never reach the real desktop.
unset DISPLAY WAYLAND_DISPLAY XAUTHORITY
failed=()

# exit 75 means the build queue is busy: ask again until the command has run.
check() {
	local name="$1" rc
	shift
	echo "== $name"
	while :; do
		rc=0
		"$@" || rc=$?
		((rc == 75)) || break
	done
	((rc == 0)) || failed+=("$name")
}

panel_pytest() { (cd control-panel && .venv/bin/python -m pytest); }
panel_palette() {
	! grep -rnE --exclude=eva.css '#[0-9a-fA-F]{3,8}\b' control-panel/web/src
}
limits_pytest() {
	(cd daily-limits && .venv/bin/python -m pytest -p no:cacheprovider -q)
}
app_format() {
	(cd daily-limits/app && dart format --output=none --set-exit-if-changed lib test)
}
app_tests() { (cd daily-limits/app && flutter test --reporter=compact); }

[[ -x control-panel/.venv/bin/python ]] || uv venv control-panel/.venv
uv pip install -q --python control-panel/.venv/bin/python \
	-r control-panel/requirements.txt -e control-panel
pnpm --dir control-panel/web install --frozen-lockfile
daily-limits/scripts/setup_dev.sh
(cd daily-limits/app && flutter pub get)

check "shell suites" tests/run_all.sh
check "markdown names" scripts/check_md_naming.sh --all
check "control panel pytest" panel_pytest
check "control panel web tests" pnpm --dir control-panel/web run test
check "control panel web build" pnpm --dir control-panel/web run build
check "control panel palette" panel_palette
check "daily limits pytest" limits_pytest
check "daily limits dart format" app_format
check "daily limits app tests" app_tests

if ((${#failed[@]})); then
	printf 'RED: %s\n' "${failed[*]}" >&2
	exit 1
fi
echo "all checks green"
