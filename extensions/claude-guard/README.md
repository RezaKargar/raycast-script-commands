# Claude Guard (Raycast extension)

A settings UI and controls for [Claude Guard](../../README.md#claude-guard): quit an app (Claude desktop by default) and Claude Code, and block Anthropic / Claude domains, the moment the Mac is on a Wi-Fi network you don't trust and Cisco AnyConnect isn't connected.

## Commands

- **Manage Claude Guard**: status, Install / Update, test mode on / off, Uninstall. Each action shows its output next to the list.
- **Claude Guard Settings**: a form for every setting and the trusted Wi-Fi names. Saving writes the same files the script command uses, and Hammerspoon reloads by itself.

## Setup

```sh
cd extensions/claude-guard
npm install
npm run dev
```

The extension is a front end for [`claude-guard/claude-guard.sh`](../../claude-guard/claude-guard.sh), which is plain bash and doesn't depend on Raycast. `npm install` and `npm run dev` bundle a copy of that script into the extension, and the extension runs its own copy for install, status, test mode and uninstall. There is no path to find or configure. After pulling a newer version of the repository, run `npm run dev` again to refresh the bundled copy.

There is one preference:

- **Settings Folder** (default `~/.claude-guard`): must be the folder the script uses (its `CLAUDE_GUARD_DIR`).

## Version

The version is in the title of **Manage Claude Guard** and is also the version of the script bundled with it. **Install / Update** shows an "Update available" tag when the rule Hammerspoon is running is older than that script; run it to update. What changed in each version is in [CHANGELOG.md](CHANGELOG.md).

The script on its own, or through the Raycast script command next to it, keeps working alongside this extension and uses the same settings. See the [main README](../../README.md#switching-between-them) to switch between the two.
