#!/usr/bin/env bash
# Tests for which domains the hosts build blocks and which it unblocks.
#
# private-site.com and delio.com.pl were on the unblock list; kuhy moved them to
# the block side (2026-11-20). Two checks keep them there:
#   1. generate_hosts_file.sh, run on a fixture upstream list, must emit live
#      0.0.0.0 (and :: for loverslab) lines for them, while the remaining
#      unblocks (facebook, private-site) stay commented out.
#   2. No unblock path names them: the seds in lib/hosts_write.sh and
#      generate_hosts_file.sh, install.sh's PROTECTED_UNBLOCK_LIST, and
#      UNBLOCK_VERIFY_DOMAINS.
# delio.com.pl is also a custom entry appended after the seds, so check 1
# passes for it either way; check 2 is what catches a delio unblock.
#
# Nothing here touches /etc or the network: the cache is a fixture and curl is
# a shim that always fails.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd)"

# shellcheck source=hosts_harness.sh
. "${SCRIPT_DIR}/hosts_harness.sh"
# shellcheck source=../hosts_write.sh
. "${REPO_ROOT}/lib/hosts_write.sh"
# shellcheck source=../hosts_protect_unblock.sh
. "${REPO_ROOT}/lib/hosts_protect_unblock.sh"

readonly BLOCKED=(private-site.com www.private-site.com cdn.private-site.com static.private-site.com delio.com.pl www.delio.com.pl
	# Lookalikes of a listed name must stay blocked.
	not-free-one.example notfree-one.example free-one.example.evil.test free-one.test)
readonly V6_BLOCKED=(private-site.com www.private-site.com cdn.private-site.com static.private-site.com delio.com.pl)
# The real list is private, so the tests use made-up names.
readonly STILL_UNBLOCKED=(free-one.example www.free-one.example a.b.free-one.example cdn.free-two.example)
stage_script x.com -- free-one.example free-two.example

printf '#!/usr/bin/env bash\nexit 22\n' >"${FAKE_BIN}/curl"
chmod +x "${FAKE_BIN}/curl"

readonly CACHE="${TEST_TMPDIR}/stevenblack.cache"
readonly OUT="${TEST_TMPDIR}/generated.hosts"
{
	echo '# Title: StevenBlack/hosts (fixture)'
	for d in "${BLOCKED[@]}" "${STILL_UNBLOCKED[@]}" filler.example; do
		echo "0.0.0.0 $d"
	done
} >"$CACHE"

echo "generate_hosts_file.sh: blocks private-site and delio, keeps other unblocks"
if HOSTS_CACHE="$CACHE" bash "${REPO_ROOT}/generate_hosts_file.sh" "$OUT" >/dev/null 2>"${TEST_TMPDIR}/gen.err"; then
	_t_pass "generator exits 0"
else
	_t_fail "generator exits 0 ($(tail -3 "${TEST_TMPDIR}/gen.err"))"
fi
for d in "${BLOCKED[@]}"; do
	if grep -qxF "0.0.0.0 $d" "$OUT"; then _t_pass "0.0.0.0 $d"; else _t_fail "0.0.0.0 $d missing"; fi
done
# An IPv4-only entry lets the AAAA lookup fall through to DNS, so the site
# still loads over IPv6 unless a :: line blocks it too.
for d in "${V6_BLOCKED[@]}"; do
	if grep -qxF ":: $d" "$OUT"; then _t_pass ":: $d"; else _t_fail ":: $d missing (IPv6 leak)"; fi
done
for d in "${STILL_UNBLOCKED[@]}"; do
	if grep -qxF "0.0.0.0 $d" "$OUT"; then _t_fail "$d must stay unblocked"; else _t_pass "$d still unblocked"; fi
done

echo "no unblock path names private-site or delio"
for f in lib/hosts_write.sh generate_hosts_file.sh; do
	hits="$(grep -nE '^[[:space:]]*(sudo )?sed .*(private-site|delio)' "${REPO_ROOT}/$f" || true)"
	_t_eq "" "$hits" "no unblock sed in $f"
done

echo "verify_unblocks fails on a listed name that is still blocked"
printf '0.0.0.0 www.free-two.example\n' >"${TEST_TMPDIR}/live.hosts"
_still_blocked() { verify_unblocks "${TEST_TMPDIR}/live.hosts" >/dev/null 2>&1; }
_t_blocks _still_blocked "a live block of a listed name fails"
printf '0.0.0.0 not-free-two.example\n' >"${TEST_TMPDIR}/live.hosts"
_t_allows _still_blocked "a live block of a lookalike passes"

echo "the generator stops when a list this machine had is gone"
rm -f "${HOSTS_UNBLOCK_FILE}"
stage_unblock_state free-one.example
_generate() { HOSTS_CACHE="$CACHE" bash "${REPO_ROOT}/generate_hosts_file.sh" "$OUT" >/dev/null 2>&1; }
_t_blocks _generate "a vanished list fails the feed"

echo "the real list stays out of git"
_ignored() { git -C "${REPO_ROOT}" check-ignore -q unblock_entries.local; }
_t_allows _ignored "git ignores unblock_entries.local"
_t_eq "" "$(git -C "${REPO_ROOT}" ls-files 'unblock_entries.local*')" "git does not track it"

_t_summary
