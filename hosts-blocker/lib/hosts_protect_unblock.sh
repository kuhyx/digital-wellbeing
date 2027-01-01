#!/usr/bin/env bash
# lib/hosts_protect_unblock.sh — the anti-tamper guard on the UNBLOCK list.
#
# The mirror of hosts_protect_custom.sh: it refuses the install when the
# whitelist has GROWN, so domains cannot be quietly un-blocked. Sourced by
# install.sh.

# shellcheck source=hosts_unblock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hosts_unblock.sh"

# Save current unblock entries to immutable state file
save_unblock_entries_state() {
	local entries="$1"
	chattr -i "$UNBLOCK_STATE_FILE" 2>/dev/null || true
	echo "$entries" | sort -u >"$UNBLOCK_STATE_FILE"
	chmod 644 "$UNBLOCK_STATE_FILE"
	chattr +i "$UNBLOCK_STATE_FILE" 2>/dev/null || true
}

# Block installation if the unblock list has grown (more sites being whitelisted)
check_unblock_entries_protection() {
	require_unblock_list || return 1

	local new_entries
	new_entries=$(read_unblock_entries) || return 1
	local new_count
	new_count=$(count_lines "$new_entries")

	if [[ ! -f $UNBLOCK_STATE_FILE ]]; then
		echo "ℹ️  First unblock-list run — no protection check needed."
		return 0
	fi

	local saved_entries
	saved_entries=$(sort -u "$UNBLOCK_STATE_FILE")
	local saved_count
	saved_count=$(count_lines "$saved_entries")

	# Entries added since last install
	local added_entries
	added_entries=$(comm -13 <(echo "$saved_entries") <(echo "$new_entries"))
	local added_count
	added_count=$(count_lines "$added_entries")

	echo ""
	echo "📊 Unblock Entries Protection Check:"
	echo "   Previously whitelisted: $saved_count domains"
	echo "   Currently on the list:  $new_count domains"
	echo "   Newly added: $added_count"

	if [[ $added_count -eq 0 ]]; then
		echo "   ✅ No new unblocks — protection check passed."
		return 0
	fi

	echo ""
	echo "============================================================"
	echo "  ❌ INSTALLATION BLOCKED — NEW UNBLOCK ENTRIES DETECTED"
	echo "============================================================"
	echo ""
	echo "You are attempting to WHITELIST these additional domains:"
	while IFS= read -r entry; do
		echo "  + $entry"
	done <<<"$added_entries"
	echo ""
	echo "To proceed, manually delete the state file first:"
	echo "  sudo chattr -i $UNBLOCK_STATE_FILE && sudo rm $UNBLOCK_STATE_FILE"
	echo ""
	return 1
}
