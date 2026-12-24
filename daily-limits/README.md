# `daily-limits` shows the caps of your day

This app tells you your shutdown time and your gaming cap for this day.
It also lists what you still must do to push them back.

It runs on the desktop and reads [`earned_time`](https://github.com/kuhyx/utils/tree/main/earned_time).
That code holds the one list of what each gate earns.
Five gates earn time: `workout`, LeetCode, `reading`, Anki, and Automation.
This app never writes the shutdown plan or the budget.
The `screen-locker` and `steam-backlog-enforcer` tools write those.
This app just shows the state.
With `--sync`, it sends that state to Firebase for the phone app (see below).

## These calls run the app

```console
daily-limits                # it prints a short text for you
daily-limits --json         # it prints the JSON contract, as shown below
daily-limits --write-cache  # it writes the same JSON to `$XDG_RUNTIME_DIR/daily-limits.json` in one safe step
daily-limits --sync         # it runs `--write-cache` and then the Firebase tick (see below)
daily-limits --gui          # it shows a small Tk popup that `Esc` or `q` shuts
```

The popup loads the data once more each minute.
`--sync` also runs the **shadow week alerts**.
These alerts block nothing.

- When you would have `60/30/10/5` min left, it sends a `critical` `notify-send`.
- It sends each one once per gaming day.
- It keeps that state in `~/.local/state/daily-limits/shadow_alerts.json`.
- When you would have `0` min left, the app runs `daily-limits --shadow-splash`.
- That call shows a large window on the main screen.
- The window sets `override-redirect`, so no window tool takes charge of it.
- Your keys never go to it, and it does not grab them.
- It lists what the guard would kill or block now.
- A click hides it.
- The app shows it again each `15` min while you are past the cap.

A short-lived user job, `daily-limits-shadow-splash`, runs the splash.
`systemd-run --user --collect` starts that job.
So the `oneshot` job can end and leave the splash up.
And systemd never runs two of them at once.
Tests can set `DAILY_LIMITS_CACHE` and `LEISURE_WATCH_NOW`.
They point the cache path and the `now.json` path to test files.
The app hands them to the splash, with `DISPLAY`.

`install.sh` puts the package in the user `site-packages` of `/usr/bin/python3`.
It sets `daily-limits.timer` to start at boot.
That timer runs `--sync` each `60 s`.
On the standby PC it runs `--write-cache`, so only the main PC writes to Firebase.
The file `~/.config/failover/role` holds the role of the PC.
The `i3blocks` block reads the cache that this run writes first.
`daily-limits-focus.path` writes the cache again when the files of `focus_project` change.
`install.sh --dry-run` prints each step and runs none of them.

Ship runs `scripts/deploy.sh`, and that script does the real deploy.

- It pulls `~/src/digital-wellbeing/daily-limits` up to `origin/main` with `--ff-only`.
- It stops the deploy if the work tree holds local edits.
- It also stops the deploy if the branch has split off or isn't `main`.
- Then it runs `install.sh` and starts the user jobs once more.
- Then it checks one fresh cache.
- Then it makes a `release` build of the app.
- The build goes on kuhy's app store, and the phone gets it from there.
- No phone needs a cable for this.
- It skips the phone build when the store already has that commit.
- When the store breaks, it gives back exit code `48`.

## The JSON contract keeps one fixed form

The `i3blocks` block reads it.
So no one may change its form.

```json
{"date": "YYYY-MM-DD", "generated_at": 1791532875, "sick": false, "leisure_active": false,
 "gaming_enforced": true,
 "shutdown": {"applied": "HH:MM|null", "resolved": "HH:MM", "floor": "HH:MM", "ceiling": "HH:MM"},
 "gaming": {"day": "YYYY-MM-DD", "budget_minutes": 180, "used_minutes": 94, "ceiling_minutes": 480},
 "earners": [{"name": "workout", "label": "workout", "status": "done|todo|unknown",
              "shutdown_minutes": 120, "gaming_minutes": 120}],
 "todo": [{"name": "workout", "label": "workout", "status": "todo|unknown", "shutdown_after": "20:00"}],
 "leisure_shadow": {"day": "YYYY-MM-DD", "budget_minutes": 600, "used_minutes": 108, "left_minutes": 492,
                    "would_block": false, "sources": [{"key": "domain:youtube.com", "label": "YouTube — Helium", "minutes": 80}]}}
```

- `focus` holds `focus_project.status(today)`, and the key is optional.
  `project` holds `null` when none is on.
  When that package fails, the app drops the key and logs a line.
  The `focus_project` block in `i3blocks` draws it.
- `earned_time.resolve()` and its fixed values give `shutdown.resolved`, `floor`, `ceiling`, and `gaming.budget_minutes`.
  The app holds none of these in its own code.
  Some fields can use `shutdown_minutes_for` and `shutdown_ceiling_for`, which know the day.
  These fields do that: the `shutdown_minutes` of each earner, the ceiling, and `todo`.
  They use them when the installed `earned_time` has them (the `2026-10-10` step plan).
  If it lacks them, they use the `0.3.0` fields (`_compat.py`).
- `sick` holds `true` when the `sickdays` pool holds the real `date`.
  If the app can't read the pool, `sick` reads `false`, so it fails closed.
  On a sick day, `shutdown.resolved` takes `max(20:00, normal result)`.
  The ceiling caps it.
  Each `todo` step gets the same floor.
  `floor` keeps the base, with no lift.
  Sick days do not change gaming or the earners.
  The popup and the text sum mark it `(sick day)`.
- The `shutdown_minutes` and `gaming_minutes` of each earner show what you **can still earn**.
  Each one takes the full value less what the day's units have earned.
  For the `tutor` gate, it gives `60` units less the ones it earned.
  The value never goes below `0`, and it reads `0` once `done`.
- `shutdown.applied` shows what `screen-locker` wrote to `/etc/shutdown-schedule.conf`.
  It reads the `*_MINUTES` key for this day of the week.
  It may not match `resolved` on a sick day.
  It may also miss it while a live pass still waits.
  It holds `null` if the app can't read the file.
- `gaming` shows the **gaming day** of the guard, from `06:00` to `06:00`.
  The key `gaming.day` holds the date of that day.
  Before `06:00`, the gaming day still means the day before.
  So the app works out the budget for that day, and it fits `used_minutes`.
  Shutdown still takes the real `date`.
- `gaming.used_minutes` reads `~/.config/steam_backlog_enforcer/playtime_state.json`.
  `steam-backlog-enforcer` writes that file, and each user can read it.
  It holds `null` if the app can't read the file.
- `status: "unknown"` means that the app *could not check*.
  It could not read the key or the ledger.
  It never means a "no".
- `leisure_shadow` keeps to contract `C5` of `TODO-leisure-rollout.md` in `leisure-watch`.
  It holds the leisure budget that the shadow week would set.
  It counts the same gaming day as `gaming`.
  The app takes the counts from the `C4` fields of `steam-backlog-enforcer` in `playtime_state.json`.
  Those fields hold `shadow_seconds`, the held `shadow_budget_seconds`, and `shadow_per_source`.
  The app never works them out once more here.
  So the guard would make the same call as `would_block` (used `>=` budget).
  The state may lack fields, or it may hold some other day.
  Then `budget/used/left_minutes` hold `null` and `would_block` holds `false`.
  Then `sources` shows "no data" and never `0`.
  `sources` puts the most time first.
  Each `label` takes the live `label` of `leisure-watch` for that key.
  It reads it from the signed `$XDG_RUNTIME_DIR/leisure-watch/now.json`.
  If it finds none, it takes the key.
  The `leisure_shadow.sh` block in `i3blocks` draws it.
- `gaming_enforced` holds `earned_time.gaming_enforced(gaming.day)` (`0.22.0`).
  It reads `false` from `2026-11-16`.
  That date ends the gaming budget, and now you earn only shutdown time.
  The app keeps the `gaming*` and `leisure_shadow` keys for old code that reads them.
  But they hold just the past.
  While it reads `false`, no sum or popup may show them.
  No shadow alert, splash, phone card, bar block, or note may show them.
  When the JSON lacks the key, the app reads `true`.
- `leisure_active` (Phase 2, contract `C6`) holds `earned_time.leisure_active(gaming.day, path=...)`.
  `leisure-watch go-live` writes the switch file `/etc/leisure-watch/leisure_from`.
  `leisure_active` tells if that file has made the gaming budget the leisure budget.
  This app never reads that file on its own.
  While it reads `true`, the sum and the popup show "Leisure", not "Gaming".
  The keys keep the name `gaming*`.
  `gaming.ceiling_minutes` holds the leisure cap.
  The app still fills `leisure_shadow`.
  But it just shows the counts that the guard now puts in force.
  The app fires no shadow alert and no splash.
  It shuts a splash that is still up.
  Until then, it reads `false`.
- `todo` lists the earners that you have not done yet.
  It keeps the rank of the list in `earned_time`.
  Each one shows the shutdown time that you reach once you do it too.
  The ceiling puts a cap on that time.
  Its `status` reads `todo` or `unknown`.
  So a bar can show the `unknown` ones as `unknown`.

## These calls give the state of each earner

- Flat earners call `earned_time.done_today(earner, ~/<earner.ledger>, /etc/workout-locker/hmac.key)`.
- The `workout` earner counts units.
  It calls `earned_time.credit_units(...)` on its ledger.
  It reads `unknown` while the installed `earned_time` gives it no ledger (`0.3.0`).

`DOCS-sources.md` gives the full facts and the known gaps.

## `--sync` sends the state to Firebase

It calls Firebase through `crdt_sync.firebase_client_for("daily_limits")`.
It keeps the session in `~/.config/daily_limits/firebase_auth.json`.
The paths below show the plain form.
On the wire, the app turns each `.` in a key into a code.
So the store keeps `status.json` as `status~2Ejson`.
Each value holds a JSON **string**.
That string holds the whole doc in text form.

- `daily_limits-e2e/status.json`: the PC writes it.
  It holds the contract above, plus `published_at` (a `unix int`) and `device_id`.
  `device_id` holds the `uuid` of this install.
  The app keeps it in `~/.local/share/daily-limits/.device_id`.
  The PC writes it when the data change, and at least each `10` min.
  It skips `generated_at` when it checks for a change.
- `daily_limits-e2e/requests/<id>.json`: the phone writes it.
  It holds `{"id", "kind": "refresh"|"rest_day", "date": "YYYY-MM-DD"|null, "created_at", "device_id"}`.
- `daily_limits-e2e/results/<id>.json`: the PC writes it.
  It holds `{"id", "ok", "message", "handled_at"}`.
  The `<id>` takes the file name of the request.
  The PC wipes it after `7` days.

The PC acts on each request once and then wipes it.
`~/.local/share/daily-limits/handled_requests.json` keeps track of that.
The PC gives `ok=false, "expired"` to a request more than `10` min old.
`refresh` sends the state once more.
`rest_day` runs `/usr/bin/python3 -m screen_locker.screen_lock --declare-rest-day <date>`.
`screen-locker` checks each rule there.
Then it sends the state once more.
When Firebase fails, the app logs one warn line.
The app writes the cache first, before it makes any network call.

**The app seals the data from end to end.**
The app seals each value in `daily_limits-e2e/` with `XChaCha20-Poly1305` (`crdt-sync >= 0.10.0`).
It gets the key from the shared `crdt-sync` pass phrase through `Argon2id`.
The PC keeps that phrase in `~/.config/crdt-sync/password`.
The phone keeps it in its key store.
A lock sign on the home screen shows it.
`daily_limits-e2e/e2e` holds the key head.
With no phrase or a wrong one, the app skips the tick.
The PC then logs one warn line, and the phone shows a closed lock.
The app never writes data in the clear.
This app does not read or write the old plain text `daily_limits/` now.
It also never wipes that path.

The Flutter app in `app/` runs the phone side.
It shows the state, a widget, and notes, and it sends the two requests.
[`app/README.md`](app/README.md) tells you more.
