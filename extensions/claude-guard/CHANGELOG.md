# Claude Guard Changelog

All notable changes to Claude Guard (the script, the Raycast script command and this extension, which are
released together) are listed here. The format follows [Keep a Changelog](https://keepachangelog.com/) and the
versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.3.0] - 2026-12-12

### Added

- `status` and `install` check GitHub for a newer Claude Guard release and say so. Status always shows a "Latest release" line (newer, up to date, couldn't check, or off); Install only speaks up when there is a newer one. It only reports: nothing is downloaded or installed. One small request to api.github.com, at most every 6 hours (a failed lookup is retried after 10 minutes). `CHECK_FOR_UPDATES=false` ("Check GitHub for a newer release" in the settings form) turns it off.

## [1.2.0] - 2026-12-12

### Changed

- The app is now force-quit at once (SIGKILL) instead of being asked to quit first, so it can no longer ask "quit anyway?" when it is in the middle of something. Anything it had not saved is lost. This applies to configs that already exist, with no change needed. `FORCE_QUIT=false` ("Force quit at once" in the settings form) brings back the old behaviour: a normal quit request, then force-quit after `FORCE_QUIT_AFTER` seconds, which now only applies in that case. Run Install / update to load the new rule.

## [1.1.0] - 2026-12-01

### Added

- Quits the app when the Mac has no network at all (Wi-Fi off or not joined, and no wired link), unless Cisco AnyConnect is connected, so leaving the trusted network by turning Wi-Fi off is covered too. It waits 1 second first, because Wi-Fi often drops briefly after waking from sleep. Controlled by `CLOSE_WHEN_NO_WIFI` (on by default) and `NO_WIFI_GRACE_SECONDS`, both in the settings form and shown by Status.

## [1.0.0] - 2026-11-30

### Added

- Quits an app (Claude desktop by default) within about a second when the Mac is on an untrusted Wi-Fi and Cisco AnyConnect is not connected, using a small Hammerspoon rule.
- `claude-guard.sh`, a plain bash script with no dependency on Raycast: `install`, `status`, `test-on`, `test-now`, `test-off`, `uninstall`, `version`. Install sets up Hammerspoon first and stops if that fails.
- A Raycast script command that calls the script, and this Raycast extension with a manage view (status, install/update, test mode, uninstall) and a settings form for every option and the trusted Wi-Fi names.
- Settings in `~/.claude-guard` (copied once from the earlier `~/.raycast` or `~/.config` folders): target app, test app, trusted Wi-Fi list, poll interval, grace period, force-quit delay and more.
- VPN detection through the AnyConnect command-line tool and through macOS's own VPN list (`scutil --nc list`, matched by `VPN_SERVICE_IDS`), so the App Store Cisco Secure Client, which has no command-line tool, works too.
- Test mode that quits a separate test app instead of the real one, so the setup can be tried safely.
- Versions: `claude-guard.sh --version`, the version stamped into the installed rule, and a Status warning (also shown in the extension as "Update available") when the installed rule is older than the script.

### Changed

- Anything but Connected counts as not connected: a VPN that is still connecting or reconnecting, and a VPN state that can't be read, both close the app (after the grace period, if one is set).
- Closing an app shows a single message saying why, however long the app takes to quit.
