# `digital-wellbeing` holds tools that help you keep your own pledge

<a href="https://kuhy.duckdns.org"><img src="vendor/kuhy-credit.svg" width="48" alt="Created by kuhy"></a>

This repo holds tools that help you keep your own pledge:

- A wrapper for `pacman` and `makepkg` turns down each blocked package.
- A timer shuts down the PC at twelve at night.
- Some scripts seed the browser add ons LeechBlock and uBlock.
- A script stops songs that play while you code or game.
- A night lock keeps you off the PC at night.

We split this repo out of the `testsAndMisc` monorepo.
It keeps the full Git log of `88` commits.

## The repo needs this path on disk

Each script in the monorepo finds this repo by its full path.
They build that path as `<invoking user's home>/digital-wellbeing`.
This call puts the clone in that path:

```bash
git clone https://github.com/kuhyx/digital-wellbeing ~/src/digital-wellbeing
```

With no clone there, the script gives a loud error.
It tells you how to clone the repo.
It never skips the install step with no sign.

## The repo has these parts

- `pacman/` holds the `pacman` and `makepkg` wrappers.
  It also holds their rule lists and their install scripts.
- `lib/` holds the split code of each phase.
  We made those splits to keep each file in the 250 line cap.
  Each part there has its own `lib/tests/`.
- `tests/` holds the six suites that catch old bugs, plus `tests/run_all.sh`.
- `vendor/` holds an exact copy of the shared `lib/common.sh` of the monorepo.
- `virtualbox/` holds the code that guards the hosts in VirtualBox.
- `systemd/` holds the unit files.

## This script runs the tests

```bash
./tests/run_all.sh
```

The script runs the six top suites.
It also finds each `lib/tests/run_all.sh` and runs it.
No suite needs root, `pacman`, or an Arch user space.
A bare Ubuntu CI host runs them all.
So this repo has no `arch-tests` job.
Yet the monorepo ran five of these suites in that job.

## The `vendor/common.sh` file holds the shared code

Four entry scripts need code from the monorepo:

- `music_parallelism.sh`
- `youtube-music-wrapper.sh`
- `setup_midnight_shutdown.sh`
- `setup_night_lockdown.sh`

They need `log`, `log_message`, `require_root`, and `set_actual_user_vars`.
The monorepo keeps that code in `linux_configuration/lib/common.sh`.

We keep that whole file, word for word.
We do not trim it to those four.
The call `set_actual_user_vars` calls `get_actual_user` and `get_actual_user_home`.
So a trimmed file would break the tools with no sign.
We chose to keep the file in two repos.
The two files may drift, and the split repos can bear that.
No one should tie this file back to the monorepo as a "fix".

We put the file in `vendor/` and not in `lib/` by choice.
The `lib/` folder holds just the split code of this tool.
The `test_music_parallelism.sh` script puts that whole folder in a scratch work tree.
At the same time, it puts a fake in place of the shared code.
Both files in one folder made the real `common.sh` clash with the fake.

## You must run the install script once more

The `install_pacman_wrapper.sh` script writes a drift list to `/var/lib/pacman-wrapper/source.sha256`.
That list holds the **full** source paths.
A move of this code breaks the list.
Then the monorepo script `check_and_enable_services.sh` shows the error "`stale or tampered`".
It shows that error for good.
The live wrapper still has the right code, though.
So you run the install script once after the clone.
That run builds a fresh list.

## The tools print a credit line

Each CLI tool ends its `help` text with the line "`Created by kuhy`".
Each install script ends its text of a good run with that line too.
We take that line from the shell stack of `kuhy_credit`.
We copy it from `kuhyx/utils` at a pinned tag.
We keep the copy in `vendor/kuhy-credit.sh` and `vendor/kuhy-credit.svg`.
The guard path prints no credit line.
That path holds the `pacman` blocks.
It also holds the code that shuts down and locks the PC.
This fits the "`lockers get no credit`" rule of `kuhy_credit`.
To bump the tag, you edit `KUHY_CREDIT_TAG` in `scripts/vendor_kuhy_credit.sh` and run it.
The call `scripts/vendor_kuhy_credit.sh --check` gives an error when `vendor/` has drift.
