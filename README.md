# Raycast Script Commands

This repository contains a set of shell scripts designed to be used with Raycast, a productivity tool for macOS. These scripts provide various utilities, including DNS management and terminal operations.

## Contents

- [Setup](#setup)
- [Scripts](#scripts)
  - [List DNS](#list-dns)
  - [Set DNS](#set-dns)
  - [Remove DNS](#remove-dns)
  - [Flush DNS](#flush-dns)
  - [My IP](#my-ip)
  - [Kubernetes Checks (Raycast extension)](#kubernetes-checks-raycast-extension)
  - [Claude Guard](#claude-guard)
    - [Two ways to use it](#two-ways-to-use-it)
    - [Running the script](#running-the-script)
    - [Switching between them](#switching-between-them)
    - [How it works](#how-it-works)
    - [Configuration](#configuration)
    - [Setting up the VPN check](#setting-up-the-vpn-check)
    - [Testing it](#testing-it)
    - [Uninstalling](#uninstalling)
    - [Versions and updating](#versions-and-updating)
  - [Open Terminal](#open-terminal)
  - [Run Script](#run-script)
- [Releasing](#releasing)
- [Author](#author)
- [License](#license)

## Setup

The Kubernetes Checks extension reads your environments, their kubectl contexts and namespaces, the Rollout and Secret names, and the canary thresholds from a `.env` file at the repository root, which is git-ignored. Copy [.env.example](.env.example) to `.env` and fill it in. Nothing about a particular cluster or app is in the code.

## Scripts

### List DNS

Lists the current DNS provider if any is set.

- **File:** [dns/list-dns.sh](dns/list-dns.sh)
- **Usage:** `./dns/list-dns.sh`

### Set DNS

Sets the DNS to a specified provider.

- **File:** [dns/set-dns.sh](dns/set-dns.sh)
- **Usage:** `./dns/set-dns.sh [provider]`
- **Providers:** `shecan` (default), `begzar`, `bogzar`, `403`

### Remove DNS

Removes custom DNS settings and resets to automatic.

- **File:** [dns/remove-dns.sh](dns/remove-dns.sh)
- **Usage:** `./dns/remove-dns.sh`

### Flush DNS

Flushes macOS DNS cache.

- **File:** [dns/flush-dns.sh](dns/flush-dns.sh)
- **Usage:** `./dns/flush-dns.sh`

### My IP

Gets public IP and shows proxy if used.

- **File:** [ip/my-ip.sh](ip/my-ip.sh)
- **Usage:** `./ip/my-ip.sh`

### Kubernetes Checks (Raycast extension)

Two Kubernetes checks as interactive Raycast views, refreshing while open. Read-only: kubectl calls go through a guard that runs only `kubectl get` and `kubectl port-forward`.

- **Folder:** [extensions/k8s-checks](extensions/k8s-checks)
- **Install:** `cd extensions/k8s-checks && npm install && npm run dev`, then set its **.env File** preference to this repo's `.env`
- **Canary Status:** how the canary analysis went on the configured [Argo Rollout](https://argoproj.github.io/rollouts/)'s latest deploy. One row per environment with its phase, and a side panel with the step progress, analysis and the recent events. The Rollouts refresh every 15s, the selected environment's events every 30s.
  - Optional per-pod check: with `CANARY_ERRORZ_PORT` set, it also port-forwards to each new pod and reads `GET /errorz?window=2m`, expecting `{"tracking": bool, "window": {"requests", "errors", "error_ratio"}, "since_start": {"requests", "errors"}}`, and marks each pod pass or fail against `CANARY_MAX_ERROR_RATIO`. `⌘R` refresh, `⌘⇧E` all events, `⌘⇧W` copy a read-only `kubectl argo rollouts … --watch` command, and copy a pod or Rollout name.
- **Secret Last Changed:** when a configured Secret last changed. One row per environment with how long ago it changed (orange within the hour, blue within the day), and a side panel with the exact time, its owner, and which manager last wrote which fields. It reads only the Secret's creation time, resource version, owner and managed fields, never its values or annotations. Refreshes every 30s. `⌘R` refresh, `⌘⇧D` copy a `kubectl describe` command (which shows key sizes, not values), and copy the Secret name or changed time.
- `↵` opens the selected environment in a full view that uses the whole Raycast window, with the same content and actions as the side panel. For a bigger window overall, raise Raycast's own **Interface Size** setting; extensions cannot resize the window.
- `⌘K` lists every action with its shortcut.

### Claude Guard

Quits an app (Claude desktop by default) the moment the Mac is on a Wi-Fi network you don't trust and Cisco AnyConnect isn't connected. A small [Hammerspoon](https://www.hammerspoon.org) rule does the watching, and everything about it is configurable.

The tool itself is [claude-guard/claude-guard.sh](claude-guard/claude-guard.sh): plain bash that you can run from a terminal and that doesn't depend on Raycast. Raycast can drive it two ways, a script command or an extension with a settings UI. All of them run that same script and share one settings folder, so you can use any of them, or switch whenever you like.

- **Needs:** macOS. Homebrew, only if Hammerspoon isn't installed yet. Cisco AnyConnect / Secure Client for the VPN check. Node.js, only for the Raycast extension.

#### Two ways to use it

| | Script (simple) | Raycast extension (UI) |
| --- | --- | --- |
| **Files** | [claude-guard/claude-guard.sh](claude-guard/claude-guard.sh), plus [claude-guard/raycast-command.sh](claude-guard/raycast-command.sh), a thin Raycast wrapper around it | [extensions/claude-guard](extensions/claude-guard) |
| **Run it from** | A terminal, or **Claude Guard** in Raycast (the wrapper) | **Manage Claude Guard** and **Claude Guard Settings** in Raycast |
| **Needs Raycast** | No. Only the wrapper is for Raycast | Yes |
| **Setup** | None. For Raycast, have this repo's folder added as a script directory (Settings, Extensions, Script Commands) | `cd extensions/claude-guard && npm install && npm run dev` |
| **Change settings** | Edit `~/.claude-guard/config` and `trusted_ssids.txt` by hand | Fill in the **Claude Guard Settings** form; saving writes the same files |
| **Good for** | One file, no Node, nothing to build | Not remembering config keys |

#### Running the script

```sh
claude-guard/claude-guard.sh install "My Wi-Fi"   # install or update; the name replaces the trusted list
claude-guard/claude-guard.sh status
claude-guard/claude-guard.sh test-now
claude-guard/claude-guard.sh test-off
claude-guard/claude-guard.sh uninstall
claude-guard/claude-guard.sh help                 # also what you get with no action
```

The same six actions appear in Raycast, in the wrapper's dropdown and in the extension's list:

| Terminal | Raycast |
| --- | --- |
| `install [Wi-Fi name]` | Install / update |
| `status` | Status |
| `test-on` | Test mode: on |
| `test-now` | Test mode: on, pretend this Wi-Fi is untrusted |
| `test-off` | Test mode: off |
| `uninstall` | Uninstall |

#### Switching between them

Everything uses `~/.claude-guard` and the same `claude-guard.sh`, so there is nothing to migrate or reinstall, and the Hammerspoon rule keeps running whichever you use. You can also keep them side by side.

**From the script (terminal or Raycast script command) to the UI**

1. Build the extension once: `cd extensions/claude-guard && npm install && npm run dev`. After that it stays in Raycast. This bundles a copy of the script into the extension, so there is no path to set; after pulling a newer version of the repo, run `npm run dev` again to refresh that copy.
2. Open **Claude Guard Settings**. The form is filled from your current `~/.claude-guard/config` and `trusted_ssids.txt`.
3. Only if you changed `CLAUDE_GUARD_DIR` when running the script, set the extension's **Settings Folder** preference to the same folder.
4. Use **Manage Claude Guard** instead of the script. Install / Update there runs the same script.

**From the UI back to the script**

1. Run `claude-guard/claude-guard.sh` in a terminal, or **Claude Guard** in Raycast. Nothing needs converting: your settings are already in `~/.claude-guard`, and you now edit them by hand (see [Configuration](#configuration)).
2. Optionally remove the extension from Raycast (Settings, Extensions, Claude Guard). That changes nothing about the installed rule or your settings.
3. Keep `claude-guard/claude-guard.sh` in the repo: the Raycast wrapper calls it, and it is what the extension bundles a copy of.

Earlier versions kept their settings in `~/.raycast/claude-guard` or `~/.config/claude-guard`. The first Install copies them to `~/.claude-guard` and leaves the old folder alone (`LEGACY_GUARD_DIRS` lists where to look; set it empty to skip).

#### How it works

- **Install** installs Hammerspoon first (Homebrew cask) and waits until the app is really there. If that fails or times out, the script stops before changing anything. It then writes the rule to `~/.hammerspoon/claude_guard.lua` (it's embedded in the script), adds one managed block to `~/.hammerspoon/init.lua` (the rest of your Hammerspoon config is left alone), creates `~/.claude-guard/`, and restarts Hammerspoon. Hammerspoon is also set to launch at login, so the rule is always on.
- **The rule** reads the current Wi-Fi name every second, and instantly when the Wi-Fi changes, when the target app launches, and after waking from sleep:
  1. No Wi-Fi name. If the Mac has no network at all (Wi-Fi off or not joined, and no Ethernet link), it has left the trusted network, so it is handled like an untrusted Wi-Fi (steps 3 and 4: Cisco AnyConnect connected still allows it), but after `NO_WIFI_GRACE_SECONDS` (default 1) instead of `GRACE_SECONDS`, and the closing message says `no Wi-Fi or wired network`. If a connection exists whose name can't be read (an Ethernet link, or Location Services not allowed), or `CLOSE_WHEN_NO_WIFI` is `false`, or no trusted Wi-Fi has been saved yet: does nothing. Wi-Fi often drops for a moment after waking from sleep or when roaming, so raise `NO_WIFI_GRACE_SECONDS` if the app closes when it shouldn't.
  2. Name is in the trusted list: does nothing.
  3. Otherwise, if the target app is running, it checks the VPN two ways: the AnyConnect command-line tool (`vpn state`), if you have it, and macOS's own VPN list (`scutil --nc list`), which is how the App Store version, with no command-line tool, shows up (see [Setting up the VPN check](#setting-up-the-vpn-check)). **Connected** on either leaves the app alone. Anything else (Disconnected, **Connecting**, Reconnecting) counts as not connected: a VPN that is still coming up doesn't protect you yet. The app is quit after `GRACE_SECONDS` (0 = immediately; raise it if AnyConnect auto-connects a few seconds after you join), and force-quit after `FORCE_QUIT_AFTER` seconds if it ignores the request. You get **one** on-screen message per close, saying why (not once per check, even if the app is slow to quit).
  4. If neither check can be read (no command-line tool found and no VPN service matching `VPN_SERVICE_IDS`, or the answers hang or make no sense), the VPN counts as **not connected** and is handled like Disconnected, so the app is quit (after `GRACE_SECONDS`) and the one closing message says the VPN state can't be read. Fix `VPN_CLI_PATHS` or `VPN_SERVICE_IDS` and it goes away.
- **Quitting.** The app is force-quit at once (`FORCE_QUIT`, on by default), so it can't pop up "quit anyway?" or finish what it is doing, even in the middle of a task. Anything it had not saved is lost. Turn it off to send a normal quit request first and force-quit only after `FORCE_QUIT_AFTER` seconds. Test mode quits the test app the same way.
- **Updates.** Status shows a `Latest release:` line (newer version with a link, up to date, or couldn't check), and Install ends with a notice only when a newer release exists. Only releases tagged `claude-guard-v*` count, prereleases are skipped, and the answer is cached in `~/.claude-guard` for 6 hours (10 minutes after a failure). For a fork, set `RELEASES_REPO=owner/name` in the environment. Switch it off with `CHECK_FOR_UPDATES=false`.
- **Trusted Wi-Fi.** If the trusted list is empty, the Wi-Fi you're on when Hammerspoon first starts is saved as trusted, and an on-screen message shows its name. Only Wi-Fi names are judged. A Mac on Ethernet or USB tethering with Wi-Fi off isn't judged either, but one with no network at all is (step 1 above).
- **macOS permissions.** Allow Hammerspoon **Accessibility**, and **Location Services**: macOS won't let any app read the Wi-Fi name without it.

#### Configuration

Settings live in `~/.claude-guard/config` (`KEY=value`, one per line, comments on their own line), in your home folder and not in this repository, so your Wi-Fi names are never committed. The extension's form edits the same file. Hammerspoon reloads by itself when it changes. Install writes the defaults once and never overwrites your edits.

| Key | Default | What it does |
| --- | --- | --- |
| `TARGET_BUNDLE_IDS` | `com.anthropic.claudefordesktop` | App(s) to quit, by bundle ID (comma-separated). Find one with `osascript -e 'id of app "App Name"'`. |
| `TARGET_APP_NAMES` | `Claude` | Same, by app name (fallback). |
| `TEST_BUNDLE_IDS` / `TEST_APP_NAMES` | *(empty)* | Test app(s), quit instead of the target while test mode is on. No default: set an app you don't mind closing, or test mode refuses to turn on. |
| `VPN_CLI_PATHS` | `/opt/cisco/secureclient/bin/vpn,/opt/cisco/anyconnect/bin/vpn` | Full path(s) to the AnyConnect / Secure Client command-line tool (`vpn`), tried in order; not a bundle ID. Not every install has it (the Mac App Store version doesn't). |
| `VPN_SERVICE_IDS` | `com.cisco.anyconnect,com.cisco.secureclient` | VPN services macOS lists itself (`scutil --nc list`): a service whose identifier or name contains one of these (comma-separated, any case) counts as the VPN. Connected if either this or the command-line tool says so. Empty turns this check off. If neither check can be read, the VPN counts as not connected and the app is quit, with a warning. |
| `POLL_SECONDS` | `1` | How often to re-check. |
| `GRACE_SECONDS` | `0` | Time on an untrusted Wi-Fi without the VPN (a VPN that is still connecting counts as not connected) before quitting. Raise it if AnyConnect auto-connects a few seconds after you join a network. |
| `CLOSE_WHEN_NO_WIFI` | `true` | Also quit the app when there is no network at all (Wi-Fi off or not joined, and no wired link), unless the VPN is connected. `false`: with no Wi-Fi name, nothing is judged. |
| `NO_WIFI_GRACE_SECONDS` | `1` | Wait before quitting in that case. Wi-Fi often drops for a moment after waking from sleep or when roaming; raise it if the app closes when it shouldn't. |
| `FORCE_QUIT` | `true` | Quit the app instantly with SIGKILL, even in the middle of a task, so it can't ask "quit anyway?". Whatever it had not saved is lost. `false`: send a normal quit request first (the app may refuse or ask), then force it after `FORCE_QUIT_AFTER`. |
| `FORCE_QUIT_AFTER` | `2` | Only with `FORCE_QUIT=false`: seconds before force-quitting an app that ignores the quit request. `off` = never. |
| `VPN_TIMEOUT_SECONDS` | `3` | Give up on a hung VPN status query after this long. |
| `KEEP_BLOCKED` | `true` | `true`: quit the app again if it's reopened in the same situation. `false`: quit it once, then leave it alone until the next network change. |
| `LEARN_TRUSTED` | `true` | Save the current Wi-Fi as trusted on first start when the list is empty. |
| `TEST_EXPIRY_MINUTES` | `120` | Test mode switches itself off after this long. |
| `CHECK_FOR_UPDATES` | `true` | Status and Install look up the newest Claude Guard release on GitHub (one request to `api.github.com`, at most every 6 hours) and say when a newer one exists. It only tells you: nothing is downloaded or installed. `false`: GitHub is never contacted. |

- **Trusted Wi-Fi names** are in `~/.claude-guard/trusted_ssids.txt`, one per line (case-insensitive; a curly apostrophe matches a straight one). `install "Wi-Fi name"` (or the Install field in the Raycast wrapper) replaces the list; in the extension, edit the **Trusted Wi-Fi** field.
- **Script defaults.** The variables at the top of `claude-guard.sh` (`CLAUDE_GUARD_DIR`, `LEGACY_GUARD_DIRS`, `HAMMERSPOON_DIR`, `HS_APP_NAME`, `HS_BREW_CASK`, `HS_APP_DIRS`, `HS_INSTALL_TIMEOUT`, `HS_START_TIMEOUT`, `EXTRA_PATH` and the `DEFAULT_*` values written into a new config) can be edited there or exported before running, for example `CLAUDE_GUARD_DIR=~/somewhere claude-guard/claude-guard.sh install`. If you move `CLAUDE_GUARD_DIR`, set the extension's **Settings Folder** preference to match. Nothing about a particular person, machine, network or app is hard-coded.

#### Setting up the VPN check

The guard has to know whether the VPN is connected. It can ask two things, and the VPN counts as connected if either says so:

- **The AnyConnect command-line tool** (`vpn state`), if your install has it. The standard Cisco installer puts it at `/opt/cisco/anyconnect/bin/vpn` (older AnyConnect) or `/opt/cisco/secureclient/bin/vpn` (newer Secure Client), and both are tried by default. Check with `ls /opt/cisco/*/bin/vpn`. If it is somewhere else, put its full path in `VPN_CLI_PATHS`.
- **macOS's own VPN list** (`scutil --nc list`), for VPN apps that have no command-line tool. The Cisco Secure Client from the Mac App Store is one of them: its identifier starts with `com.cisco.anyconnect`. Run `scutil --nc list` and find your VPN's line. The default `VPN_SERVICE_IDS` (`com.cisco.anyconnect`, `com.cisco.secureclient`) already matches Cisco's; for another VPN, put part of its identifier or its name there.

Run **Status** to see what the guard can see: the command it found and its state, and the matching VPN services and their state. If neither can be read, Status says so, and until you fix `VPN_CLI_PATHS` or `VPN_SERVICE_IDS` the guard counts the VPN as not connected (the app is quit, with a warning). Check once, while connected, that Status shows Connected.

#### Testing it

- First set a test app: put an app you don't mind closing in `TEST_BUNDLE_IDS` and/or `TEST_APP_NAMES` in the config, or in the **Test bundle IDs** / **Test app names** fields of the settings form (find a bundle ID with `osascript -e 'id of app "App Name"'`). Without one, test mode refuses to turn on and the target app stays protected.
- Run **Test mode: on, pretend this Wi-Fi is untrusted** (`test-now`), open the test app with AnyConnect disconnected, and it closes within about a second. It stays open while AnyConnect is connected.
- Run **Test mode: on** (`test-on`) to test with real network detection: join another Wi-Fi without the VPN.
- The target app is **not** protected while test mode is on. It switches itself off after `TEST_EXPIRY_MINUTES`, or run **Test mode: off** (`test-off`).
- **Status** shows whether Hammerspoon and the rule are running, the active settings, the trusted Wi-Fi names and the test-mode state.
- If nothing happens: check **Status**, then open the Hammerspoon menu bar icon, choose **Console** and look for `claudeGuard` lines. The usual causes are Location Services not allowed or a wrong bundle ID. A VPN check that can't be read does the opposite: the app is closed even with the VPN connected, and the message says the VPN state can't be read (see [Setting up the VPN check](#setting-up-the-vpn-check)).

#### Uninstalling

Run **Uninstall** (`uninstall`, from any of the options) to remove the rule and its block in `init.lua`. It restarts Hammerspoon and keeps `~/.claude-guard` and Hammerspoon itself.

#### Versions and updating

Claude Guard has one version, shared by the script, the Raycast script command and the extension; what changed in each is in the [changelog](extensions/claude-guard/CHANGELOG.md). `./claude-guard/claude-guard.sh --version` prints it. **Status** shows the script's version next to the version of the rule Hammerspoon is running, and says `run Install to update` when they differ. Pulling or downloading a newer version replaces the script but not the installed rule, so **run Install again after updating** (in the extension, **Install / Update** shows an "Update available" tag). Install keeps your settings.

### Open Terminal

Opens the Warp terminal application.

- **File:** [terminal.sh](terminal.sh)
- **Usage:** `./terminal.sh`

### Run Script

Runs predefined or custom scripts.

- **File:** [run-script.sh](run-script.sh)
- **Usage:** `./run-script.sh [script name]`
- **Predefined Scripts:**
  - `mfa.sh` or `mfa`: Runs the `mfa.sh` script with sudo.
  - `mfa d`: Runs the `mfa.sh` script with the `d` argument and sudo.
  - Any other script name will be executed as provided.

## Releasing

Each extension is versioned on its own ([semantic versioning](https://semver.org/)) and published as a [GitHub Release](https://github.com/RezaKargar/raycast-script-commands/releases) tagged `<extension>-v<version>`, for example `claude-guard-v1.0.0` or `k8s-checks-v1.0.0`. The release notes come from the extension's `CHANGELOG.md`. Claude Guard's script, script command and extension share one version.

### Using a release

Download the extension's zip from the Releases page, unzip it, and run `npm install && npm run dev` inside the folder. Claude Guard releases also attach `claude-guard.sh` on its own, for use without Raycast, and a `SHA256SUMS` file to check the downloads. From a clone, `git checkout claude-guard-v1.0.0` gives the same code.

### Making a release

1. Bump the version. For Kubernetes Checks that is `version` in `extensions/k8s-checks/package.json`. For Claude Guard it is `version` in `extensions/claude-guard/package.json` and `CLAUDE_GUARD_VERSION` in `claude-guard/claude-guard.sh`, which must match. Use a patch version for fixes, a minor one for new features or settings, and a major one when existing settings or behaviour break. In an extension's folder, `npm version 1.1.0 --no-git-tag-version` updates `package.json` and `package-lock.json` together.
2. In the extension's `CHANGELOG.md`, move what is under `## [Unreleased]` into a new `## [x.y.z] - YYYY-MM-DD` section.
3. Optional dry run: `scripts/prepare-release.sh claude-guard-v1.1.0` checks that the tag, `package.json`, the script and the changelog agree, and builds the zip, checksums and release notes into `release/` (git-ignored). It publishes nothing.
4. Commit and push, then tag and push the tag: `git tag claude-guard-v1.1.0 && git push origin claude-guard-v1.1.0`.

The [release workflow](.github/workflows/release.yml) runs on that tag. It repeats the checks from step 3, builds the extension, and creates the GitHub Release with the `gh` CLI, attaching the zip (and for Claude Guard, `claude-guard.sh`) and `SHA256SUMS`. A tag with a suffix, such as `claude-guard-v1.1.0-beta.1`, is published as a pre-release.

To publish from your own machine instead, run the dry run, push the tag, then: `gh release create claude-guard-v1.1.0 release/assets/* --title "Claude Guard 1.1.0" --notes-file release/notes.md --verify-tag`.

## Author

- **Reza Kargar**
- **Website:** [https://rezakargar.ir](https://rezakargar.ir)

## License

This project is licensed under the MIT License.