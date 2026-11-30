import { Action, ActionPanel, Alert, Color, confirmAlert, Icon, List, showToast, Toast } from "@raycast/api";
import { useEffect, useState } from "react";
import SettingsForm from "./components/SettingsForm";
import { guardDir, runScript, VERSION } from "./lib/guard";

type Item = {
  id: string;
  title: string;
  subtitle: string;
  icon: Icon;
  action: string; // claude-guard.sh action
  busy: string; // toast title while running
  confirm?: { title: string; message: string };
};

const ITEMS: Item[] = [
  {
    id: "status",
    title: "Status",
    subtitle: "Is it installed and running?",
    icon: Icon.Heartbeat,
    action: "status",
    busy: "Checking…",
  },
  {
    id: "install",
    title: "Install / Update",
    subtitle: "Hammerspoon and the rule",
    icon: Icon.Download,
    action: "install",
    busy: "Installing… (this can take a while if Hammerspoon has to be downloaded)",
  },
  {
    id: "test-on",
    title: "Test mode: on",
    subtitle: "Quits the test app instead",
    icon: Icon.Bug,
    action: "test-on",
    busy: "Turning test mode on…",
  },
  {
    id: "test-now",
    title: "Test mode: on, pretend this Wi-Fi is untrusted",
    subtitle: "Test without changing network",
    icon: Icon.Bug,
    action: "test-now",
    busy: "Turning test mode on…",
  },
  {
    id: "test-off",
    title: "Test mode: off",
    subtitle: "Protect the target app again",
    icon: Icon.CheckCircle,
    action: "test-off",
    busy: "Turning test mode off…",
  },
  {
    id: "uninstall",
    title: "Uninstall",
    subtitle: "Removes the rule, keeps your settings",
    icon: Icon.Trash,
    action: "uninstall",
    busy: "Uninstalling…",
    confirm: {
      title: "Uninstall Claude Guard?",
      message: "The rule is removed from Hammerspoon. Your settings folder and Hammerspoon itself are kept.",
    },
  },
];

/** The version of the installed rule, from the "Installed rule:" line of Status (null if it isn't installed). */
function installedRuleVersion(status: string | undefined): string | null {
  return status?.match(/^Installed rule:\s+(\S+)/m)?.[1] ?? null;
}

export default function Command() {
  const [outputs, setOutputs] = useState<Record<string, string>>({});
  const [running, setRunning] = useState<string | null>(null);
  const rule = installedRuleVersion(outputs.status);
  const outdated = rule !== null && rule !== VERSION; // "unknown" (installed before versions) counts too

  async function run(item: Item) {
    if (running) return;
    if (item.confirm) {
      const ok = await confirmAlert({
        title: item.confirm.title,
        message: item.confirm.message,
        primaryAction: { title: item.title, style: Alert.ActionStyle.Destructive },
      });
      if (!ok) return;
    }
    setRunning(item.id);
    const toast = await showToast({ style: Toast.Style.Animated, title: item.busy });
    const result = await runScript(item.action);
    setOutputs((o) => ({ ...o, [item.id]: result.output }));
    toast.style = result.ok ? Toast.Style.Success : Toast.Style.Failure;
    toast.title = result.ok ? `${item.title}: done` : `${item.title}: failed`;
    toast.message = result.output.split("\n").filter(Boolean).slice(-1)[0];

    if (item.id !== "status") {
      const status = await runScript("status");
      setOutputs((o) => ({ ...o, status: status.output }));
    }
    setRunning(null);
  }

  useEffect(() => {
    runScript("status").then((r) => setOutputs((o) => ({ ...o, status: r.output })));
  }, []);

  return (
    <List isShowingDetail isLoading={running !== null} navigationTitle={`Claude Guard ${VERSION}`}>
      <List.Section title="Actions">
        {ITEMS.map((item) => (
          <List.Item
            key={item.id}
            title={item.title}
            subtitle={item.id === "install" && outdated ? `Rule ${rule} → ${VERSION}` : item.subtitle}
            icon={item.icon}
            accessories={
              item.id === "install" && outdated
                ? [{ tag: { value: "Update available", color: Color.Orange } }]
                : item.id === "status"
                  ? [{ text: `v${VERSION}` }]
                  : []
            }
            detail={
              <List.Item.Detail
                markdown={`\`\`\`text\n${outputs[item.id] ?? (item.id === "status" ? "Checking…" : "Press ↵ to run. The output shows here.")}\n\`\`\``}
              />
            }
            actions={
              <ActionPanel>
                <Action
                  title={item.title}
                  icon={item.icon}
                  style={item.confirm ? Action.Style.Destructive : Action.Style.Regular}
                  onAction={() => run(item)}
                />
                <Action.Push title="Open Settings" icon={Icon.Gear} target={<SettingsForm />} />
                <Action.ShowInFinder title="Show Settings Folder" path={guardDir()} />
              </ActionPanel>
            }
          />
        ))}
      </List.Section>
      <List.Section title="Configuration">
        <List.Item
          title="Settings"
          subtitle="Target app, trusted Wi-Fi, timing, test app"
          icon={Icon.Gear}
          detail={
            <List.Item.Detail markdown="Edit every Claude Guard setting and the trusted Wi-Fi names in a form. Press ↵ to open it." />
          }
          actions={
            <ActionPanel>
              <Action.Push title="Open Settings" icon={Icon.Gear} target={<SettingsForm />} />
              <Action.ShowInFinder title="Show Settings Folder" path={guardDir()} />
            </ActionPanel>
          }
        />
      </List.Section>
    </List>
  );
}
