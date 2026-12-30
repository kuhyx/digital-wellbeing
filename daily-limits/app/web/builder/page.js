'use strict';
const $ = (id) => document.getElementById(id);
const get = (k, fallback) => {
  try { return JSON.parse(localStorage.getItem(k)) ?? fallback; } catch (e) { return fallback; }
};
const put = (k, v) => localStorage.setItem(k, JSON.stringify(v));

function download(name, text) {
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([text], { type: 'text/plain' }));
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 1000);
}

function show() {
  const id = ['block', 'timer', 'day'].includes(location.hash.slice(1)) ? location.hash.slice(1) : 'block';
  for (const s of document.querySelectorAll('section')) s.hidden = s.id !== id;
  for (const a of document.querySelectorAll('nav a')) {
    if (a.hash === '#' + id) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  }
}
addEventListener('hashchange', show);
show();

// Block list
const saved = get('block', { text: '', www: true });
$('domains').value = saved.text;
$('www').checked = saved.www;
function block() {
  const { domains, rejected } = config.parseDomains($('domains').value);
  const www = $('www').checked;
  put('block', { text: $('domains').value, www });
  $('count').textContent = `⛔ ${domains.length}` + (rejected ? ` · ⚠ ${rejected}` : '');
  $('hosts').textContent = config.hostsLines(domains, www);
  $('dl-block').disabled = $('dl-lines').disabled = !domains.length;
  return { domains, www };
}
$('domains').oninput = $('www').onchange = block;
$('import').onchange = async (e) => {
  const file = e.target.files[0];
  if (!file) return;
  $('domains').value = [$('domains').value.trim(), (await file.text()).trim()].filter(Boolean).join('\n');
  e.target.value = '';
  block();
};
$('dl-block').onclick = () => { const b = block(); download('block-sites.sh', config.blockScript(b.domains, b.www)); };
$('dl-lines').onclick = () => { const b = block(); download('hosts-lines.txt', config.hostsLines(b.domains, b.www)); };
block();

// Shutdown timer
const NAMES = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
const timer = get('timer', { times: {}, on: {}, wake: '06:00' });
$('wake').value = timer.wake;
config.DAYS.forEach((d, i) => {
  const row = document.createElement('div');
  row.className = 'day';
  row.innerHTML = `<label><input type="checkbox" id="on-${d}"> ${NAMES[i]}</label>` +
    `<input type="time" id="at-${d}" aria-label="${NAMES[i]} shutdown time">`;
  $('days').append(row);
  $('on-' + d).checked = timer.on[d] ?? true;
  $('at-' + d).value = timer.times[d] ?? (i === 4 || i === 5 ? '00:00' : '23:00');
});
function timerInput() {
  const times = {}, on = {}, all = {};
  for (const d of config.DAYS) {
    all[d] = $('at-' + d).value;
    on[d] = $('on-' + d).checked;
    $('at-' + d).disabled = !on[d];
    times[d] = on[d] ? all[d] : '';
  }
  const wake = $('wake').value;
  put('timer', { times: all, on, wake });
  const problem = config.minutes(wake) === null || config.DAYS.some((d) => on[d] && config.minutes(times[d]) === null)
    ? '⚠ Time?'
    : !config.DAYS.some((d) => on[d]) ? '⚠ Day?' : '';
  $('timer-note').textContent = problem ||
    (config.minutes(wake) > 12 * 60 ? `⚠ ☀ ${wake} > 12:00` : '');
  $('dl-timer').disabled = !!problem;
  $('script').textContent = problem ? '' : config.timerConfig(times, wake);
  return { times, wake };
}
$('timer').oninput = $('timer').onchange = timerInput;
$('dl-timer').onclick = () => { const t = timerInput(); download('bedtime-shutdown.sh', config.timerScript(t.times, t.wake)); };
timerInput();

// The lock, played in this page only: the warning, then the powered-off PC.
let lockTick;
$('show-lock').onclick = () => {
  const i = config.DAYS.findIndex((d) => $('on-' + d).checked && $('at-' + d).value);
  const at = i < 0 ? '23:00' : $('at-' + config.DAYS[i]).value;
  let left = 5;
  const warn = () => {
    $('lock-title').textContent = '⏻ 1 min';
    $('lock-text').textContent = `💾 ${NAMES[Math.max(i, 0)]} ${at} · ${left} s`;
  };
  warn();
  $('lock').showModal();
  lockTick = setInterval(() => {
    if (--left > 0) return warn();
    clearInterval(lockTick);
    $('lock-title').textContent = '⏻ Off';
    $('lock-text').textContent = `↻ < ${$('wake').value || '06:00'} → 5 min → ⏻`;
  }, 1000);
};
$('lock-close').onclick = () => $('lock').close();
$('lock').onclose = () => clearInterval(lockTick);
addEventListener('hashchange', () => $('lock').close());

// Demo day: read by the app (lib/site/demo_day.dart).
const now = new Date();
const today = [now.getFullYear(), now.getMonth() + 1, now.getDate()].map((n) => String(n).padStart(2, '0')).join('-');
let day = get('demo_day', {});
if (day.day !== today) day = { day: today, done: ['reading'], used: 40 };
for (const [name, label] of [['workout', 'Workout'], ['reading', 'Reading'], ['leetcode', 'Coding practice'], ['anki', 'Flashcards']]) {
  const l = document.createElement('label');
  l.innerHTML = `<input type="checkbox" value="${name}"> ${label}`;
  l.firstChild.checked = day.done.includes(name);
  $('tasks').append(l);
}
$('used').value = day.used;
$('save-day').onclick = () => {
  put('demo_day', {
    day: today,
    done: [...$('tasks').querySelectorAll(':checked')].map((c) => c.value),
    used: Math.max(0, Math.round(+$('used').value || 0)),
  });
  location.assign('../');
};
$('reset-day').onclick = () => {
  localStorage.removeItem('demo_day');
  localStorage.removeItem('demo_requests');
  location.assign('../');
};
