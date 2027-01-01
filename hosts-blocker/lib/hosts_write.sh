#!/usr/bin/env bash
# lib/hosts_write.sh — write /etc/hosts.
#
# The cached upstream list, then the exceptions we comment back out, then our
# own blocking entries as one ~320-line quoted heredoc, then the permissions
# and the immutable attribute. The heredoc is a single unit: splitting its
# interior would change the file this produces. Sourced by install.sh.

# Write /etc/hosts: the cached upstream list, the per-site exceptions we
# comment back out, then our own blocking entries, and finally the
# permissions and immutable attribute.
#
# The custom entries are one ~320-line quoted heredoc and move as a single
# unit; splitting its interior would change the file this writes.
# The custom blocking entries, as data beside this lib rather than inline.
CUSTOM_ENTRIES_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/custom_entries.hosts"
IPV6_PAIRS_AWK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hosts_ipv6_pairs.awk"

# Print FILE with a ":: domain" line after every live "0.0.0.0 domain" block
# that lacks one. Without it an AAAA lookup for an upstream-only block falls
# through to DNS and the site loads over IPv6. Shared with
# generate_hosts_file.sh so the LAN feed and /etc/hosts cannot drift.
pair_ipv6_blocks() {
	awk -f "$IPV6_PAIRS_AWK" "$1" "$1"
}

# The private list of names that stay free, and the pass that frees them.
# shellcheck source=hosts_unblock.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/hosts_unblock.sh"

# Built here, then renamed over /etc/hosts in one step. Editing /etc/hosts in
# place meant a ~1 s window on every run where the raw upstream list -- with
# facebook.com and friends still blocked -- was live, and a browser that
# resolved a name in that window kept the 0.0.0.0 answer in its DNS cache
# (measured 2026-09-18: Chrome hung on facebook.com/login for a minute after
# each run). The rename is atomic, so resolvers only ever see a finished file.
HOSTS_STAGING="/etc/.hosts.staging"

write_hosts_file() {
	# Build the new file beside its destination (same filesystem, so the
	# final mv is a rename).
	echo "Building the new hosts file at $HOSTS_STAGING..."
	echo "Freeing the sites on the private unblock list..."
	unblock_listed "$LOCAL_CACHE" | sudo tee "$HOSTS_STAGING" >/dev/null
	if [[ "${PIPESTATUS[*]}" != "0 0" ]]; then
		echo "ERROR: could not apply the unblock list" >&2
		sudo rm -f "$HOSTS_STAGING"
		return 1
	fi

	# Add custom entries for YouTube and Discord
	echo "Adding custom entries for YouTube and Discord..."
	tee -a "$HOSTS_STAGING" >/dev/null <"$CUSTOM_ENTRIES_FILE"

	# Block every entry over IPv6 too. Fail closed: no pairs, no swap.
	echo "Adding :: twins for IPv4-only blocks..."
	if ! pair_ipv6_blocks "$HOSTS_STAGING" | sudo tee "$HOSTS_STAGING.v6" >/dev/null; then
		echo "ERROR: could not add the IPv6 blocks" >&2
		sudo rm -f "$HOSTS_STAGING" "$HOSTS_STAGING.v6"
		return 1
	fi
	sudo mv -f "$HOSTS_STAGING.v6" "$HOSTS_STAGING"

	verify_unblocks "$HOSTS_STAGING" || {
		sudo rm -f "$HOSTS_STAGING"
		return 1
	}

	# Readable by all, writable only by root; then swap it in atomically.
	sudo chmod 644 "$HOSTS_STAGING"
	sudo mv -f "$HOSTS_STAGING" /etc/hosts

	# Make the file immutable and append-only for maximum protection
	sudo chattr +ia /etc/hosts
}
