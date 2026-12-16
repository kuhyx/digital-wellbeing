# `control-panel` shows each guard on this PC

`control-panel` shows each guard subsystem, server, container, and timer on this PC.
It links each one to its own web UI and its logs.
It also shows *why* each rule holds.
It takes calls on the loopback port and no place else.
It puts an icon in the `i3` bar.

```
./install.sh                            # it builds the app, runs it as a user unit, and adds the icon
python -m control_panel doctor          # it prints the arm table and starts no server
./run.sh --dashboards                   # it probes each dashboard link and exits 1 on a dead one
python -m control_panel serve           # it serves the panel at http://127.0.0.1:8760
```

## The icon in the bar shows the state of the fleet

`./install.sh` puts `scripts/control_panel_tray.py` in `~/.config/i3/scripts`.
An `exec` line in the `i3` config starts it.
The script draws a `2x2` grid in the bar.

- Your **left** click shows the panel.
- Your **right** click lists each subsystem.
- Each subsystem gets a dot in its own shade.
- Each line holds a sub list with the dashboards of that subsystem.

The icon takes one of four shades:

- It shows **red** when an `important` subsystem is `BAD`, `NOT_INSTALLED`, or `UNARMED`.
- It shows `amber` when some other part is not well.
- It shows `neutral` when all is well.
- It shows `grey` when the panel does not send back a word.

The script makes none of those calls.
It draws what `GET /api/tray` sends back.
The server side works out that data, and tests check that code.

## The `⬢` sign gives the panel a new look

The top bar shows the `⬢` sign at its end.
A click on it gives the panel the look of `Evangelion`.
A next click brings back the plain look.
The browser keeps your choice for the next time.

- The new look puts `amber`, red, and mint on a black field.
- It adds a faint hex grid, scan lines, and thin, tall type.
- A red and black band tops the page when a part is `BAD`.
- A `NOT_INSTALLED` part shows the band too.
- A beat makes the band and each `BAD` mark go dark once a second.
- Your `prefers-reduced-motion` flag turns off that beat.

We took the look from [`EVA-UI`](https://www.ff.bio/ui/evangelion).
`EVA-UI` gives out its code on `MIT` terms.
The skin swaps each shade, and each view keeps its shape.
`web/src/styles/eva.css` holds it.

## Each entry can list servers, containers, and dashboards

An entry in `manifest/` may set `dashboards` (`{label, url, on_demand?}`).
It may also set `containers`, `probes`, and `important`.
`Docker` runs the containers, and the panel reads them with one `docker ps`.
On each read, the panel probes the loopback and tailnet links at once.
The public `*.duckdns.org` links stay as links, and the panel does not probe them.
Those probes would hit the router's DNS, which fails at times.
On a `server` subsystem, a dead probe gives `BAD`.
On each other subsystem, the UI just saves you time.
So there a dead probe gives `DEGRADED`.
`GET /api/unknown` lists the TCP ports in use that no entry names.
It also lists the user unit files that no entry names.
So the panel finds a server that you set up last week.

## The fleet fails with no sound, so this tool had to come

The guard and self-host fleet spans `~10` repos and `~29` timers in systemd.
When a guard stops, the fleet gives no sign of it.
You can't tell a stopped guard from a guard with no cause to fire.
This tool found two such slips on its first run:

- **This PC never got `phone-auto-sync.timer`.**
  An install script in `~/src/phone-focus-mode` names it.
  But this PC has no unit file for it.
  So this PC has never pushed the phone rules to the phone.
- **Systemd lists `kuhytrack-budget.timer` as `disabled`, but its preset says `enabled`.**
  So `kuhytrack` has tracked your time but never put a stop to it.

A scan of systemd can't find these two slips.
The first slip has no trace in systemd *at all*.
That one fact drives the design.

## The panel reads a list of the fleet

**You write down the fleet, and the panel does not guess it.**
`manifest/subsystems/*.json` lists what should run on this PC.
The panel checks the live state of systemd with that list.
The list holds three fields, since no code can work them out:

- `retired`: one unit can take the place of an old one.
  Systemd has no field for that.
- `login_oneshot`: a `.target` unit can pull a `disabled` unit in.
  The panel must still count that unit as armed.
- `snapshot_dirs`: systemd sees a lone `disabled-*` folder as just a folder.

The panel works out all the rest.
`control_panel/_arming.py` holds pure code with no reads or writes.
That is why its nine rules have tests for each case.

### The first runs found three facts

- **`TriggeredBy` shows a link at run time.**
  A timer that is *off* adds no link to it.
  So a trust in it gave `kuhytrack-budget.service` the state ARMED (`static`).
  But that job had no live timer, since its timer was off.
  So the panel now reads the `Unit=` line of each timer in the list.
  Systemd shows that line both for on and off timers.
- **`list-unit-files` lists the base forms, not each copy.**
  It lists `guard-file@.path`.
  It does not list `guard-file@hosts.path` or the three like it.
  So the panel gave all four live `guard-lib` guards the state `NOT_INSTALLED`.
  Now the panel asks `systemctl show` when the list lacks them.
- **Systemd can keep a timer on and tracked, but still never fire it.**
  `pc-startup-monitor.timer` has no next fire time.
  Systemd will not arm a timer once more while its `RemainAfterExit` job still runs.
  The panel gives it `DEGRADED` with that note, not a bare `UNARMED`.

## The panel shows why a rule holds

`GET /api/why/<subsystem>` gives the cause from **two** stores.
The first store can fill the panel on its own.

**(1) The panel reads what the fleet has in text.**
The panel quotes this text word for word and does not sum it up.
It reads the notes in unit files.
It reads the docs on how to lock down this PC.
It reads the write-ups of past faults.
It also reads the free text `reason` rows of `/etc/shutdown-schedule-overrides.conf` and `exception_audit.log`.
The notes in unit files hold the big twist here.
In this fleet, we put each note *next to the line it backs*.
That note can sit a few lines deep in a part of the file.
So a tool that stops at the first `[Unit]` head finds no note.
`leetcode-guard.timer` notes why it set `Persistent=true` in that way.
The panel now shows that note with no help.

**(2) You write `rationale/<subsystem>.json` by hand.**
These files hold the cause for rules that no one wrote down.
Each file holds `why`, `cost_of_bypass`, `ratchet`, and `added`.
The panel can face a file that is gone, bad, or half done.
Then the panel shows a small warn chip and still draws the rest.
The panel never throws an error, and it never shows a blank page.

The `ratchet` field proves its worth from the start.
`shutdown.morning-end-hour` notes that it turns **the other way** from the two night hours.
`day-specific-shutdown-check.sh:94` shuts the PC down while the clock is *less than* that hour.
So a late hour gives a long block and a more strict rule.
The night hours use `-gt`.
That test here would turn the rule the wrong way.
Phase 2 would make just that slip, but this note stops it.

## The panel can only make a rule more strict

Most subsystems have no field that the panel can write at all.
Two guards can take a change.
But the panel can only make them more strict.
**This repo has no code that weighs two rules.**
The scripts that guard those files make that call.
So the panel can't let a change through if those scripts would block it.

These four web calls touch the guards:

- `POST /api/mutate/shutdown-hours` hands the work to `adjust_shutdown_schedule.sh` from `screen-locker`.
  It **never** adds `--restore`.
  That script turns down each value that is not more strict.
  The panel shows its `stderr` word for word.
- `POST /api/mutate/hosts-add` adds a line to the end of the hosts file.
  Then it calls the `hosts-blocker/install.sh` script.
  That script stops the run if an entry has gone.
  So only an add at the end can pass that test.
- `POST /api/mutate/restart` hands the work to `systemctl --user restart` or `docker restart`.
  `manifest/` must list each unit that the panel may `restart`.
  The load step takes `restartable` **only** on a user unit or a container.
  A `server` subsystem must hold that unit or container.
  A `restart` leaves a unit just as armed as it was.
  So it can't switch a guard off.
- `GET /api/mutate/steam-exceptions` hands the work to no script, since it just shows the file.
  The guard loads `config.json` once.
  It runs `chattr +i` on it once more on each tick of `3s`.
  So the guard would wipe a write here, and no one would see it.
  The panel tells you so and does not show a dead switch.

Two hooks in `pre-commit` draw that line.
So the line does not need good will.
`no-writes-outside-mutations` keeps each other module to reads.
`never-change-unit-state` checks **all code, with `mutations/` too**.
No code may start a unit or stop it.
No code may turn a unit on or off, or mask it.
The code may do one act to a unit: a `restart`.
`restart-only-in-restart-module` keeps that act in `mutations/_restart.py`.
Each POST must send `application/json` with a `Host` of this port.
That rule stops forms from other sites and stops DNS tricks.
This tool tells you that a timer is `UNARMED`.
Then you go and arm it.
A tool that just reads state should not grow a button for `systemctl enable`.
That one button would turn it into a tool that runs the whole fleet.

We also made these calls with care:

- **The panel takes calls on `127.0.0.1` and no other host.**
  No config can change that.
  The page names each guard and the ones that are off.
  It also shows where each rules file lives.
  The panel has no sign in.
  So that one host does all the work of a lock.
  A test showed that LAN, WireGuard, and Tailscale can't reach it.
- **The port guard says no and never kills the app that holds the port.**
  `~/src/todo` may take back its port from the app that holds it.
  It can do that since the browser keys its store by site.
  This app keeps no such state.
  It finds the app that holds the port and then exits.
  A test makes sure that it sends no kill sign.
- **The panel reads logs in small bites.**
  `/var/log/hosts-file-monitor.log` takes `57 MB`.
  No code reads more than the last `64 KiB` of a log.
  It drops the first line of the tail, since it may lack its head.
- **Root owns the caches of Steam, so the panel shows `UNKNOWN`.**
  It does not climb to root with `sudo`.
  The `kuhy` user has `NOPASSWD: ALL`.
  So the panel could call `sudo`.
  That is just why the panel skips it: the skip keeps "read-only" true.

## These steps build and test the app

```bash
python -m venv .venv && .venv/bin/pip install -e .
.venv/bin/pytest                       # it runs 451 tests with 100% branch coverage

pnpm --dir web install                 # it takes pnpm, since npm can't install `@kuhyx/web-ui`
pnpm --dir web run lint                #   npm can't get it from a sub folder of a git repo
pnpm --dir web run coverage            # it runs 167 tests with 100% branch coverage
pnpm --dir web run build               # it writes `web/dist`, and the Python app serves it

pre-commit run --all-files
```

The front end takes its looks from the `@kuhyx/web-ui` keys.
It adds **no hex codes for shades** of its own.
A hook in `pre-commit` fails the commit if a hex code shows up.
CI checks that four files in `~/src/utils` hold the same shades.

The tests swap out two parts, and just two:

- `CONTROL_PANEL_ROOT` points the tests to a fake root on disk.
  It has no default.
  So a test without it throws an error and won't read the real `/etc`.
- The `CommandRunner` type takes the place of the calls to systemd.
