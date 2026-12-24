#!/bin/bash
# The push hook's tests: the suites the pushed commits reach, for the few
# seconds a hook may take (scripts/fit.sh). CI (shell-tests.yml) runs them all.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
base="$(git merge-base HEAD '@{upstream}' 2>/dev/null || git merge-base HEAD origin/main)"
export TEST_CHANGED_BASE="$base"
exec scripts/fit.sh -t 7 -- scripts/test_changed.sh
