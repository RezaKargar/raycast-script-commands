import { environment, getPreferenceValues } from "@raycast/api";
import { execFile } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { SCRIPT_SOURCE, SCRIPT_VERSION } from "./script.generated";
import { serializeConfig, serializeTrusted, settingsFromFiles, type Settings } from "./config";

/** The extension and the script it bundles are released together, so this is both versions. */
export const VERSION: string = SCRIPT_VERSION;

type Prefs = { guardDir?: string };

const DEFAULT_GUARD_DIR = "~/.claude-guard";

function expandHome(p: string): string {
  if (p === "~") return os.homedir();
  if (p.startsWith("~/")) return path.join(os.homedir(), p.slice(2));
  return p;
}

/** The settings folder (config + trusted Wi-Fi list). */
export function guardDir(): string {
  const configured = getPreferenceValues<Prefs>().guardDir?.trim();
  return expandHome(configured || DEFAULT_GUARD_DIR);
}

const configFile = () => path.join(guardDir(), "config");
const trustedFile = () => path.join(guardDir(), "trusted_ssids.txt");

function readOrNull(file: string): string | null {
  try {
    return fs.readFileSync(file, "utf-8");
  } catch {
    return null;
  }
}

/** Writes via a temporary file so Hammerspoon never reloads a half-written config. */
function writeAtomic(file: string, text: string): void {
  const tmp = `${file}.tmp`;
  fs.writeFileSync(tmp, text, "utf-8");
  fs.renameSync(tmp, file);
}

export function loadSettings(): { settings: Settings; installed: boolean } {
  const config = readOrNull(configFile());
  return { settings: settingsFromFiles(config, readOrNull(trustedFile())), installed: config !== null };
}

export function saveSettings(settings: Settings): void {
  fs.mkdirSync(guardDir(), { recursive: true });
  writeAtomic(configFile(), serializeConfig(readOrNull(configFile()), settings));
  writeAtomic(trustedFile(), serializeTrusted(settings.trustedSsids));
}

/**
 * The script travels inside the extension (scripts/sync-script.mjs bundles it at build time), so there is no
 * path to find or configure. It is written to the extension's support folder and run from there.
 */
export function scriptPath(): string {
  fs.mkdirSync(environment.supportPath, { recursive: true });
  const file = path.join(environment.supportPath, "claude-guard.sh");
  if (readOrNull(file) !== SCRIPT_SOURCE) writeAtomic(file, SCRIPT_SOURCE);
  return file;
}

export type ScriptResult = { ok: boolean; output: string };

/** Runs one of the script's actions (install, status, test-on, test-now, test-off, uninstall). */
export function runScript(action: string): Promise<ScriptResult> {
  let script: string;
  try {
    script = scriptPath();
  } catch (error) {
    return Promise.resolve({
      ok: false,
      output: `Couldn't prepare the Claude Guard script: ${error instanceof Error ? error.message : String(error)}`,
    });
  }
  return new Promise((resolve) => {
    execFile(
      "/bin/bash",
      [script, action],
      {
        env: { ...process.env, CLAUDE_GUARD_DIR: guardDir() },
        timeout: 10 * 60 * 1000, // an install may have to download Hammerspoon first
        maxBuffer: 4 * 1024 * 1024,
      },
      (error, stdout, stderr) => {
        const output = `${stdout ?? ""}${stderr ?? ""}`.trim();
        if (error) resolve({ ok: false, output: output || error.message });
        else resolve({ ok: true, output });
      },
    );
  });
}
