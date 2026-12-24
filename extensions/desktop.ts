import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { approvalArgs } from "./lib/approvals.ts";
import { runWrangle, screenshotContent, sendNewestShots, shotPath } from "./lib/wrangle.ts";

// Step through one macOS application window by ref, the way the safari tool steps through a page.
// The outer model chooses; Wrangle's desktop engine still binds each action to the revision it was
// observed in, revalidates the target, delivers it once, verifies the effect, and stops before
// anything consequential unless the user approved that exact step.

const ALL_ACTIONS = ["windows", "attach", "observe", "drill", "act", "steps", "text", "screenshot", "copy_secret", "close"] as const;
// WRANGLE_DESKTOP_NO_TEXT=1 hides the screen-reading action, so a benchmark can measure what it adds.
const ACTIONS = (process.env.WRANGLE_DESKTOP_NO_TEXT === "1"
  ? ALL_ACTIONS.filter((action) => action !== "text")
  : [...ALL_ACTIONS]) as unknown as typeof ALL_ACTIONS;
const OPERATIONS = [
  "PRESS", "SET_TEXT", "CLEAR", "TOGGLE", "EXPAND", "COLLAPSE",
  // Click mode (WRANGLE_CLICK=1): open, a hit-tested real click to select, and allowlisted keys.
  "OPEN", "SELECT", "KEY_RETURN", "KEY_ESCAPE",
] as const;

const Parameters = Type.Object({
  action: StringEnum(ACTIONS, {
    description:
      "windows: list an app's windows (needs app). attach: take one window of an app (app, plus window_id when " +
      "there is more than one). observe: list the window's numbered candidates. drill: expand a candidate that " +
      "offers 'look closer'. act: perform one operation on a candidate by ref. steps: perform a whole " +
      "sequence in one call (each step names operation, role and label as listed; stops at the first step " +
      "that does not match the window). text: read all the text " +
      "visible in the window (read off the screen on this Mac, so it includes text the accessibility list " +
      "misses). screenshot: see the window with " +
      "each ref drawn on its control. copy_secret: put the value behind a ⟦secret N …⟧ placeholder on the " +
      "clipboard without seeing it (needs secret). close: release control (the window stays open).",
  }),
  app: Type.Optional(Type.String({ description: "windows/attach: the application name, e.g. Finder, Notes, Slack" })),
  window_id: Type.Optional(Type.String({ description: "attach: a window id such as w-1234 from action=windows" })),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "drill/act: a ref from the latest observe/act/screenshot" })),
  operation: Type.Optional(
    StringEnum(OPERATIONS, {
      description: "act: which offered operation, when the candidate offers more than one (press/type/clear/...)",
    })
  ),
  text: Type.Optional(
    Type.String({ minLength: 1, maxLength: 2000, description: "act: exact text for SET_TEXT, copied from the user" })
  ),
  approve: Type.Optional(
    Type.Boolean({
      description:
        "act: only after the user explicitly approved this exact consequential action (send, delete, save...)",
    })
  ),
  match: Type.Optional(
    Type.String({ description: "observe: filter candidate labels; text: only lines matching (case-insensitive regex)" })
  ),
  context: Type.Optional(
    Type.Integer({ minimum: 0, maximum: 50, description: "text: with match, lines before and after each match" })
  ),
  all: Type.Optional(Type.Boolean({ description: "observe: list every candidate instead of the first 25" })),
  steps: Type.Optional(
    Type.Array(
      Type.Object({
        operation: StringEnum(OPERATIONS),
        role: Type.String({ description: "role as listed, e.g. image, button, textfield" }),
        label: Type.String({ description: "label as listed; for a control that appears later, its expected label" }),
        text: Type.Optional(Type.String({ maxLength: 2000, description: "SET_TEXT: exact text from the user" })),
      }),
      { minItems: 1, maxItems: 16, description: "steps: the sequence to run, in order" }
    )
  ),
  secret: Type.Optional(Type.String({ description: "copy_secret: the number N from a ⟦secret N …⟧ placeholder" })),
  session: Type.Optional(Type.String({ description: "Session name, to hold more than one window (default \"pi-desktop\")" })),
});

type Params = {
  action: (typeof ALL_ACTIONS)[number];
  app?: string;
  window_id?: string;
  ref?: number;
  operation?: (typeof OPERATIONS)[number];
  text?: string;
  approve?: boolean;
  match?: string;
  context?: number;
  all?: boolean;
  session?: string;
  steps?: { operation: (typeof OPERATIONS)[number]; role: string; label: string; text?: string }[];
};

function argumentsFor(params: Params, session: string, shot: string | null): string[] {
  const common = ["--session", session];
  switch (params.action) {
    case "windows":
      if (!params.app) throw new Error("windows needs an app");
      return ["windows", "--app", params.app, "--titles"];
    case "attach": {
      if (!params.app) throw new Error("attach needs an app");
      return ["attach", "--app", params.app, ...(params.window_id ? [params.window_id] : []), ...common];
    }
    case "observe": {
      const args = ["observe", ...common];
      if (params.match) args.push("--match", params.match);
      if (params.all) args.push("--all");
      return args;
    }
    case "drill":
      if (params.ref === undefined) throw new Error("drill needs a ref");
      return ["drill", String(params.ref), ...common];
    case "act": {
      if (params.ref === undefined) throw new Error("act needs a ref from the latest observation");
      const args = ["act", String(params.ref), ...common];
      if (params.operation) args.push("--operation", params.operation);
      if (params.text !== undefined) args.push("--text", params.text);
      // WRANGLE_PREAPPROVE lists operations the user authorised up front for this task (a bench task's
      // "allow", e.g. KEY_RETURN), so the agent does not spend a turn asking for them.
      if (params.approve) args.push("--approve");
      else if (params.operation) args.push(...approvalArgs(process.env.WRANGLE_PREAPPROVE || "", params.operation));
      return args;
    }
    case "steps": {
      if (!params.steps?.length) throw new Error("steps needs a list of steps");
      const args = ["steps", ...common, "--batch", JSON.stringify(params.steps)];
      // Only operations the user authorised up front (WRANGLE_PREAPPROVE) are approved for a batch.
      args.push(...approvalArgs(process.env.WRANGLE_PREAPPROVE || ""));
      return args;
    }
    case "text": {
      const args = ["text", ...common];
      if (params.match) args.push("--match", params.match);
      if (params.match && params.context !== undefined) args.push("--context", String(params.context));
      return args;
    }
    case "screenshot":
      return ["screenshot", ...common, "--output", shot!];
    case "copy_secret":
      if (!params.secret) throw new Error("copy_secret needs secret: the N from a ⟦secret N …⟧ placeholder");
      return ["copy-secret", params.secret, ...common];
    case "close":
      return ["close", ...common];
  }
}

export default function desktop(pi: ExtensionAPI) {
  sendNewestShots(pi, "desktop");
  pi.registerTool({
    name: "desktop",
    label: "Desktop",
    description:
      "Step through one macOS application window (Finder, Notes, Slack, System Settings, ...) by ref through " +
      "Wrangle's accessibility engine: attach, observe numbered candidates, drill into groups, act on one " +
      "(press, type exact text, clear, toggle, expand), take a numbered screenshot, and close. Each action is " +
      "revalidated, delivered once, and verified; consequential ones need the user's approval.",
    promptSnippet: "Step through a macOS app window: attach, observe, drill, act by ref, numbered screenshot",
    promptGuidelines: [
      "Use desktop to work inside a native macOS app window step by step. Never use it on Safari: the safari tool opens, places (left, right, full) and closes its windows, and screenshot with ref or region gives a sharp close-up, so there is no need to reach for Safari's menus, tabs or zoom.",
      "Secrets in a window (API keys, tokens, private keys) reach you only as ⟦secret N · chars · sha⟧ placeholders, in text and blacked out in screenshots. To hand one to the user, use copy_secret with that N: it goes to the clipboard (cleared after 60s) and you never see it. Do not try to read or reconstruct a secret.",
      "When one requirement has failed about five different tries, stop guessing: look up the general idea behind it before trying again.",
      "When something needs regular upkeep (a timer, a pet or character that must be fed, a meter that drains, a fire that spreads), check it every few actions, especially during long multi-step work, not only when the page complains; tend to it before it runs out.",
      "When something in the window is time-critical (a countdown, a timer, something being used up, a warning that work is about to be lost), handle it before anything else and in as few calls as you can.",
      "Attach first (action=windows to find the window id if the app has several), then observe. Act only on a ref from the latest observe, act, drill, or screenshot output.",
      "When you can see the whole sequence (select, then press Return, then type, then confirm), send it as one steps call instead of acting one step at a time. Name each control by the role and label shown; an in-place text editor (a rename box) appears as textfield \"In-place editor\". The reply says which step stopped, if any, and shows the window as it is now.",
      "If observe says part of the window needs a closer look, drill the ref that offers 'look closer' before acting there. If it only says rows are off screen, act on a listed row by its ref (in act, or as the first step of steps): a label does not pick a row there. If it says a selected row is off screen, select a listed row first.",
      "To read what the window shows (a note's contents, a status bar, message text, a version number), use text: it reads the pixels, so it sees text the candidate list leaves out. Pass match (and context) to search it.",
      "Use screenshot whenever labels are missing or vague: every candidate is boxed and numbered with its ref in the image, and the same list comes back as text.",
      "Type only exact text the user gave you. Never type passwords or secrets.",
      "When act returns approval_required, nothing was sent. Describe the exact action to the user and act again with approve: true only after they explicitly say yes to it.",
      "If a result says delivery is uncertain, never repeat the action. Always close when finished; the window stays open.",
    ],
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: Params, signal) {
      const session = params.session || "pi-desktop";
      const shot = params.action === "screenshot" ? shotPath() : null;
      const output = await runWrangle(pi, argumentsFor(params, session, shot), signal);
      const content = shot ? screenshotContent(output) : [{ type: "text" as const, text: output || "(no output)" }];
      return { content, details: { action: params.action, session } };
    },

    renderCall(args: Params, theme) {
      let text = theme.fg("toolTitle", theme.bold(`Desktop ${args.action}`));
      const detail = args.app ?? (args.ref !== undefined ? `#${args.ref}` : args.match);
      if (detail !== undefined) text += ` ${theme.fg("dim", String(detail).slice(0, 80))}`;
      if (args.operation) text += ` ${theme.fg("dim", args.operation)}`;
      if (args.approve) text += ` ${theme.fg("warning", "approved")}`;
      return new Text(text, 0, 0);
    },

    renderResult(result, { isPartial, expanded }, theme) {
      if (isPartial) return new Text(theme.fg("warning", "Working…"), 0, 0);
      const first = result.content?.find((item: any) => item.type === "text") as { text?: string } | undefined;
      const lines = (first?.text ?? "").split("\n");
      return new Text(theme.fg("dim", (expanded ? lines : lines.slice(0, 3)).join("\n")), 0, 0);
    },
  });
}
