#!/bin/bash
#
# claude-guard.sh - quit an app (Claude desktop by default) and command-line tools (Claude Code), and
# block their domains in /etc/hosts, the moment this Mac is on a Wi-Fi network that isn't trusted and
# Cisco AnyConnect isn't connected.
#
# Installs Hammerspoon first (and waits for it), then a small Hammerspoon rule that does the
# watching. Plain bash for macOS: run it from a terminal or from any launcher; it depends on
# none of them.
#
# Usage: claude-guard.sh <action> [trusted Wi-Fi name]      (run it with "help" for the actions)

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
: "${HOSTS_HELPER:=/Library/PrivilegedHelperTools/claude-guard-hosts}"  # root-owned helper that edits /etc/hosts (installed only if BLOCK_DOMAINS is set)
: "${LEGACY_HOSTS_HELPERS=/usr/local/libexec/claude-guard-hosts}"     # earlier helper locations (colon-separated), removed on install
: "${HOSTS_SUDOERS:=/etc/sudoers.d/claude-guard}"         # lets Hammerspoon run that one helper without a password

# Defaults written into the config file the first time you install:
: "${DEFAULT_TARGET_BUNDLE_IDS:=com.anthropic.claudefordesktop}"
: "${DEFAULT_TARGET_APP_NAMES:=Claude}"
: "${DEFAULT_TARGET_PROCESS_NAMES:=claude,@anthropic-ai/claude-code/cli.js}"  # command-line tools to quit (Claude Code, native and npm)
: "${DEFAULT_BLOCK_DOMAINS:=api.anthropic.com,console.anthropic.com,statsig.anthropic.com,anthropic.com,www.anthropic.com,claude.ai,www.claude.ai,api.claude.ai,claude.com,www.claude.com,platform.claude.com}"
: "${DEFAULT_TEST_BUNDLE_IDS:=}"                     # no default test app: set one to use test mode
: "${DEFAULT_TEST_APP_NAMES:=}"
: "${DEFAULT_VPN_CLI_PATHS:=/opt/cisco/secureclient/bin/vpn,/opt/cisco/anyconnect/bin/vpn}"
: "${DEFAULT_VPN_SERVICE_IDS:=com.cisco.anyconnect,com.cisco.secureclient}"
: "${DEFAULT_POLL_SECONDS:=1}"
: "${DEFAULT_GRACE_SECONDS:=0}"
: "${DEFAULT_FORCE_QUIT_AFTER:=2}"
: "${DEFAULT_VPN_TIMEOUT_SECONDS:=3}"
: "${DEFAULT_KEEP_BLOCKED:=true}"
: "${DEFAULT_LEARN_TRUSTED:=true}"
: "${DEFAULT_TEST_EXPIRY_MINUTES:=120}"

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
-- Quits a target app (and target command-line processes, e.g. Claude Code) and blocks a list of
-- domains in /etc/hosts when BOTH are true:
--   1. the Mac is on a Wi-Fi network that is not trusted
--   2. Cisco AnyConnect / Secure Client is not connected
--
-- Every setting lives in <config dir>/config (key=value). Trusted Wi-Fi names
-- live in <config dir>/trusted_ssids.txt (one per line). If that list is empty the
-- Wi-Fi you're on at first start is saved as trusted.
-- CONFIG_DIR, HOSTS_HELPER and DEFAULTS (the DEFAULT_* values of claude-guard.sh) are defined at the
-- top of this file by the installer, so the defaults live in one place.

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
  if not f then return cfg, false end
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
  return cfg, true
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

local cfg, hasConfig = readConfig()
-- An absent key takes the default; an explicit empty value turns a list (and the feature) off.
local function get(k) if cfg[k] == nil then return DEFAULTS[k] end return cfg[k] end
local S = {
  targetBundleIDs   = list(get("TARGET_BUNDLE_IDS")),
  targetAppNames    = list(get("TARGET_APP_NAMES")),
  targetProcesses   = list(get("TARGET_PROCESS_NAMES")),
  blockDomains      = list(get("BLOCK_DOMAINS")),
  testBundleIDs     = list(get("TEST_BUNDLE_IDS")),
  testAppNames      = list(get("TEST_APP_NAMES")),
  vpnCLIs           = list(get("VPN_CLI_PATHS")),
  vpnServiceIDs     = list(get("VPN_SERVICE_IDS")),
  pollSeconds       = math.max(0.2, num(get("POLL_SECONDS"), tonumber(DEFAULTS.POLL_SECONDS))),
  graceSeconds      = math.max(0, num(get("GRACE_SECONDS"), tonumber(DEFAULTS.GRACE_SECONDS))),
  forceQuitAfter    = optionalSeconds(get("FORCE_QUIT_AFTER"), tonumber(DEFAULTS.FORCE_QUIT_AFTER)),
  vpnTimeoutSeconds = math.max(1, num(get("VPN_TIMEOUT_SECONDS"), tonumber(DEFAULTS.VPN_TIMEOUT_SECONDS))),
  keepBlocked       = bool(get("KEEP_BLOCKED"), bool(DEFAULTS.KEEP_BLOCKED, true)),
  learnTrusted      = bool(get("LEARN_TRUSTED"), bool(DEFAULTS.LEARN_TRUSTED, true)),
  testExpirySeconds = num(get("TEST_EXPIRY_MINUTES"), tonumber(DEFAULTS.TEST_EXPIRY_MINUTES)) * 60,
}
S.bundleIDs = S.targetBundleIDs
S.appNames  = S.targetAppNames
S.processes = S.targetProcesses
M.settings  = S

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
local hostsBlocked = nil     -- nil = unknown (startup, or the last change failed): the next check sets it
local warnedHosts  = false
local hostsRetryAt = 0       -- after a failed change, wait until then (backoff doubles up to 5 min)
local hostsBackoff = 5
local lastVpnQuery = 0
-- shortcut: with nothing to quit running, domain blocking re-asks the VPN only every 10 s, so lifting the
-- block after the VPN connects can lag up to 10 s. Make it a setting if that matters.
local IDLE_VPN_SECONDS = 10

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
  S.processes = {} -- test mode never touches the real targets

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

-- Command-line processes. A plain name matches a command whose first word is NAME or ends in /NAME
-- (Claude Code runs as "claude"); an entry with a "/" matches anywhere in the command line
-- (e.g. "@anthropic-ai/claude-code/cli.js" for "node .../cli.js").
-- Returned as objects with the same methods enforce() uses on hs.application objects.
local function runningProcesses()
  local found = {}
  for _, name in ipairs(S.processes) do
    if name:match("^[%w._@/-]+$") then -- keeps the pgrep pattern below safe to quote
      local function esc(x) return (x:gsub("%.", "\\.")) end
      local pattern
      if name:find("/", 1, true) then
        -- "[c]ode" matches "code" but not the pattern text itself, so pgrep's own shell isn't found.
        pattern = "[" .. name:sub(1, 1) .. "]" .. esc(name:sub(2))
      else
        pattern = "^([^ ]*/)?" .. esc(name) .. "( |$)"
      end
      local out = hs.execute("/usr/bin/pgrep -f '" .. pattern .. "'") or ""
      for pid in out:gmatch("%d+") do
        local n = tonumber(pid)
        table.insert(found, {
          pid   = function() return n end,
          name  = function() return name end,
          kill  = function() hs.execute("/bin/kill -TERM " .. n) end,
          kill9 = function() hs.execute("/bin/kill -KILL " .. n) end,
        })
      end
    else
      log.w("ignoring TARGET_PROCESS_NAMES entry " .. name .. " (letters, digits and . _ @ / - only)")
    end
  end
  return found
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
  for _, p in ipairs(runningProcesses()) do add(p) end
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
    log.i("quitting " .. tostring(app:name()) .. " (" .. reason .. ")")
    app:kill()
  end
  if not S.keepBlocked then handled = true end

  -- The app may need a moment to quit, and every check until then comes back here: say it once.
  if not fresh then return end
  hs.alert.show(reason, seconds or 4)

  if S.forceQuitAfter then
    hs.timer.doAfter(S.forceQuitAfter, function()
      if not blockedSince then return end -- situation ended (e.g. VPN connected); leave it alone
      for _, app in ipairs(runningApps()) do
        log.w("app ignored the quit request; force quitting")
        app:kill9()
      end
    end)
  end
end

-- Adds (block = true) or removes the managed block in /etc/hosts, through the root helper that install
-- sets up (the domains are built into the helper). Only runs when the wanted state changes.
local function setHosts(block)
  if #S.blockDomains == 0 or T.active then block = false end
  if hostsBlocked == block or os.time() < hostsRetryAt then return end
  hostsBlocked = block
  if not hs.fs.attributes(HOSTS_HELPER) then
    if block and not warnedHosts then
      warnedHosts = true
      log.e("BLOCK_DOMAINS is set but " .. HOSTS_HELPER .. " is missing; run Install")
      hs.alert.show("Claude guard: can't block domains - run Install to set up the hosts helper", 8)
    end
    return
  end
  local function failed(why)
    hostsBlocked = nil -- try again after the backoff
    hostsRetryAt = os.time() + hostsBackoff
    hostsBackoff = math.min(hostsBackoff * 2, 300)
    log.e("hosts helper failed: " .. why)
    if not warnedHosts then
      warnedHosts = true
      hs.alert.show("Claude guard: couldn't change /etc/hosts (" .. why .. ")", 8)
    end
  end
  M.hostsTask = hs.task.new("/usr/bin/sudo", function(code, _, err)
    if code ~= 0 then failed(trim(err or "") ~= "" and trim(err) or ("exit " .. tostring(code))); return end
    hostsBackoff, warnedHosts = 5, false
    log.i(block and "blocked domains in /etc/hosts" or "unblocked domains in /etc/hosts")
  end, { "-n", HOSTS_HELPER, block and "block" or "unblock" })
  if not (M.hostsTask and M.hostsTask:start()) then failed("could not start sudo") end
end

local function clearBlock()
  blockedSince = nil
  handled = false
  quitPids = {}
  setHosts(false)
end

----------------------------------------------------------------------
-- The check
----------------------------------------------------------------------
-- force = true for events that need an answer now (Wi-Fi change, wake, start-up).
local function check(force)
  if checking then return end

  -- Test mode times out on its own; reload to go back to normal protection.
  if T.active and os.time() > T.expiresAt then hs.reload(); return end

  local ssid = hs.wifi.currentNetwork()
  if T.pretendUntrusted then ssid = ssid or "(simulated)" end

  -- No Wi-Fi name (Wi-Fi off, not joined, or Location permission missing): nothing to judge.
  if not ssid then clearBlock(); return end

  if not T.pretendUntrusted then
    -- First run: trust the Wi-Fi we're on right now.
    if next(trustedSSIDs) == nil then
      if S.learnTrusted then learnTrusted(ssid) end
      clearBlock()
      return
    end

    if trustedSSIDs[normalize(ssid)] then clearBlock(); return end
  end

  -- Untrusted Wi-Fi. Nothing to do (and no need to query the VPN) unless the app is running or
  -- domains have to be blocked.
  local apps = runningApps()
  local blocking = #S.blockDomains > 0 and not T.active
  if #apps == 0 and not blocking then blockedSince = nil; quitPids = {}; return end
  -- Nothing to quit, only domains to (un)block: don't ask the VPN on every poll.
  if #apps == 0 and not force and os.time() - lastVpnQuery < IDLE_VPN_SECONDS then return end
  lastVpnQuery = os.time()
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

    if now - blockedSince < S.graceSeconds then return end
    setHosts(true)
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
    enforce(current, (T.active and "[TEST] " or "") .. "Closed " .. tostring(current[1]:name()) ..
      ' - Wi-Fi "' .. ssid .. '" ' .. why, unreadable and 8 or 4)
  end)
end
M._check = check -- exposed for testing

----------------------------------------------------------------------
-- Start-up
----------------------------------------------------------------------
loadTestMode()

local count
trustedSSIDs, count = loadSSIDs()
if count == 0 then
  log.i("no trusted Wi-Fi saved yet; will learn the current one")
else
  log.i("trusted Wi-Fi name(s): " .. count)
end

if not hasConfig then
  log.e("no config at " .. FILES.config .. "; using the defaults")
  hs.alert.show("Claude guard: no config found at " .. FILES.config .. " - using the defaults. Run Install.", 8)
elseif #S.bundleIDs == 0 and #S.appNames == 0 and #S.processes == 0 then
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
M.wifiWatcher = hs.wifi.watcher.new(function() hs.timer.doAfter(0.1, function() check(true) end) end)
M.wifiWatcher:watchingFor({ "SSIDChange" }):start()

M.appWatcher = hs.application.watcher.new(function(_, event)
  if event == hs.application.watcher.launched then hs.timer.doAfter(0.2, function() check(false) end) end
end)
M.appWatcher:start()

M.sleepWatcher = hs.caffeinate.watcher.new(function(event)
  if event == hs.caffeinate.watcher.systemDidWake then hs.timer.doAfter(1, function() check(true) end) end
end)
M.sleepWatcher:start()

M.timer = hs.timer.doEvery(S.pollSeconds, function() check(false) end)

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

check(true)
return M
LUA_GUARD_EOF
}

# ------------------------------------------------------------------------------
# Domain blocking (/etc/hosts)
#
# Hammerspoon runs as you and can't edit /etc/hosts, so install puts a small root-owned helper in
# $HOSTS_HELPER plus a sudoers rule that lets you run exactly "<helper> block" and "<helper> unblock"
# without a password. The domains are written into the helper at install time; it takes nothing else
# from the caller, sets its own PATH, and only adds or removes its own marked block.
# ------------------------------------------------------------------------------
DOMAIN_RE='^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$'

# The helper script, with the given (already validated) domains built in.
emit_hosts_helper() {
  printf '#!/bin/bash -p\n'
  printf '# claude-guard-hosts (installed by claude-guard.sh): adds or removes claude-guard'"'"'s block in /etc/hosts.\n'
  printf '# Usage: claude-guard-hosts block|unblock. Re-run claude-guard.sh install to change the domains.\n'
  printf 'DOMAINS=(%s)\n' "$*"
cat <<'HOSTS_HELPER_EOF'
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin   # never trust the caller's PATH: this runs as root
HOSTS=/etc/hosts
BEGIN="# >>> claude-guard >>>"
END="# <<< claude-guard <<<"
case "${1:-}" in block|unblock) ;; *) echo "usage: $0 block|unblock" >&2; exit 2 ;; esac
[ "$#" -eq 1 ] || { echo "usage: $0 block|unblock (the domains are built in)" >&2; exit 2; }
# A start marker without an end marker after it: stripping would delete every line below it.
/usr/bin/awk -v b="$BEGIN" -v e="$END" '$0 == b { open = 1 } $0 == e { open = 0 } END { exit open }' "$HOSTS" \
  || { echo "the claude-guard end marker is missing in $HOSTS; fix the file by hand" >&2; exit 3; }
tmp=$(/usr/bin/mktemp /etc/hosts.claude-guard.XXXXXX)
trap '/bin/rm -f "$tmp"' EXIT
/usr/bin/awk -v b="$BEGIN" -v e="$END" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip' "$HOSTS" > "$tmp"
if [ "$1" = block ] && [ "${#DOMAINS[@]}" -gt 0 ]; then
  { echo "$BEGIN"; for d in "${DOMAINS[@]}"; do printf '0.0.0.0 %s\n:: %s\n' "$d" "$d"; done; echo "$END"; } >> "$tmp"
fi
/usr/bin/cmp -s "$tmp" "$HOSTS" && exit 0
/bin/cat "$tmp" > "$HOSTS"   # rewrite in place: keeps the file's owner and permissions
/usr/bin/dscacheutil -flushcache 2>/dev/null || true
/usr/bin/killall -HUP mDNSResponder 2>/dev/null || true
HOSTS_HELPER_EOF
}

# The domains the rule will block: the config value, the default if the key is absent, empty if set empty.
block_domains() {
  if cfg_exists BLOCK_DOMAINS; then cfg_get BLOCK_DOMAINS ""; else printf '%s' "$DEFAULT_BLOCK_DOMAINS"; fi
}

# block_domains as space-separated, trimmed names; fails on anything that isn't a plain domain name.
domain_words() {
  local arr d out=()
  IFS=',' read -r -a arr <<< "$(block_domains)"
  for d in "${arr[@]+"${arr[@]}"}"; do
    d=$(printf '%s' "$d" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
    [ -z "$d" ] && continue
    [[ "$d" =~ $DOMAIN_RE ]] || { say "!!  BLOCK_DOMAINS: not a domain name: $d"; return 1; }
    out+=("$d")
  done
  printf '%s' "${out[*]+"${out[*]}"}"
}

# The domains built into the installed helper (empty if there is none).
helper_domains() { sed -n -E 's/^DOMAINS=\((.*)\)$/\1/p' "$HOSTS_HELPER" 2>/dev/null; }

# Runs a shell command as root through the macOS password dialog (works from a terminal and from Raycast).
as_admin() {
  local escaped=${1//\\/\\\\}
  escaped=${escaped//\"/\\\"}
  osascript -e "do shell script \"$escaped\" with administrator privileges" >/dev/null
}

# Installs (or updates) the helper and its sudoers rule. Skipped when nothing would change. The files'
# content travels inside the root command (base64), so nothing you own is copied as root.
install_hosts_helper() {
  local words user helper sudoers legacy="" old_ifs p rm_legacy=""
  words=$(domain_words) || { say "!!  Domain blocking was NOT set up. Fix BLOCK_DOMAINS and run Install again."; return 0; }
  if [ -z "$words" ]; then
    say "OK  Domain blocking is off (BLOCK_DOMAINS is empty)"
    return 0
  fi
  user=$(id -un)
  [[ "$user" =~ ^[A-Za-z0-9._-]+$ ]] || { say "!!  Unusual user name ($user); skipped domain blocking."; return 0; }
  [[ "$HOSTS_HELPER" =~ ^/[A-Za-z0-9._/-]+$ ]] || { say "!!  HOSTS_HELPER must be a plain absolute path; skipped domain blocking."; return 0; }
  helper=$(emit_hosts_helper "$words")
  sudoers="$user ALL=(root) NOPASSWD: $HOSTS_HELPER block, $HOSTS_HELPER unblock"

  old_ifs=$IFS; IFS=':'
  for p in $LEGACY_HOSTS_HELPERS; do
    [ -n "$p" ] && [ "$p" != "$HOSTS_HELPER" ] && [ -e "$p" ] && legacy="$legacy '$p'"
  done
  IFS=$old_ifs

  if printf '%s\n' "$helper" | cmp -s - "$HOSTS_HELPER" && sudo -n -l "$HOSTS_HELPER" block >/dev/null 2>&1 && [ -z "$legacy" ]; then
    say "OK  Domain blocking helper is up to date ($HOSTS_HELPER)"
    return 0
  fi
  [ -n "$legacy" ] && rm_legacy="; /bin/rm -f $legacy"
  say "Setting up domain blocking: macOS will ask for your password once..."
  if as_admin "set -e; d=\$(/usr/bin/mktemp -d /private/var/tmp/claude-guard.XXXXXX); trap '/bin/rm -rf \"\$d\"' EXIT; \
echo $(printf '%s\n' "$helper" | base64 | tr -d '\n') | /usr/bin/base64 -D > \"\$d/helper\"; \
echo $(printf '%s\n' "$sudoers" | base64 | tr -d '\n') | /usr/bin/base64 -D > \"\$d/sudoers\"; \
/usr/sbin/visudo -cqf \"\$d/sudoers\"; /bin/mkdir -p '$(dirname "$HOSTS_HELPER")'; \
/usr/bin/install -o root -g wheel -m 755 \"\$d/helper\" '$HOSTS_HELPER'; \
/usr/bin/install -o root -g wheel -m 440 \"\$d/sudoers\" '$HOSTS_SUDOERS'$rm_legacy"; then
    say "OK  Installed the domain blocking helper ($HOSTS_HELPER, $HOSTS_SUDOERS)"
  else
    say "!!  Domain blocking was NOT set up (password dialog cancelled or failed). Run Install again to retry."
  fi
}

# Removes the hosts block, the helper (and earlier copies) and the sudoers rule.
uninstall_hosts_helper() {
  local files="" p old_ifs=$IFS
  IFS=':'
  for p in "$HOSTS_HELPER" $LEGACY_HOSTS_HELPERS "$HOSTS_SUDOERS"; do
    [ -n "$p" ] && [ -e "$p" ] && files="$files '$p'"
  done
  IFS=$old_ifs
  [ -n "$files" ] || return 0
  sudo -n "$HOSTS_HELPER" unblock >/dev/null 2>&1
  if as_admin "/bin/rm -f$files"; then
    say "OK  Removed the domain blocking helper (and its block in /etc/hosts)"
  else
    say "!!  Could not remove$files (password dialog cancelled). Run Uninstall again."
  fi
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

# Command-line process(es) to quit, e.g. Claude Code ("claude"). A process counts when its command
# starts with this name or a path ending in /name. Empty = off.
TARGET_PROCESS_NAMES=$DEFAULT_TARGET_PROCESS_NAMES

# Domains blocked in /etc/hosts while the app is being blocked (untrusted Wi-Fi without the VPN), so
# nothing on this Mac can reach them. Exact names, no wildcards. Empty = off. Needs Install to set up
# a small root-owned helper (it asks for your password once).
BLOCK_DOMAINS=$DEFAULT_BLOCK_DOMAINS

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

# Seconds before force-quitting an app that ignores the quit request. off = never.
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

  local v
  for v in CLAUDE_GUARD_DIR HOSTS_HELPER $(compgen -v DEFAULT_); do
    case "${!v}" in *']==]'*) die "$v must not contain ]==]" ;; esac
  done
  {
    printf 'local CONFIG_DIR = [==[%s]==]\n' "$CLAUDE_GUARD_DIR"
    printf 'local HOSTS_HELPER = [==[%s]==]\n' "$HOSTS_HELPER"
    printf 'local DEFAULTS = {'
    for v in $(compgen -v DEFAULT_); do printf ' %s = [==[%s]==],' "${v#DEFAULT_}" "${!v}"; done
    printf ' }\n'
    emit_module
  } > "$MODULE_FILE.tmp" && mv "$MODULE_FILE.tmp" "$MODULE_FILE" || die "Could not write $MODULE_FILE"
  say "OK  Installed the guard module ($MODULE_FILE)"

  touch "$INIT_FILE"
  if ! grep -qF -- "$BLOCK_BEGIN" "$INIT_FILE"; then
    printf '\n%s\nrequire("%s")\n%s\n' "$BLOCK_BEGIN" "$MODULE_NAME" "$BLOCK_END" >> "$INIT_FILE"
    say "OK  Added the guard to $INIT_FILE"
  fi

  set_trusted_list "${1:-}"
  install_hosts_helper

  # 3) Start (or restart) Hammerspoon so it loads the guard
  restart_hammerspoon

  say ""
  say "When macOS asks, allow $HS_APP_NAME: Accessibility, and Location Services"
  say "(macOS needs Location before any app can read the Wi-Fi name)."
  say "Once Location is allowed, an on-screen message shows the trusted Wi-Fi it saved."
  say "Settings: $CONFIG_FILE    Trusted Wi-Fi: $SSID_FILE"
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

do_status() {
  local app mins
  if app=$(hs_app_path); then say "$HS_APP_NAME:      installed ($app)"; else say "$HS_APP_NAME:      NOT installed (run Install)"; fi
  if hs_running; then say "Running:          yes"; else say "Running:          no"; fi
  if [ -f "$MODULE_FILE" ] && grep -qF -- "$BLOCK_BEGIN" "$INIT_FILE" 2>/dev/null; then
    say "Guard installed:  yes"
  else
    say "Guard installed:  no (run Install)"
  fi
  say ""
  say "Settings folder:   $CLAUDE_GUARD_DIR"
  say "Target app(s):     $(cfg_get TARGET_APP_NAMES "(not set)")  [$(cfg_get TARGET_BUNDLE_IDS "-")]"
  if cfg_exists TARGET_PROCESS_NAMES; then
    say "Target processes:  $(cfg_get TARGET_PROCESS_NAMES "none")"
  else
    say "Target processes:  $DEFAULT_TARGET_PROCESS_NAMES"
  fi
  if [ -z "$(block_domains)" ]; then
    say "Blocked domains:   off"
  else
    say "Blocked domains:   $(block_domains | sed 's/,/, /g')"
    if [ ! -x "$HOSTS_HELPER" ]; then say "                   helper NOT installed (run Install)"
    elif [ "$(helper_domains)" != "$(domain_words 2>/dev/null)" ]; then say "                   helper blocks different domains ($(helper_domains)); run Install to update it"
    elif grep -qF "# >>> claude-guard >>>" /etc/hosts 2>/dev/null; then say "                   BLOCKED right now (/etc/hosts)"
    else say "                   not blocked right now"; fi
  fi
  if has_test_app; then
    say "Test app(s):       $(cfg_get TEST_APP_NAMES "-")  [$(cfg_get TEST_BUNDLE_IDS "-")]"
  else
    say "Test app(s):       none set (test mode unavailable until TEST_BUNDLE_IDS / TEST_APP_NAMES are set)"
  fi
  say "Poll / grace:      every $(cfg_get POLL_SECONDS "$DEFAULT_POLL_SECONDS")s / $(cfg_get GRACE_SECONDS "$DEFAULT_GRACE_SECONDS")s"
  say "Keep blocked:      $(cfg_get KEEP_BLOCKED "$DEFAULT_KEEP_BLOCKED")"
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
  uninstall_hosts_helper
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
  status          Show whether it is installed and running, the settings and test mode.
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
    test-on|test-now) do_test "$1" ;;
    test-off)  do_test_off ;;
    uninstall) do_uninstall ;;
    ""|help|-h|--help) usage ;;
    *)         { say "Unknown action: $1"; say; usage; } >&2; exit 2 ;;
  esac
}

main "$@"
