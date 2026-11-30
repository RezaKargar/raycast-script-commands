#!/bin/bash

# Required parameters:
# @raycast.schemaVersion 1
# @raycast.title Claude Guard
# @raycast.mode fullOutput

# Optional parameters:
# @raycast.icon 🛡️
# @raycast.packageName Claude Guard
# @raycast.argument1 { "type": "dropdown", "placeholder": "Action", "data": [ { "title": "Install / update", "value": "install" }, { "title": "Status", "value": "status" }, { "title": "Test mode: on", "value": "test-on" }, { "title": "Test mode: on, pretend this Wi-Fi is untrusted", "value": "test-now" }, { "title": "Test mode: off", "value": "test-off" }, { "title": "Uninstall", "value": "uninstall" } ] }
# @raycast.argument2 { "type": "text", "placeholder": "Trusted Wi-Fi name (Install only; blank = learn the current one)", "optional": true }

# Documentation:
# @raycast.description Installs Hammerspoon (and waits for it) plus a rule that quits an app as soon as the Mac is on a Wi-Fi network that isn't trusted and Cisco AnyConnect isn't connected. Everything is configurable in the generated config file.
# @raycast.author Reza Kargar
# @raycast.authorURL https://rezakargar.ir

# Thin Raycast front end. All the logic is in claude-guard.sh next to this file, which does not
# depend on Raycast and can be run from a terminal on its own. This just passes Raycast's two
# arguments (action, optional trusted Wi-Fi name) to it.
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec /bin/bash "$here/claude-guard.sh" "$@"
