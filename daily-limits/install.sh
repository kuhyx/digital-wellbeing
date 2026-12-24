#!/bin/bash
# ============================================================================
# install.sh -- install daily-limits and its every-minute cache timer.
#
# Installs into the SYSTEM python's user site-packages (not a venv), because
# that is what the systemd user unit runs; earned-time, sickdays and crdt-sync come in
# through the pinned git URLs in pyproject.toml (the pins the other consumers
# use). Then verifies the imports with that exact interpreter and enables the
# timer.
# On the standby PC (~/.config/failover/role says so) the timer runs
# `--write-cache`, not `--sync`: Firebase holds ONE status and one queue of
# phone requests, so a second PC would overwrite the main PC's numbers.
# Idempotent. `--dry-run` prints every step instead of running it.
# ============================================================================

set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_DIR
readonly SYSTEM_PYTHON="/usr/bin/python3"
readonly UNIT_DIR="${HOME}/.config/systemd/user"
readonly BIN="${HOME}/.local/bin/daily-limits"
# The shared libraries, with crdt_sync's end-to-end API and its crypto deps.
readonly RUNTIME_PROBE='import earned_time, sickdays, focus_project, nacl, argon2; from crdt_sync import open_encrypted_client'
readonly UNITS=(daily-limits.service daily-limits.timer daily-limits-focus.service daily-limits-focus.path)
readonly ROLE_FILE="${HOME}/.config/failover/role"
readonly LOCAL_ONLY="${UNIT_DIR}/daily-limits.service.d/local-only.conf"
DRY_RUN=0

is_standby() { [[ "$(cat "$ROLE_FILE" 2>/dev/null)" == standby ]]; }

log() { printf 'install: %s\n' "$1" >&2; }
fail() {
    printf 'install: FAILED -- %s\n' "$1" >&2
    exit 1
}

# Run a command, or only print it under --dry-run.
run() {
    if ((DRY_RUN)); then
        printf '  would run: %s\n' "$*"
        return 0
    fi
    "$@"
}

usage() {
    echo "Usage: $(basename "$0") [--dry-run]"
    exit 0
}

install_package() {
    log "installing into the system python's user site-packages"
    # earned_time is shared with the root gaming daemon and screen-locker. If
    # it is already there, keep it: the URL pin would otherwise reinstall --
    # and, once the consumers are re-pinned to a newer tag, DOWNGRADE -- it.
    # crdt_sync is shared the same way (every Firebase app), so the same rule
    # covers all three (sickdays too): --no-deps only when none would be
    # installed by the pins. The probe asks for the end-to-end API and its
    # crypto deps (pynacl, argon2-cffi), so a pre-E2E crdt_sync (< 0.10.0)
    # does not count as "installed" and the pins pull the new one in.
    local deps=()
    if "$SYSTEM_PYTHON" -c "$RUNTIME_PROBE" 2>/dev/null; then
        log "earned_time, crdt_sync (E2E), sickdays and focus_project already installed; keeping them (--no-deps)"
        deps=(--no-deps)
    fi
    run "$SYSTEM_PYTHON" -m pip install --user --break-system-packages -q \
        "${deps[@]}" "$REPO_DIR" || fail "pip install"
}

verify_runtime() {
    log "verifying imports and the entry point"
    run "$SYSTEM_PYTHON" -c "import daily_limits._cli, tkinter; $RUNTIME_PROBE" ||
        fail "a runtime dependency is missing from the system python"
    if ((!DRY_RUN)); then
        [[ -x "$BIN" ]] || fail "no entry point at $BIN"
    fi
    # A run that cannot write the cache is the timer's failure; catch it now.
    # (--sync exits 0 when only Firebase failed; that is a logged warning.)
    local mode=--sync
    if is_standby; then mode=--write-cache; fi
    run "$BIN" "$mode" || fail "daily-limits $mode"
}

install_units() {
    log "installing systemd user units into $UNIT_DIR"
    run mkdir -p "$UNIT_DIR"
    local unit
    for unit in "${UNITS[@]}"; do
        run install -m 644 "$REPO_DIR/systemd/$unit" "$UNIT_DIR/"
    done
    if is_standby; then
        log "standby PC: the timer writes the local cache only, no Firebase"
        run mkdir -p "${LOCAL_ONLY%/*}"
        run install -m 644 "$REPO_DIR/systemd/local-only.conf" "$LOCAL_ONLY"
    else
        run rm -f "$LOCAL_ONLY"
    fi
    run systemctl --user daemon-reload
    run systemctl --user enable --now daily-limits.timer daily-limits-focus.path
}

main() {
    install_package
    verify_runtime
    install_units
    log "done -- cache: \${XDG_RUNTIME_DIR}/daily-limits.json ; popup: daily-limits --gui"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h | --help) usage ;;
        *) fail "unknown option: $1" ;;
    esac
done

main
