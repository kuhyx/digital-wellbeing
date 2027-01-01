#!/usr/bin/env bash
# lib/hosts_current.sh — is /etc/hosts already what this run would write?
#
# The browser wrapper runs install.sh before every start, and a link opened in
# a running browser is a start too. Each run took the guard down, rebuilt the
# ~9 MB file from scratch and put the guard back: 11 s per link (measured
# 2026-12-24), nearly always to write the same bytes again.
#
# A full run now leaves a stamp: the hashes of everything the file is built
# from and of what came out. A --cached-only run skips the rebuild only while
# all of it still matches AND the guard is up. Anything else (an edited list or
# script, a new feed, a tampered /etc/hosts, a stopped guard, no stamp) gets
# the full run, and so does every run without --cached-only (the hourly timer).
# Sourced by install.sh, which sets HOSTS_FILE and HOSTS_STAMP_FILE.

# Hash the code and lists under ROOT that decide what gets written. install.sh
# takes this BEFORE it reads any list: an edit made during the run then
# differs from the stamp and the next run rebuilds.
hosts_source_hashes() {
	local root="$1" private=()
	# Private and untracked, so a fresh machine has none: absent is a state too.
	[[ -e $root/unblock_entries.local ]] && private=("$root/unblock_entries.local")
	sha256sum -- "$root/install.sh" "$root/custom_entries.hosts" "${private[@]}" \
		"$root"/lib/*.sh "$root"/lib/*.awk "$root"/guard/plugins/*.sh 2>/dev/null
}

# Hash the results: the hosts file and the baselines of the protection checks.
hosts_result_hashes() {
	sha256sum -- "$HOSTS_FILE" "$CUSTOM_ENTRIES_STATE_FILE" "$UNBLOCK_STATE_FILE" 2>/dev/null
}

# True only when every layer that restart_hosts_guard puts up is up.
hosts_guard_is_up() {
	local attrs options name states
	attrs="$(lsattr -d "$HOSTS_FILE" 2>/dev/null)" || return 1
	[[ ${attrs%% *} == *i* ]] || return 1

	options="$(findmnt -n -o OPTIONS --mountpoint "$HOSTS_FILE" 2>/dev/null | tail -n 1)"
	[[ ",$options," == *,ro,* ]] || return 1

	for name in "${GUARD_SETUP_INSTANCES[@]}"; do
		guard_setup_registered "$name" || return 1
	done

	# is-active exits 0 when ANY of its units is active, so compare the words.
	states="$(systemctl is-active guard-file@hosts.path guard-bind-mount@hosts.service 2>/dev/null | sort -u)"
	[[ $states == active ]]
}

# hosts_install_is_current SOURCE_HASHES: true when a rebuild would change
# nothing. Any hash that cannot be taken counts as a change.
hosts_install_is_current() {
	local sources="$1" cache results
	[[ -n $sources && -s $HOSTS_STAMP_FILE ]] || return 1
	cache="$(sha256sum -- "$LOCAL_CACHE" 2>/dev/null)" || return 1
	results="$(hosts_result_hashes)" || return 1
	[[ "$(cat "$HOSTS_STAMP_FILE")" == "$sources"$'\n'"$cache"$'\n'"$results" ]] || return 1
	hosts_guard_is_up
}

# save_hosts_stamp SOURCE_HASHES CACHE_HASH: record a finished full run. With
# a hash missing there is no stamp, so the next run rebuilds.
save_hosts_stamp() {
	local sources="$1" cache="$2" results
	rm -f -- "$HOSTS_STAMP_FILE"
	[[ -n $sources && -n $cache ]] || return 0
	results="$(hosts_result_hashes)" || return 0
	printf '%s\n' "$sources" "$cache" "$results" >"$HOSTS_STAMP_FILE.new" &&
		mv -f -- "$HOSTS_STAMP_FILE.new" "$HOSTS_STAMP_FILE"
}
