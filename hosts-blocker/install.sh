#!/bin/bash

# Re-run with sudo if not root
if [[ $EUID -ne 0 ]]; then
  exec sudo -E bash "$0" "$@"
fi

# Options
# Default: do NOT flush DNS caches unless explicitly requested
FLUSH_DNS=0

# Parse CLI flags
for arg in "$@"; do
  case "$arg" in
    --flush-dns)
      FLUSH_DNS=1
      ;;
    --no-flush-dns)
      FLUSH_DNS=0
      ;;
    -h | --help)
      echo "Usage: $0 [--flush-dns|--no-flush-dns]"
      exit 0
      ;;
  esac
done

# ============================================================================
# CUSTOM ENTRIES PROTECTION MECHANISM
# ============================================================================
# This prevents easy removal of custom blocked entries by requiring that:
# 1. New installation has AT LEAST as many custom entries as before, OR
# 2. Any removed entries are replaced by NEW entries not previously blocked
# If neither condition is met, installation is blocked.
# ============================================================================

CUSTOM_ENTRIES_STATE_FILE="/etc/hosts.custom-entries.state"

# Extract custom blocked entries from a hosts file or heredoc section
# Returns only the "0.0.0.0 domain.com" lines (normalized, sorted, unique)
extract_custom_entries_from_script() {
  # Extract entries from the heredoc in this script (between EOF markers after "Custom blocking entries")
  local script_path="$1"
  sed -n '/^# Custom blocking entries$/,/^EOF$/p' "$script_path" |
    grep -E '^0\.0\.0\.0[[:space:]]+' |
    awk '{print $2}' |
    sort -u
}

# Extract custom entries from the current /etc/hosts (entries after "# Custom blocking entries" marker)
extract_custom_entries_from_hosts() {
  local hosts_file="$1"
  if [[ ! -f $hosts_file ]]; then
    return
  fi
  sed -n '/^# Custom blocking entries$/,$p' "$hosts_file" |
    grep -E '^0\.0\.0\.0[[:space:]]+' |
    awk '{print $2}' |
    sort -u
}

# Load previously saved custom entries state
load_saved_custom_entries() {
  if [[ -f $CUSTOM_ENTRIES_STATE_FILE ]]; then
    sort -u "$CUSTOM_ENTRIES_STATE_FILE"
  fi
}

# Save current custom entries to state file
save_custom_entries_state() {
  local entries="$1"
  echo "$entries" | sort -u > "$CUSTOM_ENTRIES_STATE_FILE"
  chmod 644 "$CUSTOM_ENTRIES_STATE_FILE"
  chattr +i "$CUSTOM_ENTRIES_STATE_FILE" 2> /dev/null || true
}

# Helper function to count non-empty lines
count_lines() {
  local input="$1"
  if [[ -z $input ]]; then
    echo 0
  else
    echo "$input" | grep -c . 2> /dev/null || echo 0
  fi
}

# Main protection check
check_custom_entries_protection() {
  local script_path
  script_path="$(readlink -f "$0")"

  # Get new entries from the script's heredoc
  local new_entries
  new_entries=$(extract_custom_entries_from_script "$script_path")
  local new_count
  new_count=$(count_lines "$new_entries")

  # Get saved/existing entries (prefer state file, fall back to current /etc/hosts)
  local saved_entries
  saved_entries=$(load_saved_custom_entries)
  if [[ -z $saved_entries ]]; then
    # First run or state file missing - extract from current /etc/hosts if it has our marker
    saved_entries=$(extract_custom_entries_from_hosts "/etc/hosts")
  fi
  local saved_count
  saved_count=$(count_lines "$saved_entries")

  # If no saved state exists, this is first installation - allow it
  if [[ $saved_count -eq 0 ]]; then
    echo "ℹ️  First installation detected - no protection check needed."
    return 0
  fi

  # Find entries that were removed
  local removed_entries
  removed_entries=$(comm -23 <(echo "$saved_entries") <(echo "$new_entries"))
  local removed_count
  removed_count=$(count_lines "$removed_entries")

  # Find entries that are new
  local added_entries
  added_entries=$(comm -13 <(echo "$saved_entries") <(echo "$new_entries"))
  local added_count
  added_count=$(count_lines "$added_entries")

  echo ""
  echo "📊 Custom Entries Protection Check:"
  echo "   Previously blocked: $saved_count entries"
  echo "   Currently in script: $new_count entries"
  echo "   Removed: $removed_count | Added: $added_count"

  # RULE 1: No entries removed - always OK
  if [[ $removed_count -eq 0 ]]; then
    echo "   ✅ No entries removed - protection check passed."
    return 0
  fi

  # RULE 2: Entries were removed - BLOCK INSTALLATION
  echo ""
  echo "============================================================"
  echo "  ❌ INSTALLATION BLOCKED - CUSTOM ENTRIES REMOVED"
  echo "============================================================"
  echo ""
  echo "You are attempting to REMOVE the following blocked entries:"
  while IFS= read -r entry; do
    echo "  - $entry"
  done <<< "$removed_entries"
  echo ""
  echo "This is NOT allowed. The only way to unblock sites is to:"
  echo ""
  echo "  1. Manually edit /etc/hosts (requires removing chattr protection)"
  echo "  2. Delete the state file /etc/hosts.custom-entries.state"
  echo "     (also protected with chattr)"
  echo ""
  echo "These manual steps are intentionally difficult to prevent"
  echo "impulsive unblocking. If you really need to unblock something,"
  echo "you'll have to work for it."
  echo ""
  return 1
}

# Run the protection check
if ! check_custom_entries_protection; then
  exit 1
fi

# Enable systemd-resolved
sudo systemctl enable systemd-resolved

# Remove all attributes from /etc/hosts to allow modifications
sudo chattr -i -a /etc/hosts 2> /dev/null || true

# Source and local cache configuration
URL="https://raw.githubusercontent.com/StevenBlack/hosts/master/alternates/fakenews-gambling-porn-social/hosts"
# Cache stores the RAW upstream file (without our custom modifications)
LOCAL_CACHE="/etc/hosts.stevenblack"

# Helpers
extract_date_epoch_from_file() {
  # Grep "# Date:" line and convert to epoch seconds (UTC)
  local f="$1"
  local line
  line=$(grep -m1 '^# Date:' "$f" 2> /dev/null | sed -E 's/^# Date:[[:space:]]*(.*)[[:space:]]*\(UTC\).*/\1 UTC/')
  if [[ -n $line ]]; then
    date -u -d "$line" +%s 2> /dev/null || echo ""
  else
    echo ""
  fi
}

fetch_remote_header() {
  # Try to fetch only the first ~4KB using HTTP Range; fallback to piping to head
  local out="$1"
  if curl -LfsS --max-time 10 -H 'Range: bytes=0-4095' "$URL" -o "$out"; then
    return 0
  fi
  # Fallback – may download more, but we only keep first lines
  if curl -LfsS --max-time 10 "$URL" | head -n 20 > "$out"; then
    return 0
  fi
  return 1
}

download_remote_full_to() {
  local out="$1"
  curl -LfsS "$URL" -o "$out"
}

# Decide whether to use cache or update
TMP_REMOTE_HEAD=$(mktemp)
trap 'rm -f "$TMP_REMOTE_HEAD"' EXIT

REMOTE_AVAILABLE=0
if fetch_remote_header "$TMP_REMOTE_HEAD"; then
  REMOTE_AVAILABLE=1
fi

NEED_UPDATE=0

if [[ -f $LOCAL_CACHE ]]; then
  local_epoch=$(extract_date_epoch_from_file "$LOCAL_CACHE")
else
  local_epoch=""
fi

if [[ $REMOTE_AVAILABLE -eq 1 ]]; then
  remote_epoch=$(extract_date_epoch_from_file "$TMP_REMOTE_HEAD")
  if [[ -n $local_epoch && -n $remote_epoch && $local_epoch -ge $remote_epoch ]]; then
    echo "Using cached StevenBlack hosts (up-to-date)."
  else
    echo "Cached version is missing or outdated; downloading latest StevenBlack hosts..."
    NEED_UPDATE=1
  fi
else
  if [[ -f $LOCAL_CACHE ]]; then
    echo "No internet; using cached StevenBlack hosts."
  else
    echo "Error: No internet and no cached StevenBlack hosts found." >&2
    exit 1
  fi
fi

# Ensure we have a fresh cache if needed
if [[ $NEED_UPDATE -eq 1 ]]; then
  TMP_DL=$(mktemp)
  if download_remote_full_to "$TMP_DL"; then
    # Save raw upstream to cache
    sudo mv "$TMP_DL" "$LOCAL_CACHE"
    sudo chmod 644 "$LOCAL_CACHE"
    echo "Saved latest StevenBlack hosts to cache: $LOCAL_CACHE"
  else
    rm -f "$TMP_DL"
    echo "Error: Failed to download latest StevenBlack hosts." >&2
    exit 1
  fi
fi

# Install the base hosts from cache into /etc/hosts
echo "Installing base hosts from cache to /etc/hosts..."
sudo cp "$LOCAL_CACHE" /etc/hosts

# Comment out any private-site blocking entries from the downloaded file
echo "Allowing private-site by commenting out any blocking entries..."
sudo sed -i 's/^0\.0\.0\.0 private-site\.com/#0.0.0.0 private-site.com/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 www\.private-site\.com/#0.0.0.0 www.private-site.com/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 private-site\.org/#0.0.0.0 private-site.org/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 boards\.private-site\.org/#0.0.0.0 boards.private-site.org/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 sys\.private-site\.org/#0.0.0.0 sys.private-site.org/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 www\.private-site\.org/#0.0.0.0 www.private-site.org/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 www\.facebook\.com/#0.0.0.0 www.facebook.com/' /etc/hosts
sudo sed -i 's/^0\.0\.0\.0 messenger\.com/#0.0.0.0 messenger.com/' /etc/hosts

# Add custom entries for YouTube and Discord
echo "Adding custom entries for YouTube and Discord..."
tee -a /etc/hosts > /dev/null << 'EOF'

# Custom blocking entries
# YouTube
0.0.0.0 youtube.com
0.0.0.0 www.youtube.com
0.0.0.0 m.youtube.com
0.0.0.0 youtu.be
0.0.0.0 youtube-nocookie.com
0.0.0.0 www.youtube-nocookie.com
0.0.0.0 youtubei.googleapis.com
0.0.0.0 youtube.googleapis.com
0.0.0.0 yt3.ggpht.com
0.0.0.0 ytimg.com
0.0.0.0 i.ytimg.com
0.0.0.0 s.ytimg.com
0.0.0.0 i9.ytimg.com
0.0.0.0 googlevideo.com
0.0.0.0 r1---sn-4g5e6nls.googlevideo.com
0.0.0.0 r1---sn-4g5lne7s.googlevideo.com

# Steam Store

# Discord (selective blocking - media only, voice chat allowed)
0.0.0.0 cdn.discordapp.com
0.0.0.0 media.discordapp.net
0.0.0.0 images-ext-1.discordapp.net
0.0.0.0 images-ext-2.discordapp.net
0.0.0.0 attachments-1.discordapp.net
0.0.0.0 attachments-2.discordapp.net
0.0.0.0 tenor.com
0.0.0.0 giphy.com

# Food Delivery Services
# Polish services
0.0.0.0 pyszne.pl
0.0.0.0 www.pyszne.pl
0.0.0.0 m.pyszne.pl
0.0.0.0 glovo.com
0.0.0.0 www.glovo.com
0.0.0.0 m.glovo.com
0.0.0.0 bolt.eu
0.0.0.0 food.bolt.eu
0.0.0.0 woltwojta.pl
0.0.0.0 www.woltwojta.pl
0.0.0.0 wolt.com
0.0.0.0 www.wolt.com
0.0.0.0 m.wolt.com

# International services
0.0.0.0 ubereats.com
0.0.0.0 www.ubereats.com
0.0.0.0 m.ubereats.com
0.0.0.0 uber.com
0.0.0.0 www.uber.com
0.0.0.0 m.uber.com
0.0.0.0 deliveroo.com
0.0.0.0 www.deliveroo.com
0.0.0.0 m.deliveroo.com
0.0.0.0 deliveroo.co.uk
0.0.0.0 www.deliveroo.co.uk
0.0.0.0 foodpanda.com
0.0.0.0 www.foodpanda.com
0.0.0.0 m.foodpanda.com
0.0.0.0 grubhub.com
0.0.0.0 www.grubhub.com
0.0.0.0 m.grubhub.com
0.0.0.0 doordash.com
0.0.0.0 www.doordash.com
0.0.0.0 m.doordash.com
0.0.0.0 justeat.com
0.0.0.0 www.justeat.com
0.0.0.0 m.justeat.com
0.0.0.0 justeat.co.uk
0.0.0.0 www.justeat.co.uk
0.0.0.0 postmates.com
0.0.0.0 www.postmates.com
0.0.0.0 seamless.com
0.0.0.0 www.seamless.com
0.0.0.0 menulog.com.au
0.0.0.0 www.menulog.com.au
0.0.0.0 delivery.com
0.0.0.0 www.delivery.com

# Fast food chain apps and websites
0.0.0.0 mcdonalds.com
0.0.0.0 www.mcdonalds.com
0.0.0.0 m.mcdonalds.com
0.0.0.0 mcdonalds.pl
0.0.0.0 www.mcdonalds.pl
0.0.0.0 kfc.com
0.0.0.0 www.kfc.com
0.0.0.0 m.kfc.com
0.0.0.0 kfc.pl
0.0.0.0 www.kfc.pl
0.0.0.0 burgerking.com
0.0.0.0 www.burgerking.com
0.0.0.0 m.burgerking.com
0.0.0.0 burgerking.pl
0.0.0.0 www.burgerking.pl
0.0.0.0 pizzahut.com
0.0.0.0 www.pizzahut.com
0.0.0.0 m.pizzahut.com
0.0.0.0 pizzahut.pl
0.0.0.0 www.pizzahut.pl
0.0.0.0 dominos.com
0.0.0.0 www.dominos.com
0.0.0.0 m.dominos.com
0.0.0.0 dominos.pl
0.0.0.0 www.dominos.pl
0.0.0.0 subway.com
0.0.0.0 www.subway.com
0.0.0.0 m.subway.com
0.0.0.0 subway.pl
0.0.0.0 www.subway.pl
EOF

# Set proper permissions (readable by all, writable only by root)
sudo chmod 644 /etc/hosts

# Make the file immutable (prevents deletion, renaming, and most modifications)
sudo chattr +i /etc/hosts

# Also set append-only attribute as additional protection
# Note: This requires removing immutable first, then setting both
sudo chattr -i /etc/hosts
sudo chattr +a /etc/hosts

# ============================================================================
# SAVE CUSTOM ENTRIES STATE FOR FUTURE PROTECTION CHECKS
# ============================================================================
echo "Saving custom entries state for protection mechanism..."
script_path="$(readlink -f "$0")"
current_custom_entries=$(extract_custom_entries_from_script "$script_path")
# Remove immutable from state file if it exists
chattr -i "$CUSTOM_ENTRIES_STATE_FILE" 2> /dev/null || true
save_custom_entries_state "$current_custom_entries"
echo "✅ Custom entries state saved to $CUSTOM_ENTRIES_STATE_FILE"

# Optionally flush DNS caches
if [[ $FLUSH_DNS -eq 1 ]]; then
  echo "Flushing DNS caches..."
  sudo systemd-resolve --flush-caches
  sudo systemctl restart NetworkManager.service
else
  echo "DNS cache flush skipped (use --flush-dns to enable)."
fi

echo ""
echo "✅ Installation complete!"
echo "   Custom entries protection is now active."
echo "   Removing blocked entries from the script will be blocked."
