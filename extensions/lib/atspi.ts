// Pure helpers for the atspi pi tool: argument lists, exit codes and guidance, testable without pi.

export type AtspiStep = {
  action: "press" | "set_text";
  ref?: number;
  name?: string;
  text?: string;
};

export type AtspiParams = {
  action: "apps" | "enable" | "observe" | "press" | "set_text" | "steps";
  app?: string;
  match?: string;
  all?: boolean;
  ref?: number;
  text?: string;
  steps?: AtspiStep[];
};

export const MAX_LINES = 160;

export function atspiConfigured(env: NodeJS.ProcessEnv, platform: string = process.platform): boolean {
  // On a Linux desktop it reads the apps right there. A console or an ssh login has no desktop to read.
  if (platform === "linux" && (env.WAYLAND_DISPLAY || env.DISPLAY)) return true;
  return Boolean(env.WRANGLE_ATSPI_SSH?.trim());
}

// A match looks through closed menus as well: that is where an app keeps most of its commands, and
// their items can be pressed without opening anything.
export function atspiArguments(params: AtspiParams): string[] {
  const need = <T>(value: T | undefined, name: string): T => {
    if (value === undefined || value === "") throw new Error(`${params.action} needs ${name}.`);
    return value;
  };
  switch (params.action) {
    case "apps":
    case "enable":
      return ["atspi", params.action];
    case "observe": {
      const args = ["atspi", "observe", `--label=pi`];
      if (params.match) args.push(`--match=${params.match}`);
      if (params.match || params.all) args.push("--all");
      return [...args, "--", need(params.app, "app")];
    }
    case "press":
      return ["atspi", "press", "--label=pi", "--", String(need(params.ref, "ref"))];
    case "set_text":
      if (params.text === undefined) throw new Error("set_text needs text (an empty string clears the field).");
      // "-" alone would mean "read stdin", which pi.exec leaves empty.
      if (params.text === "-") throw new Error("set_text cannot set a single dash; type it with vnc.");
      return ["atspi", "set-text", "--label=pi", "--", String(need(params.ref, "ref")), params.text];
    case "steps": {
      if (!Array.isArray(params.steps) || params.steps.length === 0) {
        throw new Error("steps needs a non-empty steps list.");
      }
      return ["atspi", "steps", "--label=pi", "--batch", JSON.stringify(params.steps)];
    }
  }
}

const HINTS: Record<number, string> = {
  2: "Usage error.",
  3: "That ref is stale. Call observe and choose from the fresh list.",
  5: "The guest or the app is unavailable. Call apps to see what can be reached.",
};

// Exit 1 is an answer, not an error: the action was delivered and nothing proved it worked. A steps
// batch that stopped at a refused or stale step (exit 3) is also a normal result to read.
export function atspiReply(code: number, stdout: string, stderr: string, batch = false): string {
  const output = [stdout.trim(), stderr.trim()].filter(Boolean).join("\n");
  if (code !== 0 && code !== 1 && !(batch && code === 3)) {
    throw new Error(`${output || "no output"}\n${HINTS[code] ?? "Wrangle failed."}`);
  }
  const lines = output.split("\n");
  if (lines.length <= MAX_LINES) return output;
  return [...lines.slice(0, MAX_LINES), `(${lines.length - MAX_LINES} more lines; narrow it with match)`].join("\n");
}

export const atspiGuidance: string[] = [
  "atspi reads and presses the controls of one Linux app by name, without a screenshot, and checks each press itself. Prefer it to vnc for menus, buttons, toggles, dialogs and reading a document or a spreadsheet; use vnc for keys, typing at the cursor, selecting text, dragging, and seeing layout or formatting.",
  "To run a command, observe the app with match (for example 'sort|line spacing'): it searches closed menus too, and an item such as \"Data > Sort Ascending\" can be pressed directly. Do not open the menus first.",
  "atspi refs and vnc refs are different numbers: use each only with its own tool. atspi refs keep their number while the control exists.",
  "'at X,Y' in an atspi list is where that element is on the screen: click it with vnc x and y. Text and cells have no press, so select or place the cursor that way.",
  "A press replies 'confirmed' with what changed, so no extra look is needed. 'NOT CONFIRMED' means it was delivered but nothing proved it worked: look before repeating it.",
  "To pick a drop-down item, open the combo box if needed (press it, or a vnc click at its point for a Qt combo box), observe again, then press the item. It is confirmed only when the combo box reads back that item. GTK4 drop-down items have no press: click the item at its point with vnc.",
  "set_text replaces a field's whole text and reads it back. Do not use it on a document's paragraphs, where it would drop their formatting.",
  "When you already know the sequence, send it as one steps call. Use name for what an earlier step brings up; every step is still checked and the batch stops at the first that is not confirmed. Never batch past something consequential or something you must read first.",
  "Stop and ask before anything consequential, and never enter passwords or secrets.",
];
