#!/bin/bash
#
# claude-guard.sh - quit an app (Claude desktop by default) the moment this Mac is on a Wi-Fi
# network that isn't trusted and Cisco AnyConnect isn't connected.
#
# Installs Hammerspoon first (and waits for it), then a small Hammerspoon rule that does the
# watching. Plain bash for macOS: run it from a terminal or from any launcher; it depends on
# none of them.
#
# Usage: claude-guard.sh <action> [trusted Wi-Fi name]      (run it with "help" for the actions)

# Version of this script and of the rule it installs. Bump it with a release (README: "Releasing").
CLAUDE_GUARD_VERSION=1.2.0

# ------------------------------------------------------------------------------
# Configuration
#
# Change a default by editing its line here, or export the variable before running.
# After installing, day-to-day settings live in "$CLAUDE_GUARD_DIR/config".
# ------------------------------------------------------------------------------
: "${CLAUDE_GUARD_DIR:=$HOME/.claude-guard}"          # config, trusted Wi-Fi list, test flag
: "${LEGACY_GUARD_DIRS=$HOME/.raycast/claude-guard:$HOME/.config/claude-guard}"   # earlier default folders (colon-separated); settings are copied from the first one found, once. Set it empty to skip
: "${HAMMERSPOON_DIR:=$HOME/.hammerspoon}"            # Hammerspoon's config folder
: "${HS_APP_NAME:=Hammerspoon}"                       # app name
: "${HS_BREW_CASK:=hammerspoon}"                      # Homebrew cask to install
: "${HS_APP_DIRS:=/Applications:$HOME/Applications}"  # where to look for the app (colon-separated)
: "${HS_INSTALL_TIMEOUT:=300}"                        # seconds to wait for the install to finish
: "${HS_START_TIMEOUT:=20}"                           # seconds to wait for Hammerspoon to start
: "${EXTRA_PATH:=/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/local/sbin}"
: "${SCUTIL:=/usr/sbin/scutil}"                         # macOS tool that lists VPN services (Status only)
: "${RELEASES_REPO:=RezaKargar/raycast-script-commands}"  # GitHub repository (owner/name) whose releases Status and Install look at
: "${UPDATE_CHECK_TTL:=21600}"                        # seconds a release lookup is reused (a failed one is retried after 10 minutes)

# Defaults written into the config file the first time you install:
: "${DEFAULT_TARGET_BUNDLE_IDS:=com.anthropic.claudefordesktop}"
: "${DEFAULT_TARGET_APP_NAMES:=Claude}"
: "${DEFAULT_TEST_BUNDLE_IDS:=}"                     # no default test app: set one to use test mode
: "${DEFAULT_TEST_APP_NAMES:=}"
: "${DEFAULT_VPN_CLI_PATHS:=/opt/cisco/secureclient/bin/vpn,/opt/cisco/anyconnect/bin/vpn}"
: "${DEFAULT_VPN_SERVICE_IDS:=com.cisco.anyconnect,com.cisco.secureclient}"
: "${DEFAULT_POLL_SECONDS:=1}"
: "${DEFAULT_GRACE_SECONDS:=0}"
: "${DEFAULT_CLOSE_WHEN_NO_WIFI:=true}"
: "${DEFAULT_NO_WIFI_GRACE_SECONDS:=1}"
: "${DEFAULT_FORCE_QUIT:=true}"
: "${DEFAULT_FORCE_QUIT_AFTER:=2}"
: "${DEFAULT_VPN_TIMEOUT_SECONDS:=3}"
: "${DEFAULT_KEEP_BLOCKED:=true}"
: "${DEFAULT_LEARN_TRUSTED:=true}"
: "${DEFAULT_TEST_EXPIRY_MINUTES:=120}"
: "${DEFAULT_CHECK_FOR_UPDATES:=true}"

set -u
export PATH="$EXTRA_PATH:$PATH"

CONFIG_FILE="$CLAUDE_GUARD_DIR/config"
SSID_FILE="$CLAUDE_GUARD_DIR/trusted_ssids.txt"
TEST_FLAG="$CLAUDE_GUARD_DIR/test_mode"
MODULE_NAME="claude_guard"
MODULE_FILE="$HAMMERSPOON_DIR/$MODULE_NAME.lua"
INIT_FILE="$HAMMERSPOON_DIR/init.lua"
BLOCK_BEGIN="-- >>> claude-guard >>>"
BLOCK_END="-- <<< claude-guard <<<"

say() { printf '%s\n' "$*"; }
die() { printf '\n%s\n' "$*"; exit 1; }

# Reads KEY from the config file (key=value lines), falling back to a default.
cfg_get() {
  local v
  v=$(grep -E "^[[:space:]]*$1[[:space:]]*=" "$CONFIG_FILE" 2>/dev/null | tail -n 1 \
      | sed -E 's/^[^=]*=[[:space:]]*//; s/[[:space:]]*$//; s/^"(.*)"$/\1/')
  if [ -n "$v" ]; then printf '%s' "$v"; else printf '%s' "$2"; fi
}

# True if the config sets KEY at all (even to an empty value, which cfg_get can't tell apart from "unset").
cfg_exists() { grep -qE "^[[:space:]]*$1[[:space:]]*=" "$CONFIG_FILE" 2>/dev/null; }

has_entries() { [ -f "$1" ] && grep -qvE '^[[:space:]]*(#|$)' "$1"; }

# Strips the managed block from init.lua (and any leftover from an earlier version).
strip_init_block() {
  [ -f "$INIT_FILE" ] || return 0
  local tmp="$INIT_FILE.tmp.$$"
  awk -v b="$BLOCK_BEGIN" -v e="$BLOCK_END" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    skip { next }
    /claude_hotspot_guard/ { next }
    /^-- Quit Claude desktop on / { next }
    { print }
  ' "$INIT_FILE" > "$tmp" && mv "$tmp" "$INIT_FILE"
}

# ------------------------------------------------------------------------------
# Hammerspoon
# ------------------------------------------------------------------------------
hs_app_path() {
  local d p old_ifs="$IFS"
  IFS=':'
  for d in $HS_APP_DIRS; do
    p="$d/$HS_APP_NAME.app"
    if [ -d "$p/Contents" ]; then IFS="$old_ifs"; printf '%s\n' "$p"; return 0; fi
  done
  IFS="$old_ifs"
  p=$(osascript -e "POSIX path of (path to application \"$HS_APP_NAME\")" 2>/dev/null | sed 's:/$::')
  if [ -n "$p" ] && [ -d "$p/Contents" ]; then printf '%s\n' "$p"; return 0; fi
  return 1
}

find_brew() {
  local c
  for c in "$(command -v brew 2>/dev/null)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
    if [ -n "$c" ] && [ -x "$c" ]; then printf '%s\n' "$c"; return 0; fi
  done
  return 1
}

# Step 1 of install. Anything that goes wrong here stops the whole script,
# before a single file has been written.
ensure_hammerspoon() {
  if HS_APP=$(hs_app_path); then
    say "OK  $HS_APP_NAME is already installed ($HS_APP)"
    return 0
  fi

  say "$HS_APP_NAME is not installed. Installing it first (nothing else happens until it's done)..."
  local brew waited=0
  brew=$(find_brew) || die "Homebrew was not found, so $HS_APP_NAME could not be installed.
Install $HS_APP_NAME (https://www.hammerspoon.org) or Homebrew (https://brew.sh), then run this again.
Nothing else was changed."

  NONINTERACTIVE=1 "$brew" install --cask "$HS_BREW_CASK" \
    || die "Homebrew failed to install $HS_APP_NAME (see the messages above). Nothing else was changed."

  printf 'Waiting for %s to finish installing' "$HS_APP_NAME"
  until HS_APP=$(hs_app_path); do
    if [ "$waited" -ge "$HS_INSTALL_TIMEOUT" ]; then
      die "Gave up after ${HS_INSTALL_TIMEOUT}s: $HS_APP_NAME still isn't installed. Nothing else was changed."
    fi
    sleep 2; waited=$((waited + 2)); printf '.'
  done
  say ""
  say "OK  $HS_APP_NAME installed ($HS_APP)"
}

hs_running() { pgrep -x "$HS_APP_NAME" >/dev/null 2>&1; }

# (Re)start Hammerspoon so it loads the current config.
restart_hammerspoon() {
  local waited=0
  if hs_running; then
    osascript -e "tell application \"$HS_APP_NAME\" to quit" >/dev/null 2>&1
    while hs_running && [ "$waited" -lt 10 ]; do sleep 1; waited=$((waited + 1)); done
    hs_running && pkill -x "$HS_APP_NAME" >/dev/null 2>&1
    sleep 1
  fi
  open -a "${HS_APP:-$HS_APP_NAME}" || { say "!!  Could not open $HS_APP_NAME."; return 1; }
  waited=0
  until hs_running; do
    if [ "$waited" -ge "$HS_START_TIMEOUT" ]; then say "!!  $HS_APP_NAME did not start within ${HS_START_TIMEOUT}s."; return 1; fi
    sleep 1; waited=$((waited + 1))
  done
  say "OK  $HS_APP_NAME is running with the guard loaded"
}

# ------------------------------------------------------------------------------
# The Hammerspoon module (written into the Hammerspoon folder on install)
# ------------------------------------------------------------------------------
emit_module() {
cat <<'LUA_GUARD_EOF'
-- claude-guard: Hammerspoon module (generated by claude-guard.sh)
--
-- Quits a target app when BOTH are true:
--   1. the Mac is on a Wi-Fi network that is not trusted
--   2. Cisco AnyConnect / Secure Client is not connected
--
-- Every setting lives in <config dir>/config (key=value). Trusted Wi-Fi names
-- live in <config dir>/trusted_ssids.txt (one per line). If that list is empty the
-- Wi-Fi you're on at first start is saved as trusted.
-- CONFIG_DIR is defined on the first line of this file by the installer.

local M = {}
local log = hs.logger.new("claudeGuard", "info")

local FILES = {
  config   = CONFIG_DIR .. "/config",
  ssids    = CONFIG_DIR .. "/trusted_ssids.txt",
  testFlag = CONFIG_DIR .. "/test_mode",
}

----------------------------------------------------------------------
-- Settings (from the config file; the numbers below are only fallbacks)
----------------------------------------------------------------------
local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end

local function readConfig()
  local cfg = {}
  local f = io.open(FILES.config, "r")
  if not f then return cfg end
  for line in f:lines() do
    if not line:match("^%s*#") then
      local k, v = line:match("^%s*([%w_]+)%s*=%s*(.-)%s*$")
      if k then
        v = v:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
        cfg[k] = v
      end
    end
  end
  f:close()
  return cfg
end

local function list(v)
  local out = {}
  for raw in (v or ""):gmatch("[^,]+") do
    local item = trim(raw)
    if item ~= "" then table.insert(out, item) end
  end
  return out
end

local function num(v, default) return tonumber(v) or default end

local function bool(v, default)
  if v == nil or v == "" then return default end
  v = v:lower()
  return v == "1" or v == "true" or v == "yes" or v == "on"
end

local function optionalSeconds(v, default) -- number of seconds, or "off"/"0"/"false" to disable
  if v == nil or v == "" then return default end
  local l = v:lower()
  if l == "off" or l == "false" or l == "no" or l == "0" then return nil end
  return tonumber(v) or default
end

local cfg = readConfig()
local S = {
  targetBundleIDs   = list(cfg.TARGET_BUNDLE_IDS),
  targetAppNames    = list(cfg.TARGET_APP_NAMES),
  testBundleIDs     = list(cfg.TEST_BUNDLE_IDS),
  testAppNames      = list(cfg.TEST_APP_NAMES),
  vpnCLIs           = list(cfg.VPN_CLI_PATHS),
  -- Absent key = the Cisco defaults below; an explicit empty value turns this check off.
  vpnServiceIDs     = list(cfg.VPN_SERVICE_IDS == nil and "com.cisco.anyconnect,com.cisco.secureclient" or cfg.VPN_SERVICE_IDS),
  pollSeconds       = math.max(0.2, num(cfg.POLL_SECONDS, 1)),
  graceSeconds      = math.max(0, num(cfg.GRACE_SECONDS, 0)),
  closeWhenNoWifi   = bool(cfg.CLOSE_WHEN_NO_WIFI, true),
  noWifiGraceSeconds = math.max(0, num(cfg.NO_WIFI_GRACE_SECONDS, 1)),
  forceQuit         = bool(cfg.FORCE_QUIT, true), -- absent key = on, so an older config gets it too
  forceQuitAfter    = optionalSeconds(cfg.FORCE_QUIT_AFTER, 2),
  vpnTimeoutSeconds = math.max(1, num(cfg.VPN_TIMEOUT_SECONDS, 3)),
  keepBlocked       = bool(cfg.KEEP_BLOCKED, true),
  learnTrusted      = bool(cfg.LEARN_TRUSTED, true),
  testExpirySeconds = num(cfg.TEST_EXPIRY_MINUTES, 120) * 60,
}
S.bundleIDs = S.targetBundleIDs
S.appNames  = S.targetAppNames
M.settings  = S
M.version   = GUARD_VERSION or "unknown" -- stamped in front of this module by the installer

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------
local trustedSSIDs = {}
local blockedSince = nil
local handled      = false   -- only used when keepBlocked = false
local checking     = false
local warnedVpn    = false
local quitPids      = {}      -- pids we've already asked to quit and told the user about (one message per app instance)
local T = { active = false, pretendUntrusted = false, expiresAt = nil } -- test mode

----------------------------------------------------------------------
-- Helpers
----------------------------------------------------------------------
-- Compare names loosely: iPhone-style names use a curly apostrophe (U+2019),
-- which is easy to mistype as a straight one.
local function normalize(s)
  s = s:gsub("\226\128[\152\153]", "'")
  return s:lower()
end

local function loadSSIDs()
  local set, count = {}, 0
  local f = io.open(FILES.ssids, "r")
  if not f then return set, 0 end
  for raw in f:lines() do
    local line = raw:gsub("\r$", "")
    if line ~= "" and not line:match("^%s*#") then
      set[normalize(line)] = true
      count = count + 1
    end
  end
  f:close()
  return set, count
end

-- Test mode: aim the rule at the test app instead of the target app. The target app is
-- NOT touched while it's on. The flag file's age starts a countdown, after which it's removed.
local function loadTestMode()
  local attr = hs.fs.attributes(FILES.testFlag)
  if not attr then return end

  -- No test app configured: test mode would leave the target unprotected and close nothing.
  if #S.testBundleIDs == 0 and #S.testAppNames == 0 then
    log.w("test mode requested but no test app is set (TEST_BUNDLE_IDS / TEST_APP_NAMES); ignoring it")
    os.remove(FILES.testFlag)
    hs.alert.show("Claude guard: test mode needs a test app (TEST_BUNDLE_IDS / TEST_APP_NAMES) - ignored, protection stays on", 8)
    return
  end

  local expiresAt = (attr.modification or 0) + S.testExpirySeconds
  if os.time() > expiresAt then
    log.w("test mode flag has expired; removing it")
    os.remove(FILES.testFlag)
    hs.alert.show("Claude guard: test mode expired - protection is back on", 6)
    return
  end

  local f = io.open(FILES.testFlag, "r")
  local content = f and f:read("*a") or ""
  if f then f:close() end

  T.active = true
  T.expiresAt = expiresAt
  T.pretendUntrusted = content:find("pretend%-untrusted") ~= nil
  S.bundleIDs = S.testBundleIDs
  S.appNames = S.testAppNames

  local msg = "Claude guard TEST MODE: the target app is NOT protected; test app only"
  if T.pretendUntrusted then msg = msg .. " (pretending this Wi-Fi is untrusted)" end
  log.w(msg)
  hs.alert.show(msg, 8)
end

-- Remember the Wi-Fi we're on as the trusted one.
local function learnTrusted(ssid)
  local f = io.open(FILES.ssids, "a")
  if not f then
    log.e("can't write " .. FILES.ssids)
    return
  end
  f:write(ssid .. "\n")
  f:close()
  trustedSSIDs[normalize(ssid)] = true
  log.i("learned trusted Wi-Fi: " .. ssid)
  hs.alert.show('Claude guard: trusted Wi-Fi saved as "' .. ssid ..
    '". The target app closes on any other Wi-Fi unless Cisco AnyConnect is connected.', 10)
end

local function runningApps()
  local found, seen = {}, {}
  local function add(app)
    if app and not seen[app:pid()] then
      seen[app:pid()] = true
      table.insert(found, app)
    end
  end
  for _, id in ipairs(S.bundleIDs) do
    for _, app in ipairs(hs.application.applicationsForBundleID(id) or {}) do add(app) end
  end
  if #found == 0 then
    for _, name in ipairs(S.appNames) do add(hs.application.get(name)) end
  end
  return found
end

-- The VPN state comes from up to two sources, combined below:
--   1. the AnyConnect / Secure Client command-line tool (`vpn state`), if installed;
--   2. macOS's own list of VPN services (`scutil --nc list`), matched against VPN_SERVICE_IDS. That is how
--      the App Store "Cisco Secure Client" (com.cisco.anyconnect...) shows up: it has no command-line tool.
-- Each source reports: "connected" | "connecting" | "reconnecting" | "disconnected" | "disconnecting"
--                      | "missing" (nothing to ask) | "unknown" (asked, couldn't make sense of the answer)

-- Runs a command, calls cb(parse(stdout)) once, and gives up on it after vpnTimeoutSeconds ("unknown").
local function query(exe, args, parse, cb)
  local fired = false
  local function once(state)
    if fired then return end
    fired = true
    cb(state)
  end

  local task = hs.task.new(exe, function(_, out) once(parse(out or "")) end, args)
  if not (task and task:start()) then once("unknown"); return nil end

  hs.timer.doAfter(S.vpnTimeoutSeconds, function()
    if task:isRunning() then task:terminate() end
  end)
  return task
end

local function parseCLI(out)
  local state
  for s in out:gmatch(">> state:%s*(%a+)") do state = s end
  return state and state:lower() or "unknown"
end

-- Lines look like:  * (Connected)  <uuid> VPN (com.cisco.anyconnect...) "Name" [VPN:com.cisco.anyconnect...]
-- A line counts when it contains one of the IDs (case-insensitive), so an identifier or the name both work.
local function parseServices(out)
  local ids = {}
  for _, id in ipairs(S.vpnServiceIDs) do table.insert(ids, id:lower()) end
  local seen, connected, connecting, disconnected = false, false, false, false
  for line in out:gmatch("[^\r\n]+") do
    local lower = line:lower()
    local hit = false
    for _, id in ipairs(ids) do
      if lower:find(id, 1, true) then hit = true; break end
    end
    if hit then
      seen = true
      local status = (line:match("^%s*%*?%s*%((%a+)%)") or ""):lower()
      if status == "connected" then connected = true
      elseif status == "connecting" or status == "reasserting" then connecting = true
      elseif status == "disconnected" or status == "disconnecting" then disconnected = true end
    end
  end
  if connected then return "connected" end
  if connecting then return "connecting" end
  if disconnected then return "disconnected" end
  return seen and "unknown" or "missing"
end

local function cliState(cb)
  local cli
  for _, p in ipairs(S.vpnCLIs) do
    if hs.fs.attributes(p) then cli = p; break end
  end
  if not cli then cb("missing"); return end
  M.vpnTask = query(cli, { "state" }, parseCLI, cb)
end

local function serviceState(cb)
  if #S.vpnServiceIDs == 0 then cb("missing"); return end
  M.serviceTask = query("/usr/sbin/scutil", { "--nc", "list" }, parseServices, cb)
end

local READABLE = { connected = true, connecting = true, reconnecting = true, disconnected = true, disconnecting = true }

-- Connected if either source says so; else still connecting if either says so; else disconnected if at
-- least one source could be read; else we can't tell ("unknown" if something was asked, else "missing").
local function combine(a, b)
  if a == "connected" or b == "connected" then return "connected" end
  if a == "connecting" or a == "reconnecting" or b == "connecting" or b == "reconnecting" then return "connecting" end
  if READABLE[a] or READABLE[b] then return "disconnected" end
  return (a == "unknown" or b == "unknown") and "unknown" or "missing"
end

local function vpnState(cb)
  cliState(function(a)
    if a == "connected" then cb("connected"); return end -- the usual case: no need to ask macOS as well
    serviceState(function(b) cb(combine(a, b)) end)
  end)
end

local function enforce(apps, reason, seconds)
  local fresh = false
  for _, app in ipairs(apps) do
    local pid = app:pid()
    if not quitPids[pid] then fresh = true; quitPids[pid] = true end
    if S.forceQuit then
      -- SIGKILL: the app can't ask "quit anyway?" or finish what it is doing, even in the middle of a task.
      log.i("force quitting " .. tostring(app:name()) .. " (" .. reason .. ")")
      app:kill9()
    else
      log.i("quitting " .. tostring(app:name()) .. " (" .. reason .. ")")
      app:kill()
    end
  end
  if not S.keepBlocked then handled = true end

  -- The app may need a moment to quit, and every check until then comes back here: say it once.
  if not fresh then return end
  hs.alert.show(reason, seconds or 4)

  if not S.forceQuit and S.forceQuitAfter then
    hs.timer.doAfter(S.forceQuitAfter, function()
      if not blockedSince then return end -- situation ended (e.g. VPN connected); leave it alone
      for _, app in ipairs(runningApps()) do
        log.w("app ignored the quit request; force quitting")
        app:kill9()
      end
    end)
  end
end

local function clearBlock()
  blockedSince = nil
  handled = false
  quitPids = {}
end

----------------------------------------------------------------------
-- The check
----------------------------------------------------------------------
-- True when the Mac has no network at all: no primary interface, so Wi-Fi is off or not joined and there is
-- no wired link either. A Wi-Fi we can't name (Location Services not allowed) or an Ethernet link has one.
local function noNetwork()
  local ok, v4, v6 = pcall(hs.network.primaryInterfaces)
  return ok and not v4 and not v6
end

local function check()
  if checking then return end

  -- Test mode times out on its own; reload to go back to normal protection.
  if T.active and os.time() > T.expiresAt then hs.reload(); return end

  local ssid = hs.wifi.currentNetwork()
  if T.pretendUntrusted then ssid = ssid or "(simulated)" end

  -- No Wi-Fi name. With no network at all, the Mac has left the trusted network, so it is handled like an
  -- untrusted Wi-Fi (the VPN still allows it). Otherwise (a wired link, or Location Services not allowed so
  -- the name can't be read) there is nothing to judge. Until a trusted Wi-Fi has been saved, nothing is
  -- trusted yet, so nothing is judged either.
  local offline = false
  if not ssid then
    if S.closeWhenNoWifi and next(trustedSSIDs) ~= nil and noNetwork() then
      offline = true
    else
      clearBlock()
      return
    end
  end

  if not offline and not T.pretendUntrusted then
    -- First run: trust the Wi-Fi we're on right now.
    if next(trustedSSIDs) == nil then
      if S.learnTrusted then learnTrusted(ssid) end
      clearBlock()
      return
    end

    if trustedSSIDs[normalize(ssid)] then clearBlock(); return end
  end

  -- Untrusted Wi-Fi. Nothing to do (and no need to query the VPN) unless the app is running.
  local apps = runningApps()
  if #apps == 0 then blockedSince = nil; quitPids = {}; return end
  local alive = {}
  for _, a in ipairs(apps) do alive[a:pid()] = true end
  for pid in pairs(quitPids) do
    if not alive[pid] then quitPids[pid] = nil end -- that instance is gone; a relaunch gets its own message
  end

  checking = true
  vpnState(function(state)
    checking = false

    local unreadable = (state == "missing" or state == "unknown")
    local connecting = (state == "connecting" or state == "reconnecting")
    if not unreadable then warnedVpn = false end -- readable again: warn next time it breaks

    if state == "connected" then clearBlock(); return end

    -- Everything else counts as NOT connected: Disconnected, Connecting / Reconnecting (the VPN isn't up
    -- yet), and a state we can't read at all.
    if not S.keepBlocked and handled then return end
    local now = os.time()
    blockedSince = blockedSince or now

    if unreadable and not warnedVpn then
      warnedVpn = true
      -- Log it once. The user hears about it in the one message shown when the app is closed (below).
      log.w("can't read the Cisco VPN state (" .. state .. "); treating it as not connected")
    end

    local grace = offline and S.noWifiGraceSeconds or S.graceSeconds -- a short wait: Wi-Fi often drops briefly
    if now - blockedSince < grace then return end
    local current = runningApps()
    if #current == 0 then return end

    local why
    if unreadable then
      why = "and the Cisco VPN state can't be read (" .. state .. "), so the VPN counts as NOT connected." ..
        " Set VPN_CLI_PATHS or VPN_SERVICE_IDS in the config."
    elseif connecting then
      why = "and Cisco AnyConnect is still connecting"
    else
      why = "without Cisco AnyConnect"
    end
    local where = offline and "no Wi-Fi or wired network" or ('Wi-Fi "' .. ssid .. '"')
    enforce(current, (T.active and "[TEST] " or "") .. "Closed " .. tostring(current[1]:name()) ..
      " - " .. where .. " " .. why, unreadable and 8 or 4)
  end)
end
M._check = check -- exposed for testing

----------------------------------------------------------------------
-- Start-up
----------------------------------------------------------------------
log.i("claude-guard " .. M.version)
loadTestMode()

local count
trustedSSIDs, count = loadSSIDs()
if count == 0 then
  log.i("no trusted Wi-Fi saved yet; will learn the current one")
else
  log.i("trusted Wi-Fi name(s): " .. count)
end

if #S.bundleIDs == 0 and #S.appNames == 0 then
  log.e("no target app configured in " .. FILES.config)
  hs.alert.show("Claude guard: no target app set in " .. FILES.config, 8)
end

-- Start at login so the rule keeps working after a reboot.
hs.autoLaunch(true)

-- Reading the Wi-Fi name on macOS 14+ needs Location Services for Hammerspoon.
-- Starting (then stopping) location triggers the one-time permission prompt.
pcall(hs.location.start)
hs.timer.doAfter(3, function()
  pcall(hs.location.stop)
  local ok, status = pcall(hs.location.authorizationStatus)
  if ok and (status == "denied" or status == "restricted") then
    hs.alert.show("Claude guard: allow Location Services for Hammerspoon (needed to read the Wi-Fi name)", 10)
  end
end)

-- Triggers: Wi-Fi change and the app being launched react immediately; wake from sleep
-- and a steady poll (pollSeconds) catch everything else, including VPN changes.
M.wifiWatcher = hs.wifi.watcher.new(function() hs.timer.doAfter(0.1, check) end)
M.wifiWatcher:watchingFor({ "SSIDChange" }):start()

M.appWatcher = hs.application.watcher.new(function(_, event)
  if event == hs.application.watcher.launched then hs.timer.doAfter(0.2, check) end
end)
M.appWatcher:start()

M.sleepWatcher = hs.caffeinate.watcher.new(function(event)
  if event == hs.caffeinate.watcher.systemDidWake then hs.timer.doAfter(1, check) end
end)
M.sleepWatcher:start()

M.timer = hs.timer.doEvery(S.pollSeconds, check)

-- Auto-reload when the config, trusted list, test flag or this module changes.
local function reloadOn(dir, patterns)
  return hs.pathwatcher.new(dir, function(files)
    for _, f in ipairs(files) do
      for _, pattern in ipairs(patterns) do
        if f:match(pattern) then hs.timer.doAfter(0.5, hs.reload); return end
      end
    end
  end):start()
end
M.configWatcher = reloadOn(CONFIG_DIR, { "/config$", "/trusted_ssids%.txt$", "/test_mode$" })
M.moduleWatcher = reloadOn(hs.configdir, { "/claude_guard%.lua$" })

check()
return M
LUA_GUARD_EOF
}

# ------------------------------------------------------------------------------
# Actions
# ------------------------------------------------------------------------------
write_default_config() {
  if [ -f "$CONFIG_FILE" ]; then
    say "OK  Keeping your existing config ($CONFIG_FILE)"
    return 0
  fi
  cat > "$CONFIG_FILE" <<EOF
# Claude Guard settings. Format: KEY=value, one per line; comments go on their own line.
# Lists are comma-separated. Hammerspoon reloads by itself when you save this file.

# App(s) to quit. Match by bundle ID (most reliable) and/or app name.
# Find a bundle ID with:  osascript -e 'id of app "App Name"'
TARGET_BUNDLE_IDS=$DEFAULT_TARGET_BUNDLE_IDS
TARGET_APP_NAMES=$DEFAULT_TARGET_APP_NAMES

# Test app(s): quit instead of the target app while test mode is on, so you can try the
# rule without losing the target app. No default: set an app you don't mind closing
# (same format as above). While these are empty, test mode refuses to turn on.
TEST_BUNDLE_IDS=$DEFAULT_TEST_BUNDLE_IDS
TEST_APP_NAMES=$DEFAULT_TEST_APP_NAMES

# Path(s) to the Cisco AnyConnect / Secure Client command-line tool (vpn), tried in order.
# Full paths, not bundle IDs. Not every install has this tool (the App Store version doesn't).
VPN_CLI_PATHS=$DEFAULT_VPN_CLI_PATHS

# VPN(s) that macOS lists itself (run: scutil --nc list), for clients without a command-line tool, such as
# the App Store "Cisco Secure Client". A VPN service whose identifier or name contains one of these
# (comma-separated, any case) counts as the VPN. The VPN counts as connected if either this or the
# command-line tool says so. Leave it empty to turn this check off.
# If the VPN state can't be read at all, the VPN counts as NOT connected: you get a warning and the app
# is quit. So make sure one of the two works on your Mac (the Status action shows what it can see).
VPN_SERVICE_IDS=$DEFAULT_VPN_SERVICE_IDS

# How often to re-check, in seconds. Wi-Fi changes and app launches are caught instantly.
POLL_SECONDS=$DEFAULT_POLL_SECONDS

# Seconds on an untrusted Wi-Fi without the VPN before the app is quit. 0 = immediately.
# Raise it if AnyConnect auto-connects a few seconds after you join a network.
GRACE_SECONDS=$DEFAULT_GRACE_SECONDS

# true = also quit the app when there is no network at all: Wi-Fi off or not joined, and no wired
# (Ethernet) link. Cisco AnyConnect connected still allows it. false = only judge Wi-Fi names.
CLOSE_WHEN_NO_WIFI=$DEFAULT_CLOSE_WHEN_NO_WIFI

# Seconds to wait in that case before quitting. Short, but Wi-Fi often drops for a moment after waking
# from sleep or when roaming: raise it if the app closes when it shouldn't.
NO_WIFI_GRACE_SECONDS=$DEFAULT_NO_WIFI_GRACE_SECONDS

# true = quit the app instantly and for good (SIGKILL), even in the middle of a task, so it can't ask
# "quit anyway?". Whatever it had not saved is lost. false = ask it to quit first (it may refuse or ask),
# then force it after FORCE_QUIT_AFTER seconds.
FORCE_QUIT=$DEFAULT_FORCE_QUIT

# Only with FORCE_QUIT=false: seconds before force-quitting an app that ignores the quit request. off = never.
FORCE_QUIT_AFTER=$DEFAULT_FORCE_QUIT_AFTER

# Give up on a hung VPN status query after this many seconds.
VPN_TIMEOUT_SECONDS=$DEFAULT_VPN_TIMEOUT_SECONDS

# true = quit the app again if it's reopened while still untrusted without the VPN.
# false = quit it once, then leave it alone until the next network change.
KEEP_BLOCKED=$DEFAULT_KEEP_BLOCKED

# true = if trusted_ssids.txt is empty, trust the Wi-Fi you are on when Hammerspoon first starts.
LEARN_TRUSTED=$DEFAULT_LEARN_TRUSTED

# Test mode switches itself off after this many minutes.
TEST_EXPIRY_MINUTES=$DEFAULT_TEST_EXPIRY_MINUTES

# true = Status and Install look up the newest Claude Guard release on GitHub (one small request to
# api.github.com, at most every 6 hours) and say when a newer one exists. It only tells you: nothing is
# downloaded or installed. false = never contact GitHub.
CHECK_FOR_UPDATES=$DEFAULT_CHECK_FOR_UPDATES
EOF
  say "OK  Wrote default config ($CONFIG_FILE)"
}

set_trusted_list() {
  local given="${1:-}"
  if [ -n "$given" ]; then
    {
      echo "# Trusted Wi-Fi names, one per line. The target app closes on any other Wi-Fi unless Cisco AnyConnect is connected."
      printf '%s\n' "$given"
    } > "$SSID_FILE"
    say "OK  Trusted Wi-Fi set to: $given"
  elif has_entries "$SSID_FILE"; then
    say "OK  Keeping your existing trusted Wi-Fi list ($SSID_FILE)"
  else
    cat > "$SSID_FILE" <<'EOF'
# Trusted Wi-Fi names, one per line. The target app closes on any other Wi-Fi unless Cisco AnyConnect is connected.
# Left empty on purpose: the Wi-Fi you are connected to when Hammerspoon first starts is saved here.
EOF
    say "OK  No trusted Wi-Fi yet; the one you're connected to at first start will be saved"
  fi
}

# Settings used to live in an earlier default folder (LEGACY_GUARD_DIRS). Copy them to the current
# folder once, from the first one that has a config; the old folder is left alone.
migrate_config_dir() {
  [ -n "$LEGACY_GUARD_DIRS" ] && [ ! -f "$CONFIG_FILE" ] || return 0
  local dirs old
  IFS=: read -r -a dirs <<< "$LEGACY_GUARD_DIRS"
  for old in "${dirs[@]}"; do
    [ -n "$old" ] && [ "$old" != "$CLAUDE_GUARD_DIR" ] && [ -f "$old/config" ] || continue
    cp "$old/config" "$CONFIG_FILE"
    if [ -f "$old/trusted_ssids.txt" ] && [ ! -f "$SSID_FILE" ]; then
      cp "$old/trusted_ssids.txt" "$SSID_FILE"
    fi
    say "OK  Copied your settings from $old (you can delete that folder)"
    return 0
  done
}

# Clean up after the earlier "hotspot guard" version of this tool, if it was installed.
migrate_legacy() {
  local old_mod="$HAMMERSPOON_DIR/claude_hotspot_guard.lua"
  local old_ssids="$HAMMERSPOON_DIR/claude_guard_trusted_ssids.txt"
  if [ -f "$old_mod" ] || grep -q 'claude_hotspot_guard' "$INIT_FILE" 2>/dev/null; then
    say "Removing the earlier version of this guard..."
    if [ -f "$old_ssids" ] && ! has_entries "$SSID_FILE"; then cp "$old_ssids" "$SSID_FILE"; fi
    strip_init_block
    rm -f "$old_mod" "$old_ssids" "$HAMMERSPOON_DIR/claude_guard_ssids.txt" "$HAMMERSPOON_DIR/claude_guard_test_mode"
  fi
}

do_install() {
  [ "$(uname -s)" = "Darwin" ] || die "This script is for macOS."

  # 1) Hammerspoon first. If it isn't installed, stop here.
  ensure_hammerspoon

  # 2) Guard files
  mkdir -p "$HAMMERSPOON_DIR" "$CLAUDE_GUARD_DIR" || die "Could not create the config folders."
  migrate_config_dir
  migrate_legacy
  write_default_config

  case "$CLAUDE_GUARD_DIR" in *']==]'*) die "CLAUDE_GUARD_DIR must not contain ]==]" ;; esac
  {
    printf 'local CONFIG_DIR = [==[%s]==]\n' "$CLAUDE_GUARD_DIR"
    printf 'local GUARD_VERSION = [==[%s]==]\n' "$CLAUDE_GUARD_VERSION"
    emit_module
  } > "$MODULE_FILE.tmp" && mv "$MODULE_FILE.tmp" "$MODULE_FILE" || die "Could not write $MODULE_FILE"
  say "OK  Installed the guard module, version $CLAUDE_GUARD_VERSION ($MODULE_FILE)"

  touch "$INIT_FILE"
  if ! grep -qF -- "$BLOCK_BEGIN" "$INIT_FILE"; then
    printf '\n%s\nrequire("%s")\n%s\n' "$BLOCK_BEGIN" "$MODULE_NAME" "$BLOCK_END" >> "$INIT_FILE"
    say "OK  Added the guard to $INIT_FILE"
  fi

  set_trusted_list "${1:-}"

  # 3) Start (or restart) Hammerspoon so it loads the guard
  restart_hammerspoon

  say ""
  say "When macOS asks, allow $HS_APP_NAME: Accessibility, and Location Services"
  say "(macOS needs Location before any app can read the Wi-Fi name)."
  say "Once Location is allowed, an on-screen message shows the trusted Wi-Fi it saved."
  say "Settings: $CONFIG_FILE    Trusted Wi-Fi: $SSID_FILE"

  install_release_notice
}

# What the guard can see of the VPN right now: the AnyConnect command-line tool and/or macOS's VPN list.
vpn_status_lines() {
  local clis cli="" p state ids id matches readable=0
  local -a arr args=()

  IFS=',' read -r -a arr <<< "$(cfg_get VPN_CLI_PATHS "$DEFAULT_VPN_CLI_PATHS")"
  for p in "${arr[@]+"${arr[@]}"}"; do
    p=$(printf '%s' "$p" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    if [ -n "$p" ] && [ -x "$p" ]; then cli=$p; break; fi
  done
  if [ -n "$cli" ]; then
    state=$("$cli" state 2>/dev/null | sed -n -E 's/.*>> state:[[:space:]]*//p' | tail -n 1)
    if [ -n "$state" ]; then readable=1; say "VPN command:      $cli ($state)"
    else say "VPN command:      $cli (could not read its state)"; fi
  else
    say "VPN command:      none found (VPN_CLI_PATHS: $(cfg_get VPN_CLI_PATHS "$DEFAULT_VPN_CLI_PATHS"))"
  fi

  ids=$(cfg_get VPN_SERVICE_IDS "")
  if [ -z "$ids" ] && ! cfg_exists VPN_SERVICE_IDS; then ids=$DEFAULT_VPN_SERVICE_IDS; fi
  IFS=',' read -r -a arr <<< "$ids"
  for id in "${arr[@]+"${arr[@]}"}"; do
    id=$(printf '%s' "$id" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    if [ -n "$id" ]; then args+=(-e "$id"); fi
  done
  if [ "${#args[@]}" -eq 0 ]; then
    say "VPN services:     check is off (VPN_SERVICE_IDS is empty)"
  else
    matches=$("$SCUTIL" --nc list 2>/dev/null | grep -i -F "${args[@]}")
    if [ -n "$matches" ]; then
      readable=1
      say "VPN services:     $(printf '%s\n' "$matches" | sed -n '1p' | sed -E 's/^[[:space:]]+//')"
      printf '%s\n' "$matches" | sed -n '2,$p' | sed -E 's/^[[:space:]]+/                   /' | while IFS= read -r line; do say "$line"; done
    else
      say "VPN services:     none match VPN_SERVICE_IDS ($ids); see: scutil --nc list"
    fi
  fi
  if [ "$readable" -eq 0 ]; then
    say "                   WARNING: the guard can't read the VPN state on this Mac, so it counts the VPN as"
    say "                   NOT connected and quits the app on an untrusted Wi-Fi. Fix VPN_CLI_PATHS or VPN_SERVICE_IDS."
  fi
}

# True if dotted version $1 is newer than $2. Only the numbers count: "1.10.0" > "1.9.0", and a suffix such
# as -beta.1 is ignored.
version_newer() {
  local -a a b
  local i x y
  IFS=. read -r -a a <<< "${1%%[-+]*}"
  IFS=. read -r -a b <<< "${2%%[-+]*}"
  for i in 0 1 2 3; do
    x=${a[i]:-0}; y=${b[i]:-0}
    x=${x//[!0-9]/}; y=${y//[!0-9]/}
    x=$((10#${x:-0})); y=$((10#${y:-0}))
    [ "$x" -gt "$y" ] && return 0
    [ "$x" -lt "$y" ] && return 1
  done
  return 1
}

update_check_enabled() {
  case "$(cfg_get CHECK_FOR_UPDATES "$DEFAULT_CHECK_FOR_UPDATES" | tr '[:upper:]' '[:lower:]')" in
    1|true|yes|on) return 0 ;;
    *) return 1 ;;
  esac
}

release_url() { printf 'https://github.com/%s/releases/tag/claude-guard-v%s' "$RELEASES_REPO" "$1"; }

# Finds the newest stable Claude Guard release on GitHub and puts its version in LATEST_VERSION.
# Returns 0 if found, 2 if the repository has no such release, 1 if it can't tell (offline, rate limited, ...).
# Only tags named claude-guard-v<version> count (the repository also releases other extensions), and
# prereleases (a "-" in the version) are skipped. The answer is kept in the settings folder for
# UPDATE_CHECK_TTL seconds (10 minutes for a failure), so Status stays quick. It only reads; it never downloads
# or runs anything from GitHub.
UPDATE_CACHE_NAME=latest-release
latest_release() {
  local cache="$CLAUDE_GUARD_DIR/$UPDATE_CACHE_NAME" now at state ver body best="" t
  LATEST_VERSION=""
  now=$(date +%s)

  if [ -f "$cache" ]; then
    read -r at state ver < "$cache" || true
    case "$at" in ''|*[!0-9]*) at=0 ;; esac
    if [ "$at" -le "$now" ]; then
      case "$state" in
        ok)   if [[ "$ver" =~ ^[0-9][0-9A-Za-z.+-]*$ ]] && [ $((now - at)) -lt "$UPDATE_CHECK_TTL" ]; then LATEST_VERSION=$ver; return 0; fi ;;
        none) if [ $((now - at)) -lt "$UPDATE_CHECK_TTL" ]; then return 2; fi ;;
        fail) if [ $((now - at)) -lt 600 ]; then return 1; fi ;;
      esac
    fi
  fi

  state=fail
  if command -v curl >/dev/null 2>&1 &&
     body=$(curl -fsS --connect-timeout 2 --max-time 4 -H 'Accept: application/vnd.github+json' \
              "https://api.github.com/repos/$RELEASES_REPO/releases?per_page=50" 2>/dev/null); then
    state=none
    while IFS= read -r t; do
      case "$t" in *-*) continue ;; esac # prerelease
      if [ -z "$best" ] || version_newer "$t" "$best"; then best=$t; fi
    done < <(printf '%s' "$body" | grep -o '"tag_name"[[:space:]]*:[[:space:]]*"claude-guard-v[0-9][0-9A-Za-z.+-]*"' \
               | sed -E 's/.*claude-guard-v//; s/"$//')
    if [ -n "$best" ]; then state=ok; LATEST_VERSION=$best; fi
  fi

  if [ -d "$CLAUDE_GUARD_DIR" ]; then
    { printf '%s %s %s\n' "$now" "$state" "$LATEST_VERSION" > "$cache.$$" && mv -f "$cache.$$" "$cache"; } 2>/dev/null || rm -f "$cache.$$" 2>/dev/null
  fi
  case "$state" in ok) return 0 ;; none) return 2 ;; *) return 1 ;; esac
}

# The newest release, in words, for Status.
status_release_lines() {
  local rc=0
  if ! update_check_enabled; then
    say "Latest release:    not checked (CHECK_FOR_UPDATES is off)"
    return 0
  fi
  latest_release || rc=$?
  case "$rc" in
    0)
      if version_newer "$LATEST_VERSION" "$CLAUDE_GUARD_VERSION"; then
        say "Latest release:    $LATEST_VERSION is available (this script is $CLAUDE_GUARD_VERSION)"
        say "                   $(release_url "$LATEST_VERSION")"
        say "                   Download it, or git pull in your checkout, then run Install."
      elif version_newer "$CLAUDE_GUARD_VERSION" "$LATEST_VERSION"; then
        say "Latest release:    $LATEST_VERSION (this script, $CLAUDE_GUARD_VERSION, is newer: not released yet)"
      else
        say "Latest release:    $LATEST_VERSION (up to date)"
      fi ;;
    2) say "Latest release:    none published yet on github.com/$RELEASES_REPO" ;;
    *) say "Latest release:    couldn't check (offline, or GitHub unreachable)" ;;
  esac
}

# After Install: only speaks up when there is something to say.
install_release_notice() {
  update_check_enabled || return 0
  latest_release || return 0
  version_newer "$LATEST_VERSION" "$CLAUDE_GUARD_VERSION" || return 0
  say ""
  say "A newer Claude Guard release is available: $LATEST_VERSION (this script is $CLAUDE_GUARD_VERSION)"
  say "$(release_url "$LATEST_VERSION")"
}

# The version stamped into the installed module (empty if it was installed before versions existed).
installed_rule_version() {
  sed -n 's/^local GUARD_VERSION = \[==\[\(.*\)\]==\]$/\1/p' "$MODULE_FILE" 2>/dev/null | head -n 1
}

do_status() {
  local app mins rule
  if app=$(hs_app_path); then say "$HS_APP_NAME:      installed ($app)"; else say "$HS_APP_NAME:      NOT installed (run Install)"; fi
  if hs_running; then say "Running:          yes"; else say "Running:          no"; fi
  if [ -f "$MODULE_FILE" ] && grep -qF -- "$BLOCK_BEGIN" "$INIT_FILE" 2>/dev/null; then
    say "Guard installed:  yes"
  else
    say "Guard installed:  no (run Install)"
  fi
  say "Script version:    $CLAUDE_GUARD_VERSION"
  if [ -f "$MODULE_FILE" ]; then
    rule=$(installed_rule_version)
    if [ -z "$rule" ]; then
      say "Installed rule:    unknown (installed before versions existed): run Install to update"
    elif [ "$rule" = "$CLAUDE_GUARD_VERSION" ]; then
      say "Installed rule:    $rule"
    else
      say "Installed rule:    $rule (this script is $CLAUDE_GUARD_VERSION): run Install to update"
    fi
  fi
  status_release_lines
  say ""
  say "Settings folder:   $CLAUDE_GUARD_DIR"
  say "Target app(s):     $(cfg_get TARGET_APP_NAMES "(not set)")  [$(cfg_get TARGET_BUNDLE_IDS "-")]"
  if has_test_app; then
    say "Test app(s):       $(cfg_get TEST_APP_NAMES "-")  [$(cfg_get TEST_BUNDLE_IDS "-")]"
  else
    say "Test app(s):       none set (test mode unavailable until TEST_BUNDLE_IDS / TEST_APP_NAMES are set)"
  fi
  say "Poll / grace:      every $(cfg_get POLL_SECONDS "$DEFAULT_POLL_SECONDS")s / $(cfg_get GRACE_SECONDS "$DEFAULT_GRACE_SECONDS")s"
  say "Keep blocked:      $(cfg_get KEEP_BLOCKED "$DEFAULT_KEEP_BLOCKED")"
  say "No network:        close=$(cfg_get CLOSE_WHEN_NO_WIFI "$DEFAULT_CLOSE_WHEN_NO_WIFI"), wait $(cfg_get NO_WIFI_GRACE_SECONDS "$DEFAULT_NO_WIFI_GRACE_SECONDS")s"
  say "Force quit:        $(cfg_get FORCE_QUIT "$DEFAULT_FORCE_QUIT") (true = quit instantly with SIGKILL, no quit request)"
  vpn_status_lines
  if has_entries "$SSID_FILE"; then
    say "Trusted Wi-Fi:     $(grep -vE '^[[:space:]]*(#|$)' "$SSID_FILE" | paste -sd ',' - | sed 's/,/, /g')"
  else
    say "Trusted Wi-Fi:     none saved yet (the one you're on at first start will be learned)"
  fi
  if [ -f "$TEST_FLAG" ]; then
    mins=$(( ( $(cfg_get TEST_EXPIRY_MINUTES "$DEFAULT_TEST_EXPIRY_MINUTES") * 60 - ( $(date +%s) - $(stat -f %m "$TEST_FLAG") ) ) / 60 ))
    if [ "$mins" -gt 0 ]; then
      say "Test mode:         ON, ${mins} min left. Closing: $(cfg_get TEST_APP_NAMES "$(cfg_get TEST_BUNDLE_IDS "-")"). $(cfg_get TARGET_APP_NAMES "-") is NOT protected."
    else
      say "Test mode:         expired (cleared the next time Hammerspoon checks)"
    fi
  else
    say "Test mode:         off"
  fi
}

require_installed() {
  [ -f "$MODULE_FILE" ] || die "The guard isn't installed yet. Run Install first."
}

has_test_app() { [ -n "$(cfg_get TEST_BUNDLE_IDS "")$(cfg_get TEST_APP_NAMES "")" ]; }

do_test() {
  require_installed
  # Without a test app, test mode would leave the target unprotected and close nothing.
  has_test_app || die "No test app is set, so test mode stays off ($(cfg_get TARGET_APP_NAMES "the target app") remains protected).
Set TEST_BUNDLE_IDS and/or TEST_APP_NAMES in $CONFIG_FILE to an app you don't mind closing, then try again."
  mkdir -p "$CLAUDE_GUARD_DIR"
  case "$1" in
    test-on)  echo "test" > "$TEST_FLAG"
              say "TEST MODE ON: $(cfg_get TEST_APP_NAMES "the test app") will be quit when you're on an untrusted Wi-Fi without AnyConnect." ;;
    test-now) echo "pretend-untrusted" > "$TEST_FLAG"
              say "TEST MODE ON (pretending this Wi-Fi is untrusted): $(cfg_get TEST_APP_NAMES "the test app") will be quit as soon as AnyConnect is found disconnected." ;;
  esac
  say "$(cfg_get TARGET_APP_NAMES "The target app") is NOT protected while test mode is on. It switches itself off after $(cfg_get TEST_EXPIRY_MINUTES "$DEFAULT_TEST_EXPIRY_MINUTES") minutes, or run this again with \"Test mode: off\"."
  hs_running || say "!!  $HS_APP_NAME isn't running; it takes effect once it starts."
}

do_test_off() {
  rm -f "$TEST_FLAG"
  say "Test mode OFF. $(cfg_get TARGET_APP_NAMES "The target app") is protected again."
  hs_running || say "!!  $HS_APP_NAME isn't running, so nothing is being enforced right now."
}

do_uninstall() {
  strip_init_block
  rm -f "$MODULE_FILE" "$TEST_FLAG"
  say "OK  Removed the guard from $HS_APP_NAME."
  say "    Kept $CLAUDE_GUARD_DIR (your settings and trusted Wi-Fi list); delete that folder if you don't need it."
  say "    $HS_APP_NAME itself was left installed."
  if hs_running; then
    HS_APP="$(hs_app_path || true)"
    restart_hammerspoon
  fi
}

usage() {
  cat <<USAGE
Usage: claude-guard.sh <action> [trusted Wi-Fi name]

Actions:
  install [name]  Install or update Hammerspoon and the rule. A name replaces the trusted
                  Wi-Fi list; without one, the Wi-Fi you're on is learned on first start.
  status          Show whether it is installed and running, the settings, test mode and the newest release.
  version         Print the version of this script.
  test-on         Test mode: quit the configured test app instead of the target app.
  test-now        Test mode, pretending the current Wi-Fi is untrusted.
  test-off        Turn test mode off (the target app is protected again).
  uninstall       Remove the rule (keeps your settings and Hammerspoon).
  help            Show this text.

Settings live in $CLAUDE_GUARD_DIR (set CLAUDE_GUARD_DIR to use another folder).
USAGE
}

main() {
  case "${1:-}" in
    install)   do_install "${2:-}" ;;
    status)    do_status ;;
    version|-v|--version) say "claude-guard $CLAUDE_GUARD_VERSION" ;;
    test-on|test-now) do_test "$1" ;;
    test-off)  do_test_off ;;
    uninstall) do_uninstall ;;
    ""|help|-h|--help) usage ;;
    *)         { say "Unknown action: $1"; say; usage; } >&2; exit 2 ;;
  esac
}

main "$@"
