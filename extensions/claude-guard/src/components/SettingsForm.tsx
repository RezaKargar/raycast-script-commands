import { Action, ActionPanel, Form, Icon, showToast, Toast } from "@raycast/api";
import { useForm } from "@raycast/utils";
import { useMemo } from "react";
import { validateField, validateSettings, type Settings } from "../lib/config";
import { guardDir, loadSettings, runScript, saveSettings } from "../lib/guard";

export default function SettingsForm() {
  const { settings: initial, installed } = useMemo(() => loadSettings(), []);

  const { handleSubmit, itemProps } = useForm<Settings>({
    initialValues: initial,
    validation: {
      targetBundleIds: (v) => validateField("targetBundleIds", v ?? ""),
      testBundleIds: (v) => validateField("testBundleIds", v ?? ""),
      targetProcessNames: (v) => validateField("targetProcessNames", v ?? ""),
      blockDomains: (v) => validateField("blockDomains", v ?? ""),
      vpnCliPaths: (v) => validateField("vpnCliPaths", v ?? ""),
      vpnServiceIds: (v) => validateField("vpnServiceIds", v ?? ""),
      pollSeconds: (v) => validateField("pollSeconds", v ?? ""),
      graceSeconds: (v) => validateField("graceSeconds", v ?? ""),
      forceQuitAfter: (v) => validateField("forceQuitAfter", v ?? ""),
      vpnTimeoutSeconds: (v) => validateField("vpnTimeoutSeconds", v ?? ""),
      testExpiryMinutes: (v) => validateField("testExpiryMinutes", v ?? ""),
    },
    async onSubmit(values) {
      const errors = validateSettings(values);
      const first = Object.values(errors)[0];
      if (first) {
        await showToast({ style: Toast.Style.Failure, title: "Can't save", message: first });
        return;
      }
      try {
        saveSettings(values);
        await showToast({
          style: Toast.Style.Success,
          title: "Saved",
          message: "Hammerspoon reloads the new settings by itself",
        });
      } catch (error) {
        await showToast({
          style: Toast.Style.Failure,
          title: "Couldn't save",
          message: error instanceof Error ? error.message : String(error),
        });
      }
    },
  });

  return (
    <Form
      navigationTitle="Claude Guard Settings"
      actions={
        <ActionPanel>
          <Action.SubmitForm title="Save Settings" icon={Icon.Check} onSubmit={handleSubmit} />
          <Action.ShowInFinder title="Show Settings Folder" path={guardDir()} />
          <Action
            title="Install / Update Claude Guard"
            icon={Icon.Download}
            onAction={async () => {
              const toast = await showToast({ style: Toast.Style.Animated, title: "Installing…" });
              const result = await runScript("install");
              toast.style = result.ok ? Toast.Style.Success : Toast.Style.Failure;
              toast.title = result.ok ? "Claude Guard installed" : "Install failed";
              toast.message = result.output.split("\n").filter(Boolean).slice(-1)[0];
            }}
          />
        </ActionPanel>
      }
    >
      {!installed && (
        <Form.Description
          title="Not installed yet"
          text="No config was found. Saving creates one; run Install / Update (⌘K) to set up Hammerspoon and the rule."
        />
      )}

      <Form.Description
        title="Target app"
        text="What Claude Guard quits: an app (bundle ID and/or name) and command-line processes. It can also block domains."
      />
      <Form.TextField
        title="Bundle IDs"
        placeholder="com.example.app, com.example.other"
        info={`Comma-separated. Find one with: osascript -e 'id of app "App Name"'`}
        {...itemProps.targetBundleIds}
      />
      <Form.TextField
        title="App names"
        placeholder="Example"
        info="Comma-separated. Fallback match."
        {...itemProps.targetAppNames}
      />
      <Form.TextField
        title="Process names"
        placeholder="claude"
        info="Command-line tools to quit, comma-separated, e.g. Claude Code (claude). A plain name matches a command that starts with it or a path ending in /name; an entry with a / matches anywhere in the command line (e.g. @anthropic-ai/claude-code/cli.js for npm installs). Empty = off."
        {...itemProps.targetProcessNames}
      />
      <Form.TextArea
        title="Blocked domains"
        placeholder="api.anthropic.com, claude.ai"
        info="Blocked in /etc/hosts for every app while on an untrusted Wi-Fi without the VPN. Comma-separated exact names, no wildcards. Empty = off. The domains are built into a small root helper, so run Install / Update after changing them (it asks for your password)."
        {...itemProps.blockDomains}
      />

      <Form.Separator />
      <Form.TextArea
        title="Trusted Wi-Fi"
        placeholder="One Wi-Fi name per line"
        info="Any other Wi-Fi counts as untrusted. If this list is empty and 'Learn trusted Wi-Fi' is on, the Wi-Fi you're on when Hammerspoon next reloads is saved as trusted."
        {...itemProps.trustedSsids}
      />
      <Form.Checkbox label="Learn trusted Wi-Fi when the list is empty" {...itemProps.learnTrusted} />

      <Form.Separator />
      <Form.TextField
        title="AnyConnect CLI paths"
        info="Full paths to the vpn command (not a bundle ID), comma-separated, tried in order. Not every install has it: the App Store version doesn't, use VPN service IDs for that."
        {...itemProps.vpnCliPaths}
      />
      <Form.TextField
        title="VPN service IDs"
        placeholder="com.cisco.anyconnect, com.cisco.secureclient"
        info="For VPNs macOS lists itself (run: scutil --nc list). A VPN service whose identifier or name contains one of these counts as the VPN (comma-separated, any case). Connected if either this or the CLI says so. If the VPN state can't be read at all, it counts as not connected and the app is quit, with a warning."
        {...itemProps.vpnServiceIds}
      />
      <Form.TextField
        title="Check every (s)"
        info="How often to re-check. Wi-Fi changes and app launches are caught instantly."
        {...itemProps.pollSeconds}
      />
      <Form.TextField
        title="Wait before quitting (s)"
        info="Seconds on an untrusted Wi-Fi without the VPN before quitting. 0 = immediately. Raise it if AnyConnect auto-connects a few seconds after you join a network."
        {...itemProps.graceSeconds}
      />
      <Form.TextField
        title="Force quit after (s)"
        info='Seconds before force-quitting an app that ignores the quit request. "off" = never.'
        {...itemProps.forceQuitAfter}
      />
      <Form.TextField
        title="VPN query timeout (s)"
        info="Give up on a hung VPN status query after this long."
        {...itemProps.vpnTimeoutSeconds}
      />
      <Form.Checkbox
        label="Quit again if the app is reopened"
        info="Off: quit once, then leave the app alone until the next network change."
        {...itemProps.keepBlocked}
      />

      <Form.Separator />
      <Form.Description
        title="Test mode"
        text="Quits a test app instead of the target, so you can try the rule safely. Leave empty to disable test mode."
      />
      <Form.TextField title="Test bundle IDs" placeholder="com.example.testapp" {...itemProps.testBundleIds} />
      <Form.TextField title="Test app names" placeholder="Test App" {...itemProps.testAppNames} />
      <Form.TextField
        title="Test mode lasts (min)"
        info="Test mode switches itself off after this long."
        {...itemProps.testExpiryMinutes}
      />
    </Form>
  );
}
