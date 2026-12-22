// Turns the visitor's input into the files to download. Pure: no page, no
// storage, so test/site/config_test.mjs runs it under node.
(function (root) {
  'use strict';

  const DAYS = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  const BEGIN = '# >>> my block list >>>';
  const END = '# <<< my block list <<<';
  const LOCAL = /^(localhost(\.localdomain)?|local|broadcasthost|ip6-.*)$/;
  const NAME = /^(?=.{4,253}$)([a-z0-9_]([a-z0-9_-]{0,61}[a-z0-9_])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{2,59})$/;

  // Names from typed lines, links or hosts lines; the rest is counted. Only
  // characters of NAME reach a script, so no input can run a command.
  function parseDomains(text) {
    const found = new Set();
    let rejected = 0;
    for (const line of text.split('\n')) {
      let words = line.replace(/#.*/, '').trim().split(/\s+/).filter(Boolean);
      if (words.length > 1 && /^(0\.0\.0\.0|127\.0\.0\.1|::1?|[0-9a-f:]*:[0-9a-f:]*)$/i.test(words[0])) {
        words = words.slice(1);
      }
      for (const word of words) {
        let host = '';
        try {
          host = new URL(/^[a-z]+:\/\//i.test(word) ? word : 'http://' + word).hostname;
        } catch (e) { /* counted below */ }
        host = host.replace(/\.$/, '');
        if (NAME.test(host) && !LOCAL.test(host)) found.add(host);
        else if (!LOCAL.test(word) && !/^[\d.:]+$/.test(word)) rejected++;
      }
    }
    return { domains: [...found].sort(), rejected };
  }

  function hostsLines(domains, www) {
    const names = new Set();
    for (const d of domains) {
      names.add(d);
      if (www && !d.startsWith('www.')) names.add('www.' + d);
    }
    return [...names].sort().map((n) => `0.0.0.0 ${n}\n:: ${n}\n`).join('');
  }

  function blockScript(domains, www) {
    return `#!/bin/sh
# My block list. "sudo sh block-sites.sh" adds it, "... remove" takes it out.
set -eu
hosts=/etc/hosts
[ "$(id -u)" = 0 ] || { echo "Run it with sudo." >&2; exit 1; }
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
# Drop the old section, only when both of its marks are there.
if grep -qxF '${BEGIN}' "$hosts" && grep -qxF '${END}' "$hosts"; then
  awk '$0=="${BEGIN}"{skip=1} !skip{print} $0=="${END}"{skip=0}' "$hosts" >"$tmp"
else
  cat "$hosts" >"$tmp"
fi
if [ "\${1:-}" != remove ]; then
  cat >>"$tmp" <<'LIST'
${BEGIN}
${hostsLines(domains, www)}${END}
LIST
fi
cp "$hosts" "$hosts.before-block-list"
cat "$tmp" >"$hosts"
echo "Done. The old file is in $hosts.before-block-list"
`;
  }

  function minutes(clock) {
    const m = /^(\d\d):(\d\d)/.exec(clock || '');
    return m && +m[1] < 24 && +m[2] < 60 ? +m[1] * 60 + +m[2] : null;
  }

  // times: {MON: "23:00" or "" for a free day, ...}
  function timerConfig(times, wake) {
    return DAYS.map((d) => `${d}_MINUTES=${minutes(times[d]) ?? ''}`).join('\n') +
      `\nWAKE_MINUTES=${minutes(wake)}\n`;
  }

  // A time before the wake time is after midnight, on that day's morning.
  const CHECK = `#!/bin/bash
# Powers the PC off inside the window of /etc/bedtime-shutdown.conf.
set -eu
source "\${CONF:-/etc/bedtime-shutdown.conf}"
read -r day hour minute < <(date '+%u %H %M')
day=\${DAY:-$day}
now=\${NOW:-$((10#$hour * 60 + 10#$minute))}
names=(MON TUE WED THU FRI SAT SUN)
today=\${names[day - 1]}_MINUTES
yesterday=\${names[(day + 5) % 7]}_MINUTES
start=\${!today}
last=\${!yesterday}
inside=no
if [[ -n $start ]] && ((now >= start && (start >= WAKE_MINUTES || now < WAKE_MINUTES))); then inside=yes; fi
if [[ -n $last ]] && ((last >= WAKE_MINUTES && now < WAKE_MINUTES)); then inside=yes; fi
if [[ \${1:-} == preview ]]; then
  [[ $inside == yes ]] && echo "Right now it would power off." || echo "Right now it would do nothing."
  exit 0
fi
[[ $inside == yes ]] || exit 0
read -r up _ </proc/uptime
((\${up%.*} >= 300)) || exit 0
[[ -e /run/systemd/shutdown/scheduled ]] || shutdown -P +1 "Bedtime: the PC powers off in one minute."
`;

  function timerScript(times, wake) {
    const config = timerConfig(times, wake);
    return `#!/bin/bash
# My shutdown timer. sudo bash bedtime-shutdown.sh [remove] | bash ... preview
set -euo pipefail
conf=/etc/bedtime-shutdown.conf
check=/usr/local/bin/bedtime-shutdown-check
unit=/etc/systemd/system/bedtime-shutdown
config() {
  cat <<'CONFIG'
${config}CONFIG
}
checker() {
  cat <<'CHECKER'
${CHECK}CHECKER
}
case "\${1:-install}" in
  preview)
    CONF=<(config) bash <(checker) preview
    exit 0 ;;
  install | remove) ;;
  *) echo "Usage: $0 [install|remove|preview]" >&2; exit 1 ;;
esac
[[ $EUID == 0 ]] || { echo "Run it with sudo." >&2; exit 1; }
if [[ \${1:-} == remove ]]; then
  systemctl disable --now bedtime-shutdown.timer || true
  rm -f "$conf" "$check" "$unit.service" "$unit.timer"
  systemctl daemon-reload
  echo "Removed."
  exit 0
fi
config >"$conf"
checker >"$check"
chmod 755 "$check"
printf '[Unit]\\nDescription=Bedtime shutdown check\\n[Service]\\nType=oneshot\\nExecStart=%s\\n' "$check" >"$unit.service"
printf '[Unit]\\nDescription=Bedtime shutdown check each minute\\n[Timer]\\nOnCalendar=*:0/1\\nAccuracySec=1s\\n[Install]\\nWantedBy=timers.target\\n' >"$unit.timer"
systemctl daemon-reload
systemctl enable --now bedtime-shutdown.timer
echo "Installed. Change the times in $conf (minutes after midnight)."
`;
  }

  root.config = { DAYS, parseDomains, hostsLines, blockScript, timerConfig, timerScript, minutes };
})(typeof window === 'undefined' ? globalThis : window);
