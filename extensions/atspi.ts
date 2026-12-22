import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { atspiArguments, atspiConfigured, atspiGuidance, atspiReply, type AtspiParams } from "./lib/atspi.ts";
import { wrangleCommand } from "./lib/wrangle.ts";

// A typed front for `wrangle atspi`: one Linux app's controls by name, read and pressed over ssh.

const Step = Type.Object({
  action: StringEnum(["press", "set_text"] as const, { description: "the action for this step" }),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "the element's ref from the last observe" })),
  name: Type.Optional(Type.String({ minLength: 1, description: "exact name, or closed menu path, read fresh when the step runs" })),
  text: Type.Optional(Type.String({ description: "set_text: the new text" })),
});

const Parameters = Type.Object({
  action: StringEnum(["apps", "enable", "observe", "press", "set_text", "steps"] as const, {
    description:
      "apps: list the apps that can be read, and windows that expose nothing. enable: turn accessibility on in the guest. " +
      "observe: number one app's controls and list its text. press: press a control or menu item by ref, and report what changed. " +
      "set_text: replace a field's text by ref, and read it back. " +
      "steps: run 1 to 16 press/set_text steps in one call; each has ref or name, stops at the first unconfirmed step.",
  }),
  app: Type.Optional(Type.String({ minLength: 1, description: "observe: a pid, or part of the app's name, window class or title" })),
  match: Type.Optional(Type.String({ description: "observe: case-insensitive regex over the lines; also searches closed menus" })),
  all: Type.Optional(Type.Boolean({ description: "observe: include closed menus without a match (long)" })),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "press/set_text: the ref number from atspi (not from vnc)" })),
  text: Type.Optional(Type.String({ description: "set_text: the new text" })),
  steps: Type.Optional(Type.Array(Step, { minItems: 1, maxItems: 16, description: "steps: the press/set_text steps to run in one call" })),
});

export default function atspi(pi: ExtensionAPI) {
  // Without an ssh command there is no guest to reach, so the tool is not offered at all.
  if (!atspiConfigured(process.env)) return;

  pi.registerTool({
    name: "atspi",
    label: "AT-SPI",
    description:
      "Read and act on one app of the remote Linux desktop through its accessibility interface: list its controls and text as " +
      "numbered refs, press buttons, menu items and drop-down items (closed menus too) and set field text. Each action is checked by reading the app again.",
    promptSnippet: "Read and press a remote Linux app's controls and menu items by name, with each action verified",
    promptGuidelines: atspiGuidance,
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: AtspiParams, signal) {
      const [command, ...prefix] = wrangleCommand();
      const batch = params.action === "steps";
      const timeout = batch ? 360_000 : 60_000;
      const run = await pi.exec(command, [...prefix, ...atspiArguments(params)], { signal, timeout });
      const text = atspiReply(run.code, run.stdout, run.stderr, batch);
      return {
        content: [{ type: "text" as const, text }],
        details: { action: params.action, confirmed: run.code === 0, ...(batch ? { stopped: run.code !== 0, exit: run.code } : {}) },
      };
    },

    renderCall(args: AtspiParams, theme) {
      const detail = (args.action === "steps" ? `${args.steps?.length ?? 0} steps` : undefined) ??
        [args.app, args.match && `/${args.match}/`, args.ref && `#${args.ref}`, args.text].filter(Boolean).join(" ");
      return new Text(`${theme.fg("toolTitle", theme.bold(`AT-SPI ${args.action}`))} ${theme.fg("dim", detail.slice(0, 100))}`, 0, 0);
    },

    renderResult(result, { isPartial, expanded }, theme) {
      if (isPartial) return new Text(theme.fg("warning", "Working…"), 0, 0);
      const first = result.content?.find((item: any) => item.type === "text") as { text?: string } | undefined;
      const lines = (first?.text ?? "").split("\n");
      return new Text(theme.fg("dim", (expanded ? lines : lines.slice(0, 4)).join("\n")), 0, 0);
    },
  });
}
