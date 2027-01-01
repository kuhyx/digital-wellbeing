# This tool blocks sites for the whole PC

`hosts-blocker` blocks web names for the whole PC through `/etc/hosts`.
It takes its base from the [StevenBlack](https://github.com/StevenBlack/hosts) `fakenews-gambling-porn-social` feed.
It also adds a local list of our own names to block.

We took it out of the `testsAndMisc` repo with its full log.

## These steps install it

```bash
sudo ./install.sh              # by default, it does not flush the DNS cache
sudo ./install.sh --flush-dns  # it clears the cache once it writes the file
sudo ./install.sh --cached-only --skip-if-busy  # the browser start runs this: no network and a short wait on the lock
```

`--cached-only` builds `/etc/hosts` from the feed in the cache at `/etc/hosts.stevenblack`.
It makes no call to the network.
With no cache, it exits with 1 and leaves `/etc/hosts` as it was.
The `browser-preexec` script sets that flag.
So a slow network can't hold up the start of a browser.
With that flag, it also skips the build when nothing changed and the guard is up.
It finds this out from the hashes in `/etc/hosts.install-stamp`.
Each full run writes them.
Two tasks skip that flag: the clock task for each hour and `hosts-file-monitor`.
They keep the cache fresh.

`install.sh` runs its own code once more through `sudo` if it needs to.
It finds its own `lib/` folder.
So you can clone the repo to any place, and it still works.

## Other scripts need the repo in one known place

Scripts in the `testsAndMisc` repo run this repo's `install.sh` by its full path.
They call `generate_hosts_file.sh` the same way.
They build the path as `<invoking user's home>/hosts-blocker`.
If you clone the repo to some other place, those scripts can't find it.
Then they fail and print a loud error on how to clone it.
They do not just skip the block with no sign.

```bash
git clone https://github.com/kuhyx/digital-wellbeing ~/src/digital-wellbeing
```

## Each file has one job

- `install.sh` reads the flags and runs the guard checks.
- It also sets the steps of the install in their row.
- `generate_hosts_file.sh` builds a hosts file from a feed for the DNS block.
- `custom_entries.hosts` holds more names to block, and we keep that list by hand.
- `unblock_entries.local` holds the names that stay free, and it is not in `Git`.
- `lib/` holds one file per step of the install.
- Those steps take care of the cache, the write, the guard, and `DoH`.
- They also take care of the `URL` block and the guard of the lists.
- `lib/tests/` holds the tests, and `lib/tests/run_all.sh` runs them.
- `guard/plugins/` holds the `guard-lib` plugins for `resolved.conf` and `nsswitch.conf`.

## The `URL` rules in the browser block `facebook.com` and keep `Messenger` free

We built `lib/hosts_browser_urlfilter.sh` on 2026-09-18.
`/etc/hosts` can't say "block the feed, but keep the chat".
So the hosts file can't block `facebook.com` or `messenger.com`.
`Messenger` needs three things that live on `facebook.com`.
It needs the sign-in page, the `2FA` check, and the `l.facebook.com` link check.
A hosts file knows names, but it does not know paths.
A browser rule set for the whole PC does know paths.
So we write that rule there.

- Each `Chromium` browser gets one new file in each rules folder.
- That file has the name `facebook-except-messenger.json`.
- It holds a `URLBlocklist` and a `URLAllowlist`.
- The browser reads each `JSON` file in the folder as one set.
- So the script does not touch `disable-doh.json`.
- We add a `WebsiteFilter` for `Firefox` and `LibreWolf`, in both rules spots of each.
- We **merge that rule with `jq`** into the `policies.json` that is there now.
- That file also holds the `LeechBlock` force install and the `LibreWolf` `defaults`.
- A write of the whole file would wipe them.

Our writes do not set `DOH_POLICY_CHANGED`.
So `restart_browsers` never kills a browser `session` for them.
`Chromium` reads its rules folder once more on its own.
`Firefox` picks up the change at its next start.
A run that does not change the rules writes no file.
`pacman` owns the `distribution/policies.json` file of `LibreWolf`.
Each `upgrade` puts a new copy in place of that file.
But each browser start runs `install.sh`.
The clock task also runs it each hour.
So the next run puts the merge back in an hour at most.

### The guard script fills a gap in the page

`URLBlocklist` and `WebsiteFilter` judge each full page load and no more.
But `facebook.com` keeps one page and swaps its parts in place.
The rules let some page loads through.
The rules pass the `2FA` step that `messenger.com` sends you to.
`facebook.com/messages` now holds that step.
From that page, the page code can reach `/reel/...`, `/watch`, or the feed.
It does so with `history.pushState`, and no rule sees that move.
We found this on 2026-11-21.
The log of `Helium` showed hundreds of `/reel/` links.
One trip to `messenger.com` set off the whole chain of them.
But the rules blocked a straight load of the same `URL`.

`fb-spa-guard/` holds a small add-on for the browser.
It tracks each move to a new path in the page.
It checks each new path with the list of paths that we let through.
If the path is not on that list, it sends the tab to `facebook.com/messages/`.
`lib/hosts_browser_urlguard.sh` packs the add-on with `lib/crx3_pack.py`.
It signs it with a key that only `root` can read, in `/var/lib/hosts-blocker/`.
It puts the pack in `/usr/share/hosts-blocker/`.
It packs it only when its code or the path list has changed.
The script builds that list from `URLFILTER_ALLOWED_PATHS`.
So no drift can split the guard from the rules.

These lines show how each browser gets the add-on.

- `Chromium` gets it through `ExtensionInstallForcelist`, for `Helium` and `Chrome`.
- `ungoogled-chromium` skips each add-on that the rules force in.
- So the script adds the raw add-on to the one `--load-extension` list.
- `~/.config/chromium-flags.conf` holds that list.
- `Firefox` browsers get it through `ExtensionSettings`.
- They also get a `xpinstall.signatures.required=false` rule that the user can't change.
- Without that rule, `LibreWolf` turns down the `XPI`, since no one signed it.
- We saw that on 2026-11-21.
- The rules turn off private windows, since no add-on runs in them.
- `IncognitoModeAvailability=1` and `DisablePrivateBrowsing` turn them off.

Two scripts check the live block, one browser per call.

- `python3 scripts/fb_probe.py <chromium-binary>`
- `python3 scripts/fb_probe_firefox.py <binary> direct|routes`

## Two guards make it hard to make the block less strong

Both guards make you spend real work to make the block less strong.
A quick edit that no one sees can't do it.

- **Our own names:** each install must keep at least the last run's count.
- If it drops a name, it must add a brand new name.
- **The list that stays free:** `unblock_entries.local` holds the names it lets through.
- The script won't let you add a name to that list.
- It keeps that stop until you clear the state file by hand.

## `Git` does not track the list that stays free

The whole world can read this repo, so `Git` skips `unblock_entries.local`.
The code, the tests, and the commit notes must not hold its names.
Each line of that file holds one name.
A `#` starts a note.
Each name also frees the names below it.
It does not free a name that just looks like it.
If you lose the file, the script stops the install.
Then it shows you how to get the file back.
It reads the names from `/etc/hosts.unblock-entries.state`.

## The guard does not lock the files in this repo

The files in this repo **do not** have `chattr +i`.
A lock like that on a file in `Git` breaks the `Git` tools.
`pre-commit run --all-files` grabs each file in `rb+` mode, and it dies with `PermissionError`.
Then a clean clone can't push a commit.
It also breaks the way `pre-commit` stores edits that you have not staged.
Then it can wipe your edits in files that the commit does not touch.
It gives no sign when it does so.

The guard locks the files that the install puts in place.
`/etc/hosts` has `chattr +i`.
The `hosts` file guard of `guard-lib` keeps watch on it (`guardctl file-guard status hosts`).
It puts back the file from a known good copy.
So an edit to a file here does not change the block.
The change takes hold when `root` runs `install.sh` once more.

## The `guard/plugins/` folder holds two plugins

`guard/plugins/` holds the `resolved` and `nsswitch` plugins for `guard-lib`.
The install puts their live copies in `/usr/local/share/guard-lib-plugins/`.
The guards name that path, not a path in this repo.
So you can move this repo, and the guards still work.

## This script runs the tests

```bash
./lib/tests/run_all.sh
```

The tests write only to `mktemp` folders, and they need no `root`.
