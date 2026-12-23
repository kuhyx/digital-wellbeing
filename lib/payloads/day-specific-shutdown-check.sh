#!/bin/bash
# Smart day-specific shutdown check script
# Reads shutdown windows from /etc/shutdown-schedule.conf

CONFIG_FILE="/etc/shutdown-schedule.conf"
OVERRIDES_FILE="/etc/shutdown-schedule-overrides.conf"
LOCKDOWN_STATE_FILE="/var/lib/night-lockdown/state"
LOCK_SCRIPT="/usr/local/bin/night-lockdown-enter.sh"
UNLOCK_SCRIPT="/usr/local/bin/night-lockdown-unlock.sh"
# Evening-chain deferral (see evening_chain_defers). The pending CLI needs
# the owner's user site (earned_time, gatelock), hence his HOME at the call. The
# owner is uid 1000 by number: he is "kuhy" on one PC and "kuchy" on another,
# and a second account (player2) must never be asked.
CHAIN_UID=1000
CHAIN_STATE_DIR="/var/lib/night-lockdown"
PENDING_CMD=(/usr/bin/python3 -m gatelock.evening_chain pending)
PENDING_TIMEOUT=20
CHAIN_UNIT="evening-gates.service"
CHAIN_EXIT_NO_X=3 # gatelock.evening_chain EXIT_NO_X: no X server, no gate shown
CHAIN_GRACE=120 # seconds to wait for the credit writer after the last rung
EVENING_HARD_END=1380 # 23:00: the chain never defers lockdown past this

# Lockdown is DERIVED from the same inputs that enter it, in both directions.
# Whenever this tick lands outside the window (or under an override) while the
# state token still says LOCKED, lift it. Without this the only way out was the
# 05:00 unlock ladder: a workout credited at 20:30 moved the config to 22:00,
# and the machine stayed locked anyway (2026-09-16). The unlock script is
# idempotent, so the morning ladder and this path cannot fight.
lift_if_locked() {
    [[ "$(cat "$LOCKDOWN_STATE_FILE" 2>/dev/null || echo UNLOCKED)" == "LOCKED" ]] || return 0
    logger -t day-specific-shutdown "Outside the shutdown window but still LOCKED - lifting night lockdown via $UNLOCK_SCRIPT"
    DRY_RUN="${DRY_RUN:-}" "$UNLOCK_SCRIPT"
}

# Time-boxed exceptions (e.g. watching a live event that runs past the normal
# shutdown window) are registered via shutdown-override-manager.sh, which
# appends "start_epoch|end_epoch|created_epoch|reason" lines to OVERRIDES_FILE.
# Entries are absolute-epoch-bound so they expire on their own; this function
# prunes stale lines and returns success (skip shutdown) if now falls inside
# any remaining window.
check_active_override() {
    [[ -f "$OVERRIDES_FILE" ]] || return 1

    local now
    now=$(printf '%(%s)T' -1)

    local kept=""
    local active=false
    local active_reason=""
    local start_epoch end_epoch _created reason

    while IFS='|' read -r start_epoch end_epoch _created reason; do
        [[ -n "$start_epoch" ]] || continue
        if [[ $end_epoch -lt $now ]]; then
            continue # expired, drop it
        fi
        kept+="${start_epoch}|${end_epoch}|${_created}|${reason}"$'\n'
        if [[ $now -ge $start_epoch ]] && [[ $now -le $end_epoch ]]; then
            active=true
            active_reason="$reason"
        fi
    done <"$OVERRIDES_FILE"

    printf '%s' "$kept" >"$OVERRIDES_FILE"

    if [[ $active == true ]]; then
        logger -t day-specific-shutdown "Active override in effect (reason: ${active_reason}) - skipping shutdown check"
        return 0
    fi
    return 1
}

# Evening chain: before the evening lockdown, kuhy's unpaid gates (book,
# tutor, leetcode) get to run as the user unit evening-gates.service. Returns 0
# when this tick must NOT enter lockdown. FAIL CLOSED: every outcome except
# "CLI says rungs pending AND the unit is running" returns 1 (enter lockdown):
#   - CLI exit 1 (nothing pending / free day / sick day / >= 23:00), except for
#     the CHAIN_GRACE window after a chain that ran tonight (no fail-open risk:
#     it is bounded, and exit 2 / timeout never get it)
#   - CLI exit 2, timeout or any other code (logged as ERROR)
#   - unit start failure, or unit inactive right after start (ERROR / ended)
#   - unit started earlier tonight and now inactive: kuhy ended the chain
# chain_started_<date> / chain_ended_<date> are root stamps so an ended chain
# is not restarted the same evening; chain_done_<date> holds the epoch of the
# first "nothing pending" sighting after the chain ran (grace, see case 1 below).
# Stamps of other days are pruned.
evening_chain_defers() {
    local today stamp f out rc rungs owner home
    printf -v today '%(%Y-%m-%d)T' -1
    for f in "$CHAIN_STATE_DIR"/chain_*; do
        [[ -e $f && $f != *"_$today" ]] && rm -f "$f"
    done
    [[ -e "$CHAIN_STATE_DIR/chain_ended_$today" ]] && return 1
    stamp="$CHAIN_STATE_DIR/chain_started_$today"

    IFS=: read -r owner _ _ _ _ home _ < <(getent passwd "$CHAIN_UID")
    if [[ -z $owner || -z $home ]]; then
        logger -t day-specific-shutdown "ERROR: no user with uid $CHAIN_UID for the evening chain - entering lockdown"
        return 1
    fi

    out=$(HOME="$home" timeout "$PENDING_TIMEOUT" "${PENDING_CMD[@]}" 2>&1)
    rc=$?
    case $rc in
    0) ;;
    1)
        # The chain ran tonight and nothing is pending any more: kuhy just paid
        # the last rung. The credit writer may need a tick to move the
        # shutdown later, so give it CHAIN_GRACE seconds from the first sighting.
        [[ -e $stamp ]] || return 1
        local done_stamp="$CHAIN_STATE_DIR/chain_done_$today" first now
        printf -v now '%(%s)T' -1
        if [[ -s $done_stamp ]]; then
            read -r first <"$done_stamp"
            [[ $first =~ ^[0-9]+$ ]] || first=0 # unreadable stamp: grace is over
        else
            first=$now
            printf '%s\n' "$now" >"$done_stamp"
        fi
        ((now - first < CHAIN_GRACE)) || return 1
        logger -t day-specific-shutdown "deferred: evening chain finished, waiting for the new shutdown time"
        return 0
        ;;
    *)
        logger -t day-specific-shutdown "ERROR: evening chain pending check failed (exit $rc): ${out//$'\n'/ } - entering lockdown"
        return 1
        ;;
    esac
    rungs=${out//$'\n'/ }

    if systemctl --user -M "$owner@" is-active --quiet "$CHAIN_UNIT"; then
        : >"$stamp"
    elif [[ -e $stamp ]] && [[ "$(systemctl --user -M "$owner@" show -p ExecMainStatus --value "$CHAIN_UNIT" 2>/dev/null)" == "$CHAIN_EXIT_NO_X" ]]; then
        # The chain never showed a gate: no X server answered (a boot whose
        # login finished after book-guard's wait, 2026-11-18). That is not kuhy
        # ending the evening, so retry each tick; the pending CLI stops
        # answering 0 at 23:00, which bounds the retries.
        if ! timeout "$PENDING_TIMEOUT" systemctl --user -M "$owner@" start "$CHAIN_UNIT"; then
            logger -t day-specific-shutdown "ERROR: evening chain unit $CHAIN_UNIT failed to restart after no X server - entering lockdown"
            return 1
        fi
        logger -t day-specific-shutdown "Evening chain found no X server - restarted it, lockdown deferred"
    elif [[ -e $stamp ]]; then
        : >"$CHAIN_STATE_DIR/chain_ended_$today"
        logger -t day-specific-shutdown "Evening chain ended (unit inactive after it was started) - entering lockdown"
        return 1
    else
        if ! timeout "$PENDING_TIMEOUT" systemctl --user -M "$owner@" start "$CHAIN_UNIT"; then
            logger -t day-specific-shutdown "ERROR: evening chain unit $CHAIN_UNIT failed to start - entering lockdown"
            return 1
        fi
        : >"$stamp"
        if ! systemctl --user -M "$owner@" is-active --quiet "$CHAIN_UNIT"; then
            : >"$CHAIN_STATE_DIR/chain_ended_$today"
            logger -t day-specific-shutdown "ERROR: evening chain unit $CHAIN_UNIT inactive right after start - entering lockdown"
            return 1
        fi
    fi
    logger -t day-specific-shutdown "deferred: evening chain pending: $rungs"
    return 0
}

if check_active_override; then
    lift_if_locked
    exit 0
fi

# Load config
if [[ ! -f "$CONFIG_FILE" ]]; then
    logger -t day-specific-shutdown "ERROR: Config file $CONFIG_FILE not found"
    exit 1
fi
# shellcheck source=/dev/null
source "$CONFIG_FILE"

# Validate config. The *_MINUTES keys (minutes after midnight, 1440 =
# midnight) carry the real schedule; the *_HOUR keys are kept beside them,
# rounded the strict way, for readers that predate minutes. Prefer minutes,
# fall back to HOUR*60 for a file written before the migration.
if [[ -z "${MON_WED_HOUR:-}${MON_WED_MINUTES:-}" ]] ||
	[[ -z "${THU_SUN_HOUR:-}${THU_SUN_MINUTES:-}" ]] ||
	[[ -z "${MORNING_END_HOUR:-}${MORNING_END_MINUTES:-}" ]]; then
	logger -t day-specific-shutdown "ERROR: Config file missing required variables"
	exit 1
fi
mon_wed_minutes=${MON_WED_MINUTES:-$((10#$MON_WED_HOUR * 60))}
thu_sun_minutes=${THU_SUN_MINUTES:-$((10#$THU_SUN_HOUR * 60))}
morning_end_minutes=${MORNING_END_MINUTES:-$((10#$MORNING_END_HOUR * 60))}
for value in "$mon_wed_minutes" "$thu_sun_minutes" "$morning_end_minutes"; do
	if ! [[ $value =~ ^[0-9]+$ ]] || [[ $((10#$value)) -gt 1440 ]]; then
		logger -t day-specific-shutdown "ERROR: Config value '$value' is not 0-1440 minutes"
		exit 1
	fi
done
mon_wed_minutes=$((10#$mon_wed_minutes))
thu_sun_minutes=$((10#$thu_sun_minutes))
morning_end_minutes=$((10#$morning_end_minutes))

# Get current time and day (fork-free bash builtins)
current_hour=$(printf '%(%H)T' -1)
current_minute=$(printf '%(%M)T' -1)
current_time_minutes=$((10#$current_hour * 60 + 10#$current_minute))
day_of_week=$(printf '%(%u)T' -1)  # 1=Monday, 7=Sunday
day_name=$(printf '%(%A)T' -1)

# Determine if we should shutdown based on day and time. Silent outside the
# window: the timer fires every minute all day, so an out-of-window run must
# leave nothing in the journal (four lines a minute was 6k lines a day).
should_shutdown=false
if [[ $day_of_week -ge 1 ]] && [[ $day_of_week -le 3 ]]; then
    # Monday (1), Tuesday (2), Wednesday (3)
    shutdown_start=$mon_wed_minutes
else
    # Thursday (4), Friday (5), Saturday (6), Sunday (7)
    shutdown_start=$thu_sun_minutes
fi
# HH:MM-HH:MM for the journal; printf -v, not $(...): no fork per tick.
printf -v window_label '%02d:%02d-%02d:%02d' \
    $((shutdown_start / 60)) $((shutdown_start % 60)) \
    $((morning_end_minutes / 60)) $((morning_end_minutes % 60))

if [[ $current_time_minutes -ge $shutdown_start ]] || [[ $current_time_minutes -lt $morning_end_minutes ]]; then
    should_shutdown=true
    logger -t day-specific-shutdown "$day_name $current_hour:$current_minute is inside the $window_label shutdown window"
fi

# Evening only (shutdown_start <= now < 23:00), never when already LOCKED, and
# never on a dry run (it would start a real GUI gate). The python call lives
# inside this path so every other tick of the day stays cheap.
if [[ $should_shutdown == true ]] && [[ -z "${DRY_RUN:-}" ]] &&
    [[ $current_time_minutes -ge $shutdown_start ]] &&
    [[ $current_time_minutes -lt $EVENING_HARD_END ]]; then
    lock_state=UNLOCKED
    [[ -r $LOCKDOWN_STATE_FILE ]] && read -r lock_state <"$LOCKDOWN_STATE_FILE"
    if [[ $lock_state != LOCKED ]] && evening_chain_defers; then
        exit 0
    fi
fi

if [[ $should_shutdown == true ]]; then
    printf '%(%Y-%m-%d %H:%M:%S)T: Executing shutdown - current time %s:%s is within shutdown window for %s\n' -1 "$current_hour" "$current_minute" "$day_name"
    logger -t day-specific-shutdown "Executing scheduled shutdown at $(printf '%(%Y-%m-%d %H:%M:%S)T' -1)"

    # Night lockdown instead of power-off, where setup_night_lockdown.sh ran:
    # the main PC is a 24/7 home server (Gitea, the Caddy TLS edge, the personal
    # website, Open WebUI, Joplin, dufs, ollama, dnsmasq, wg-quick@wg0, nftables,
    # sshd), and powering off took every server down with it. The lockdown action
    # tears down the user GUI and masks the TTY login surface so the machine is
    # unusable from the keyboard, while all servers keep running. The morning
    # unlock (night-lockdown-unlock.timer) restores the desktop at 05:00, so the
    # old rtcwake/hibernate wake-for-alarm path is no longer needed -- the machine
    # simply stays on all night. DRY_RUN passes through so
    # `DRY_RUN=1 day-specific-shutdown-check.sh` exercises the path without locking.
    #
    # A PC without the lockdown serves nobody, so it powers off. Calling the
    # missing script would fail with exit 127 every minute and leave it on all
    # night.
    if [[ -x $LOCK_SCRIPT ]]; then
        logger -t day-specific-shutdown "Entering night lockdown (servers stay up) via $LOCK_SCRIPT"
        DRY_RUN="${DRY_RUN:-}" "$LOCK_SCRIPT"
    elif [[ -n "${DRY_RUN:-}" ]]; then
        printf 'DRY_RUN: no night lockdown on this PC (%s) - would power off\n' "$LOCK_SCRIPT"
    else
        logger -t day-specific-shutdown "No night lockdown on this PC ($LOCK_SCRIPT) - powering off"
        systemctl poweroff
    fi
else
    lift_if_locked
    if [[ -n "${DRY_RUN:-}" ]]; then
        # Only a dry run reports the quiet path; the per-minute timer must not.
        printf '%(%Y-%m-%d %H:%M:%S)T: Skipping shutdown - not within shutdown window for %s (current: %s:%s)\n' -1 "$day_name" "$current_hour" "$current_minute"
    fi
fi
