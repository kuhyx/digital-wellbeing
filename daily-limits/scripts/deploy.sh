#!/bin/bash
# ============================================================================
# deploy.sh -- deploy daily-limits for real: the desktop first, then the phone.
#
# Ship runs this (the CLAUDE.md `- deploy:` line). Both halves deploy the same
# commit: the live checkout ~/src/digital-wellbeing/daily-limits, fast-forwarded to origin/main.
#
#   1. Preflight: the live checkout must be on main, clean, and fast-forward;
#      anything else exits 10 before a single thing changes.
#   2. Desktop: its install.sh, restart the timer and the focus path, run
#      daily-limits.service once. Health: both units active, the run exits 0
#      and rewrote the i3blocks cache with valid JSON. Failure exits 20.
#   3. Phone: a release build onto kuhy's app store through phone_deploy.sh,
#      which checks that the store serves it; the phone installs it from there,
#      so none has to be attached. phone_deploy.sh's own codes pass through
#      (48: the store failed; fix it and rerun).
#
# Idempotent: after a passing phone build a stamp records HEAD; a rerun at the
# same HEAD skips it.
#
# Usage: deploy.sh [all|desktop|phone]     (default: all)
# Env:   DAILY_LIMITS_LIVE (default ~/src/digital-wellbeing/daily-limits)
# ============================================================================

set -euo pipefail

readonly LIVE="${DAILY_LIMITS_LIVE:-$HOME/src/digital-wellbeing/daily-limits}"
readonly PKG="com.kuhy.daily_limits"
readonly SCRIPTS="$HOME/.claude/scripts"
readonly STAMP="$HOME/.cache/daily-limits-deploy/phone.stamp"
readonly CACHE="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/daily-limits.json"
readonly UNITS=(daily-limits.timer daily-limits-focus.path)
HEAD=""

log() { printf 'deploy: %s\n' "$1" >&2; }
fail() {
    printf 'deploy: FAILED -- %s\n' "$2" >&2
    exit "$1"
}

usage() {
    sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
    exit 0
}

# --- 1. preflight ----------------------------------------------------------

preflight() {
    [[ -d $LIVE ]] || fail 10 "no live checkout at $LIVE"
    local branch
    branch=$(git -C "$LIVE" rev-parse --abbrev-ref HEAD)
    [[ $branch == main ]] || fail 10 "$LIVE is on '$branch', not main"
    [[ -z $(git -C "$LIVE" status --porcelain) ]] || fail 10 "$LIVE has local changes"
    git -C "$LIVE" pull --ff-only -q || fail 10 "$LIVE cannot fast-forward to origin/main"
    HEAD=$(git -C "$LIVE" rev-parse --short HEAD)
    log "live checkout at $HEAD"
}

# --- 2. desktop ------------------------------------------------------------

deploy_desktop() {
    log "desktop: install.sh"
    "$LIVE/install.sh" || fail 20 "install.sh"
    systemctl --user restart "${UNITS[@]}" || fail 20 "restart ${UNITS[*]}"

    # One oneshot run after the install: it runs the new code end to end.
    local started
    printf -v started '%(%s)T' -1
    systemctl --user start daily-limits.service || fail 20 "daily-limits.service run failed"

    local unit
    for unit in "${UNITS[@]}"; do
        systemctl --user is-active --quiet "$unit" || fail 20 "$unit is not active"
    done
    [[ -f $CACHE ]] || fail 20 "no cache at $CACHE"
    (($(stat -c %Y "$CACHE") >= started)) || fail 20 "cache $CACHE was not rewritten by this run"
    python3 -m json.tool "$CACHE" >/dev/null || fail 20 "cache $CACHE is not valid JSON"
    log "desktop: healthy (${UNITS[*]} active, cache fresh)"
}

# --- 3. phone --------------------------------------------------------------

deploy_phone() {
    local stamped=""
    [[ ! -f $STAMP ]] || read -r stamped <"$STAMP" || true
    if [[ $stamped == "$HEAD app-store" ]]; then
        log "phone: $HEAD is already on the app store"
        return 0
    fi
    log "phone: building $HEAD for the app store"
    "$SCRIPTS/phone_deploy.sh" "$LIVE/app" --release
    mkdir -p "$(dirname "$STAMP")"
    printf '%s app-store\n' "$HEAD" >"$STAMP"
    log "phone: $PKG $HEAD is on the app store"
}

main() {
    local target="${1:-all}"
    case "$target" in
        all | desktop | phone) ;;
        -h | --help) usage ;;
        *) fail 2 "unknown target: $target (all|desktop|phone)" ;;
    esac
    preflight
    [[ $target == phone ]] || deploy_desktop
    [[ $target == desktop ]] || deploy_phone
    log "done ($target at $HEAD)"
}

main "$@"
