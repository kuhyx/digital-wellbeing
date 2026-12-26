#!/bin/bash
# ============================================================================
# setup_dev.sh -- the dev venv the pre-commit gate and the test suite run in.
#
# .venv holds daily-limits (editable, with earned-time and crdt-sync from their pins)
# plus the pinned test and lint tools. Idempotent.
# ============================================================================

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
readonly REPO_DIR
readonly VENV="${REPO_DIR}/.venv"

# uv, not `python -m pip`: a venv that `uv sync` made here (the night run does)
# has no pip.
if [[ ! -x "${VENV}/bin/python" ]]; then
    uv venv --quiet "$VENV"
fi
uv pip install --quiet --python "${VENV}/bin/python" -e "${REPO_DIR}[dev]"
"${VENV}/bin/python" -c "import daily_limits, earned_time, crdt_sync, pytest, mypy, pylint; print('dev venv OK')"
