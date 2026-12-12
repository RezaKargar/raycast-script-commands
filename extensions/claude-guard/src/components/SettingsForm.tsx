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
      vpnCliPaths: (v) => validateField("vpnCliPaths", v ?? ""),
      vpnServiceIds: (v) => validateField("vpnServiceIds", v ?? ""),
      pollSeconds: (v) => validateField("pollSeconds", v ?? ""),
      graceSeconds: (v) => validateField("graceSeconds", v ?? ""),
      noWifiGraceSeconds: (v) => validateField("noWifiGraceSeconds", v ?? ""),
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

      <Form.Description title="Target app" text="The app Claude Guard quits. Give a bundle ID, an app name, or both." />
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
      <Form.Checkbox
        label="Also quit when there is no network"
        info="Wi-Fi off or not joined, and no wired (Ethernet) link. Cisco AnyConnect connected still allows it. Off: only Wi-Fi names are judged."
        {...itemProps.closeWhenNoWifi}
      />
      <Form.TextField
        title="Wait with no network (s)"
        info="Seconds to wait before quitting when there is no network. Short, but Wi-Fi often drops for a moment after waking from sleep or when roaming: raise it if the app closes when it shouldn't."
        {...itemProps.noWifiGraceSeconds}
      />
      <Form.Checkbox
        label="Force quit at once (no confirmation)"
        info="Quits the app instantly and for good (SIGKILL), even in the middle of a task, so it can't ask whether to quit. Whatever it had not saved is lost. Off: ask it to quit first (it may refuse or ask), then force it after the time below."
        {...itemProps.forceQuit}
      />
      <Form.TextField
        title="Force quit after (s)"
        info='Only when "Force quit at once" is off: seconds before force-quitting an app that ignores the quit request. "off" = never.'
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
      <Form.Checkbox
        label="Check GitHub for a newer release"
        info="Status and Install look up the newest Claude Guard release on GitHub (one small request to api.github.com, at most every 6 hours) and say when a newer one exists. It only tells you: nothing is downloaded or installed. Off: GitHub is never contacted."
        {...itemProps.checkForUpdates}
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
