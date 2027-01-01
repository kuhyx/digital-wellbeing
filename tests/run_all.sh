#!/bin/bash
# Runs every suite in this repo: the top-level regression tests beside this
# file, plus each lib/tests/run_all.sh from the 250-line-cap splits.
#
# The lib runners are DISCOVERED rather than listed. A hardcoded list silently
# leaves each new split running only on its author's machine -- four such
# runners already existed in the monorepo and none ran in CI until discovery
# was added there.

set -euo pipefail

# No suite reaches the real desktop: xdotool waits for ever when its X server hangs.
unset DISPLAY WAYLAND_DISPLAY XAUTHORITY

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

suites=()
# These first: hosts-blocker's takes longest, and would run alone at the end.
# vendor/ is a verbatim copy of the monorepo lib; it is tested there.
while IFS= read -r r; do
	suites+=("$r")
done < <(find "$REPO_DIR" -path "$REPO_DIR/vendor" -prune -o \
	-path '*/lib/tests/run_all.sh' -print | sort)
for t in "$SCRIPT_DIR"/test_*.sh; do
	if [[ -f $t ]]; then suites+=("$t"); fi
done

# Four at a time: most of a suite's time is waiting, and one after the other
# they take over a minute. Each writes to its own file, printed in order.
LOGS="$(mktemp -d)"
trap 'rm -rf "$LOGS"' EXIT
for i in "${!suites[@]}"; do
	while (($(jobs -rp | wc -l) >= 4)); do wait -n || true; done
	{
		rc=0 began=$SECONDS
		bash "${suites[i]}" >"$LOGS/$i" 2>&1 </dev/null || rc=$?
		echo "$rc" >"$LOGS/$i.rc"
		echo "$((SECONDS - began))" >"$LOGS/$i.s"
	} &
done
wait

failed=0
for i in "${!suites[@]}"; do
	label="${suites[i]#"$SCRIPT_DIR/"}"
	printf '\n=== %s ===\n' "$label"
	cat "$LOGS/$i"
	if [[ $(cat "$LOGS/$i.rc" 2>/dev/null) == 0 ]]; then
		printf 'PASS %s (%s s)\n' "$label" "$(cat "$LOGS/$i.s")"
	else
		printf 'FAIL %s\n' "$label"
		failed=$((failed + 1))
	fi
done

if [[ $failed -gt 0 ]]; then
	printf '\n%d suite(s) failed\n' "$failed"
	exit 1
fi
printf '\nAll digital-wellbeing suites passed.\n'
