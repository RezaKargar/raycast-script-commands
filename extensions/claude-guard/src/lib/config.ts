// Reads and writes Claude Guard's config (KEY=value lines) and its trusted Wi-Fi list.
// Pure functions only (no Raycast imports), so they can be tested on their own.
//
// The config format is shared with claude-guard.sh and the Hammerspoon rule: one KEY=value per line,
// comments on their own line, the last assignment of a key wins, lists are comma-separated.

export type Settings = {
  targetBundleIds: string;
  targetAppNames: string;
  testBundleIds: string;
  testAppNames: string;
  vpnCliPaths: string;
  vpnServiceIds: string;
  pollSeconds: string;
  graceSeconds: string;
  noWifiGraceSeconds: string;
  forceQuitAfter: string;
  vpnTimeoutSeconds: string;
  testExpiryMinutes: string;
  keepBlocked: boolean;
  learnTrusted: boolean;
  closeWhenNoWifi: boolean;
  forceQuit: boolean;
  checkForUpdates: boolean;
  /** One Wi-Fi name per line. Stored in trusted_ssids.txt, not in the config file. */
  trustedSsids: string;
};

// Same defaults as the DEFAULT_* values at the top of claude-guard.sh.
export const DEFAULT_SETTINGS: Settings = {
  targetBundleIds: "com.anthropic.claudefordesktop",
  targetAppNames: "Claude",
  testBundleIds: "",
  testAppNames: "",
  vpnCliPaths: "/opt/cisco/secureclient/bin/vpn,/opt/cisco/anyconnect/bin/vpn",
  vpnServiceIds: "com.cisco.anyconnect,com.cisco.secureclient",
  pollSeconds: "1",
  graceSeconds: "0",
  noWifiGraceSeconds: "1",
  forceQuitAfter: "2",
  vpnTimeoutSeconds: "3",
  testExpiryMinutes: "120",
  keepBlocked: true,
  learnTrusted: true,
  closeWhenNoWifi: true,
  forceQuit: true,
  checkForUpdates: true,
  trustedSsids: "",
};

type StringProp = Exclude<
  keyof Settings,
  "keepBlocked" | "learnTrusted" | "closeWhenNoWifi" | "forceQuit" | "checkForUpdates" | "trustedSsids"
>;
type BoolProp = "keepBlocked" | "learnTrusted" | "closeWhenNoWifi" | "forceQuit" | "checkForUpdates";

type Entry =
  | { key: string; prop: StringProp; kind: "string"; comment: string[] }
  | { key: string; prop: BoolProp; kind: "bool"; comment: string[] };

// Order and comments of a freshly written config file.
const ENTRIES: Entry[] = [
  {
    key: "TARGET_BUNDLE_IDS",
    prop: "targetBundleIds",
    kind: "string",
    comment: [
      "App(s) to quit. Match by bundle ID (most reliable) and/or app name.",
      "Find a bundle ID with:  osascript -e 'id of app \"App Name\"'",
    ],
  },
  { key: "TARGET_APP_NAMES", prop: "targetAppNames", kind: "string", comment: [] },
  {
    key: "TEST_BUNDLE_IDS",
    prop: "testBundleIds",
    kind: "string",
    comment: [
      "Test app(s): quit instead of the target app while test mode is on, so you can try the",
      "rule without losing the target app. No default: set an app you don't mind closing",
      "(same format as above). While these are empty, test mode refuses to turn on.",
    ],
  },
  { key: "TEST_APP_NAMES", prop: "testAppNames", kind: "string", comment: [] },
  {
    key: "VPN_CLI_PATHS",
    prop: "vpnCliPaths",
    kind: "string",
    comment: [
      "Path(s) to the Cisco AnyConnect / Secure Client command-line tool (vpn), tried in order.",
      "Full paths, not bundle IDs. Not every install has this tool (the App Store version doesn't).",
    ],
  },
  {
    key: "VPN_SERVICE_IDS",
    prop: "vpnServiceIds",
    kind: "string",
    comment: [
      "VPN(s) that macOS lists itself (run: scutil --nc list), for clients without a command-line tool, such as",
      'the App Store "Cisco Secure Client". A VPN service whose identifier or name contains one of these',
      "(comma-separated, any case) counts as the VPN. The VPN counts as connected if either this or the",
      "command-line tool says so. Leave it empty to turn this check off.",
      "If the VPN state can't be read at all, the VPN counts as NOT connected: you get a warning and the app",
      "is quit. So make sure one of the two works on your Mac (the Status action shows what it can see).",
    ],
  },
  {
    key: "POLL_SECONDS",
    prop: "pollSeconds",
    kind: "string",
    comment: ["How often to re-check, in seconds. Wi-Fi changes and app launches are caught instantly."],
  },
  {
    key: "GRACE_SECONDS",
    prop: "graceSeconds",
    kind: "string",
    comment: [
      "Seconds on an untrusted Wi-Fi without the VPN before the app is quit. 0 = immediately.",
      "Raise it if AnyConnect auto-connects a few seconds after you join a network.",
    ],
  },
  {
    key: "CLOSE_WHEN_NO_WIFI",
    prop: "closeWhenNoWifi",
    kind: "bool",
    comment: [
      "true = also quit the app when there is no network at all: Wi-Fi off or not joined, and no wired",
      "(Ethernet) link. Cisco AnyConnect connected still allows it. false = only judge Wi-Fi names.",
    ],
  },
  {
    key: "NO_WIFI_GRACE_SECONDS",
    prop: "noWifiGraceSeconds",
    kind: "string",
    comment: [
      "Seconds to wait in that case before quitting. Short, but Wi-Fi often drops for a moment after waking",
      "from sleep or when roaming: raise it if the app closes when it shouldn't.",
    ],
  },
  {
    key: "FORCE_QUIT",
    prop: "forceQuit",
    kind: "bool",
    comment: [
      "true = quit the app instantly and for good (SIGKILL), even in the middle of a task, so it can't ask",
      '"quit anyway?". Whatever it had not saved is lost. false = ask it to quit first (it may refuse or ask),',
      "then force it after FORCE_QUIT_AFTER seconds.",
    ],
  },
  {
    key: "FORCE_QUIT_AFTER",
    prop: "forceQuitAfter",
    kind: "string",
    comment: [
      "Only with FORCE_QUIT=false: seconds before force-quitting an app that ignores the quit request. off = never.",
    ],
  },
  {
    key: "VPN_TIMEOUT_SECONDS",
    prop: "vpnTimeoutSeconds",
    kind: "string",
    comment: ["Give up on a hung VPN status query after this many seconds."],
  },
  {
    key: "KEEP_BLOCKED",
    prop: "keepBlocked",
    kind: "bool",
    comment: [
      "true = quit the app again if it's reopened while still untrusted without the VPN.",
      "false = quit it once, then leave it alone until the next network change.",
    ],
  },
  {
    key: "LEARN_TRUSTED",
    prop: "learnTrusted",
    kind: "bool",
    comment: ["true = if trusted_ssids.txt is empty, trust the Wi-Fi you are on when Hammerspoon first starts."],
  },
  {
    key: "TEST_EXPIRY_MINUTES",
    prop: "testExpiryMinutes",
    kind: "string",
    comment: ["Test mode switches itself off after this many minutes."],
  },
  {
    key: "CHECK_FOR_UPDATES",
    prop: "checkForUpdates",
    kind: "bool",
    comment: [
      "true = Status and Install look up the newest Claude Guard release on GitHub (one small request to",
      "api.github.com, at most every 6 hours) and say when a newer one exists. It only tells you: nothing is",
      "downloaded or installed. false = never contact GitHub.",
    ],
  },
];

const FRESH_HEADER = [
  "# Claude Guard settings. Format: KEY=value, one per line; comments go on their own line.",
  "# Lists are comma-separated. Hammerspoon reloads by itself when you save this file.",
  '# Edit it here, or with the "Claude Guard Settings" command of the Claude Guard Raycast extension.',
];

// ---------------------------------------------------------------- reading

/** KEY=value pairs of a config file. Comments are skipped, quotes stripped, the last assignment wins. */
export function parseConfig(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const line of text.split(/\r?\n/)) {
    if (/^\s*#/.test(line)) continue;
    const m = line.match(/^\s*([A-Za-z0-9_]+)\s*=\s*(.*?)\s*$/);
    if (!m) continue;
    const quoted = m[2].match(/^"(.*)"$/) ?? m[2].match(/^'(.*)'$/);
    out[m[1]] = quoted ? quoted[1] : m[2];
  }
  return out;
}

function parseBool(raw: string | undefined, fallback: boolean): boolean {
  if (raw === undefined || raw === "") return fallback;
  return ["1", "true", "yes", "on"].includes(raw.toLowerCase());
}

/** Wi-Fi names in a trusted_ssids.txt: no blank lines or comments, trimmed, no duplicates. */
export function parseTrusted(text: string): string[] {
  const seen = new Set<string>();
  const names: string[] = [];
  for (const raw of text.split(/\r?\n/)) {
    const name = raw.trim();
    if (!name || name.startsWith("#")) continue;
    const id = name.toLowerCase();
    if (seen.has(id)) continue;
    seen.add(id);
    names.push(name);
  }
  return names;
}

/** Settings from the files' contents; a missing file or key gives the default. */
export function settingsFromFiles(configText: string | null, trustedText: string | null): Settings {
  const parsed = configText ? parseConfig(configText) : {};
  const settings: Settings = { ...DEFAULT_SETTINGS };
  for (const e of ENTRIES) {
    const raw = parsed[e.key];
    if (e.kind === "bool") settings[e.prop] = parseBool(raw, DEFAULT_SETTINGS[e.prop]);
    else if (raw !== undefined) settings[e.prop] = raw;
  }
  settings.trustedSsids = trustedText ? parseTrusted(trustedText).join("\n") : "";
  return settings;
}

// ---------------------------------------------------------------- writing

function valueOf(e: Entry, s: Settings): string {
  return e.kind === "bool" ? String(s[e.prop]) : s[e.prop].trim();
}

function freshConfig(s: Settings): string {
  const lines: string[] = [...FRESH_HEADER];
  for (const e of ENTRIES) {
    lines.push("");
    for (const c of e.comment) lines.push(`# ${c}`);
    lines.push(`${e.key}=${valueOf(e, s)}`);
  }
  return lines.join("\n") + "\n";
}

/**
 * The config text after saving `s`. An existing file is edited in place: known keys are updated (the last
 * assignment, which is the one that counts), everything else including comments is kept, and keys that
 * were missing are appended. With no existing file a fully commented one is written.
 */
export function serializeConfig(existing: string | null, s: Settings): string {
  if (existing === null || existing.trim() === "") return freshConfig(s);

  const lines = existing.replace(/\r\n/g, "\n").split("\n");
  if (lines[lines.length - 1] === "") lines.pop();

  const missing: string[] = [];
  for (const e of ENTRIES) {
    const keyLine = new RegExp(`^\\s*${e.key}\\s*=`);
    let last = -1;
    lines.forEach((line, i) => {
      if (!/^\s*#/.test(line) && keyLine.test(line)) last = i;
    });
    const next = `${e.key}=${valueOf(e, s)}`;
    if (last >= 0) lines[last] = next;
    else missing.push(next);
  }
  if (missing.length > 0) {
    lines.push("", "# Added by the Claude Guard Raycast extension", ...missing);
  }
  return lines.join("\n") + "\n";
}

export const TRUSTED_HEADER =
  "# Trusted Wi-Fi names, one per line. The target app closes on any other Wi-Fi unless Cisco AnyConnect is connected.";

/** The trusted_ssids.txt text for the names typed in the form (one per line). */
export function serializeTrusted(textarea: string): string {
  return [TRUSTED_HEADER, ...parseTrusted(textarea)].join("\n") + "\n";
}

// ---------------------------------------------------------------- validation

const LIST_ITEM = /^[A-Za-z0-9._-]+$/;

function isNumber(v: string): boolean {
  return v.trim() !== "" && Number.isFinite(Number(v));
}

type Errors = Partial<Record<keyof Settings, string>>;

/** Problems with the settings, by field. An empty object means they can be saved. */
export function validateSettings(s: Settings): Errors {
  const errors: Errors = {};

  for (const prop of ["targetBundleIds", "testBundleIds"] as const) {
    const bad = s[prop]
      .split(",")
      .map((x) => x.trim())
      .filter((x) => x !== "" && !LIST_ITEM.test(x));
    if (bad.length > 0) errors[prop] = `Not a bundle ID: ${bad[0]} (letters, digits, dots and dashes only)`;
  }

  if (s.targetBundleIds.trim() === "" && s.targetAppNames.trim() === "") {
    errors.targetBundleIds = "Set a bundle ID or an app name, or Claude Guard has nothing to quit";
  }

  if (!isNumber(s.pollSeconds) || Number(s.pollSeconds) < 0.2) errors.pollSeconds = "A number, at least 0.2";
  if (!isNumber(s.graceSeconds) || Number(s.graceSeconds) < 0) errors.graceSeconds = "A number, 0 or more";
  if (!isNumber(s.noWifiGraceSeconds) || Number(s.noWifiGraceSeconds) < 0)
    errors.noWifiGraceSeconds = "A number, 0 or more";
  if (!isNumber(s.vpnTimeoutSeconds) || Number(s.vpnTimeoutSeconds) < 1)
    errors.vpnTimeoutSeconds = "A number, at least 1";
  if (!isNumber(s.testExpiryMinutes) || Number(s.testExpiryMinutes) <= 0) errors.testExpiryMinutes = "A number above 0";

  const fq = s.forceQuitAfter.trim().toLowerCase();
  if (!(fq === "off" || (isNumber(fq) && Number(fq) > 0))) errors.forceQuitAfter = 'A number above 0, or "off"';

  const badPath = s.vpnCliPaths
    .split(",")
    .map((x) => x.trim())
    .filter((x) => x !== "" && !x.startsWith("/"));
  if (badPath.length > 0) {
    errors.vpnCliPaths = `Use the full path to the vpn command (starting with /), not "${badPath[0]}". Bundle IDs go in VPN service IDs`;
  }
  if (s.vpnCliPaths.trim() === "" && s.vpnServiceIds.trim() === "") {
    const message = "Fill in this or the other VPN field, or the VPN always counts as not connected";
    if (!errors.vpnCliPaths) errors.vpnCliPaths = message;
    errors.vpnServiceIds = message;
  }

  return errors;
}

/** Problem with one field's value on its own (the "needs a target app" rule is only checked on save). */
export function validateField(prop: keyof Settings, value: string): string | undefined {
  return validateSettings({ ...DEFAULT_SETTINGS, targetAppNames: "x", [prop]: value })[prop];
}
