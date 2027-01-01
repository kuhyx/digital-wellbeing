#!/usr/bin/env bash
# lib/hosts_unblock.sh — the list of names that stay free, and how it applies.
#
# The list is private: this repo is public, so the names live only in
# unblock_entries.local, which git ignores. Never write one of them into a
# tracked file, a test or a commit message. One domain per line, # starts a
# comment; a domain covers its subdomains and nothing else (a lookalike such as
# not-example.com or example.com.evil.net stays blocked).
# Sourced by hosts_write.sh and hosts_protect_unblock.sh.

HOSTS_UNBLOCK_FILE="${HOSTS_UNBLOCK_FILE:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/unblock_entries.local}"

# Fail when the list is gone from a machine that had one: going on would block
# every site on it without a word. With no saved state it is a fresh machine,
# where no list just means that nothing is freed.
require_unblock_list() {
	local state="${UNBLOCK_STATE_FILE:-/etc/hosts.unblock-entries.state}"
	[[ -r $HOSTS_UNBLOCK_FILE ]] && return 0
	if [[ -s $state ]]; then
		echo "ERROR: the private unblock list is missing: $HOSTS_UNBLOCK_FILE" >&2
		echo "       Restore it from the last install: cp $state $HOSTS_UNBLOCK_FILE" >&2
		return 1
	fi
	echo "WARNING: no unblock list at $HOSTS_UNBLOCK_FILE; no site is freed" >&2
}

# Print the listed domains, sorted and unique. A line that is not a full domain
# is an error: a bare "com" would free every .com name.
read_unblock_entries() {
	[[ -r $HOSTS_UNBLOCK_FILE ]] || return 0
	local entries bad
	entries="$(sed -E 's/#.*//; s/[[:space:]]+//g; /^$/d' "$HOSTS_UNBLOCK_FILE" | sort -u)"
	bad="$(grep -vE '^[a-zA-Z0-9_-]+(\.[a-zA-Z0-9_-]+)+$' <<<"$entries" | sed '/^$/d' || true)"
	if [[ -n $bad ]]; then
		echo "ERROR: not a domain in $HOSTS_UNBLOCK_FILE: $(head -3 <<<"$bad" | tr '\n' ' ')" >&2
		return 1
	fi
	[[ -z $entries ]] || printf '%s\n' "$entries"
}

# Print hosts FILE with the blocks of every listed domain and its subdomains
# commented out.
unblock_listed() {
	local entries
	entries="$(read_unblock_entries)" || return 1
	UNBLOCK_ENTRIES="$entries" awk '
		BEGIN {
			n = split(ENVIRON["UNBLOCK_ENTRIES"], list, "\n")
			for (i = 1; i <= n; i++) if (list[i] != "") free[list[i]] = 1
		}
		$1 == "0.0.0.0" || $1 == "::" {
			for (d = $2; ; d = substr(d, dot + 1)) {
				if (d in free) { $0 = "#" $0; break }
				if (!(dot = index(d, "."))) break
			}
		}
		{ print }
	' "$1"
}

# A live entry for a listed domain means the unblock silently failed
# (2026-09-18: every edit lost to a still-mounted /etc/hosts) -- fail the run
# rather than snapshot that file.
verify_unblocks() {
	local file="${1:-/etc/hosts}" entries domain count=0 live=0
	entries="$(read_unblock_entries)" || return 1
	while IFS= read -r domain; do
		[[ -n $domain ]] || continue
		count=$((count + 1))
		if grep -qE "^(0\.0\.0\.0|::)[[:space:]]+([a-zA-Z0-9._-]+\.)?${domain//./\\.}([[:space:]]|$)" "$file"; then
			echo "ERROR: $domain is still blocked in $file after the unblock pass" >&2
			live=1
		fi
	done <<<"$entries"
	if ((live)); then
		echo "ERROR: unblock pass did not take (is /etc/hosts still a mountpoint?)" >&2
		return 1
	fi
	echo "Unblock pass verified: ${count} domains resolvable."
}
