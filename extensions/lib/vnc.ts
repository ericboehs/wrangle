// Pure logic for the pi `vnc` tool: read the endpoint and password file from the environment,
// turn one tool call into `wrangle vnc` arguments, and pull the screenshot path out of its reply.
// Kept free of pi packages so Node can test it without the agent harness.

export type VncAction =
  | "observe"
  | "screenshot"
  | "click"
  | "type"
  | "key"
  | "scroll"
  | "drag"
  | "steps"
  | "ground";

export type VncStep = {
  action: "click" | "type" | "key" | "scroll" | "drag";
  ref?: number;
  says?: string;
  x?: number;
  y?: number;
  button?: "left" | "middle" | "right";
  count?: number;
  text?: string;
  key?: string;
  dy?: number;
  dx?: number;
  from_ref?: number;
  to_ref?: number;
  from_x?: number;
  from_y?: number;
  to_x?: number;
  to_y?: number;
  wait?: number;
  expect?: string;
};

export type VncParams = {
  action: VncAction;
  ref?: number;
  says?: string;
  x?: number;
  y?: number;
  button?: "left" | "middle" | "right";
  count?: number;
  text?: string;
  key?: string;
  dy?: number;
  dx?: number;
  from_ref?: number;
  to_ref?: number;
  from_x?: number;
  from_y?: number;
  to_x?: number;
  to_y?: number;
  match?: string;
  min_confidence?: number;
  description?: string;
  escalate?: "auto" | "always" | "never";
  region?: string;
  scale?: number;
  steps?: VncStep[];
};

export type VncConfig = { endpoint: string; passwordFile: string; username?: string };

export type VncEnv = {
  WRANGLE_VNC?: string;
  WRANGLE_VNC_PASSWORD_FILE?: string;
  WRANGLE_VNC_USERNAME?: string;
  WRANGLE_VNC_GROUNDER?: string;
  WRANGLE_VNC_GROUNDER_MODEL?: string;
  WRANGLE_VNC_GROUNDER_KEY?: string;
  WRANGLE_VNC_GROUNDER_WIDTH?: string;
  WRANGLE_VNC_GROUNDER_ESCALATE?: string;
  WRANGLE_VNC_GROUNDER_ESCALATE_MODEL?: string;
  WRANGLE_VNC_GROUNDER_ESCALATE_KEY?: string;
  WRANGLE_VNC_SESSION?: string;
};

// The model never passes or sees these: they come from the environment the tool runs in.
export function vncConfig(env: VncEnv): VncConfig {
  const endpoint = env.WRANGLE_VNC?.trim();
  const passwordFile = env.WRANGLE_VNC_PASSWORD_FILE?.trim();
  const username = env.WRANGLE_VNC_USERNAME?.trim();
  if (!endpoint || !passwordFile) {
    const missing = [
      !endpoint && "WRANGLE_VNC (the VNC endpoint, HOST:PORT)",
      !passwordFile && "WRANGLE_VNC_PASSWORD_FILE (the path to the VNC password file)",
    ].filter(Boolean).join(" and ");
    throw new Error(
      `The vnc tool is not configured: ${missing} ${missing.includes(" and ") ? "are" : "is"} not set. ` +
        "(WRANGLE_VNC_USERNAME is optional, only for a macOS guest's Screen Sharing.) " +
        "Ask the user to set the environment variables; do not guess or pass them yourself."
    );
  }
  return username ? { endpoint, passwordFile, username } : { endpoint, passwordFile };
}

// The grounder is optional: only offered when WRANGLE_VNC_GROUNDER is set. The model never sees
// the URL, model name or key; they stay in the environment the wrangle-vnc child reads.
export function grounderConfigured(env: VncEnv): boolean {
  return Boolean(env.WRANGLE_VNC_GROUNDER?.trim());
}

// The escalation grounder is optional too; the child wrangle-vnc reads its URL, model and key
// straight from the inherited environment, so the model never sees them.
export function escalationConfigured(env: VncEnv): boolean {
  return Boolean(env.WRANGLE_VNC_GROUNDER_ESCALATE?.trim());
}

export function requireGrounder(env: VncEnv): string {
  const url = env.WRANGLE_VNC_GROUNDER?.trim();
  if (!url) {
    throw new Error(
      "The vnc ground action is not configured: WRANGLE_VNC_GROUNDER is not set. " +
        "Ask the user to set WRANGLE_VNC_GROUNDER to the local grounder's OpenAI-compatible base URL " +
        "(for example http://127.0.0.1:8090/v1); WRANGLE_VNC_GROUNDER_MODEL " +
        "(default mlx-community/Holo-3.1-4B-4bit) and WRANGLE_VNC_GROUNDER_KEY are optional. " +
        "See vnc/grounder/README.md."
    );
  }
  return url;
}

export function typeSettle(text: string): number {
  return Math.min(3, 0.5 + 0.03 * [...text].length);
}

function need(value: unknown, name: string): void {
  if (value === undefined || value === null || value === "") {
    throw new Error(`${name} is required for this vnc action`);
  }
}

function coordinate(value: unknown, name: string): string {
  need(value, name);
  if (!Number.isInteger(value)) throw new Error(`${name} must be an integer framebuffer pixel`);
  return String(value);
}

function endpointArgs(config: VncConfig): string[] {
  const args = ["vnc", "--endpoint", config.endpoint, "--password-file", config.passwordFile];
  if (config.username) args.push("--username", config.username);
  return args;
}

// Build one `wrangle vnc` argument list. `shot` is the output path for screenshot and the
// post-action capture for observe and every input action.
export function vncArguments(params: VncParams, config: VncConfig, shot?: string | null): string[] {
  const args = endpointArgs(config);
  const shotArgs = shot ? ["--shot", shot] : [];
  // Input actions with a shot observe in the same session, so the refs and annotated image come
  // from the post-action frame without a second connection.
  const observeArg = shot ? ["--observe"] : [];
  // An explicit match wins; otherwise input replies are brief (only changed and nearby refs).
  const replyArgs = params.match ? ["--match", params.match] : shot ? ["--brief"] : [];
  switch (params.action) {
    case "observe": {
      args.push("observe");
      if (params.match) args.push("--match", params.match);
      if (params.min_confidence !== undefined) args.push("--min-confidence", String(params.min_confidence));
      args.push(...shotArgs);
      return args;
    }
    case "screenshot": {
      need(shot, "an output path");
      args.push("screenshot", shot!);
      if (params.ref !== undefined && params.region !== undefined) {
        throw new Error("screenshot takes either ref or region, not both");
      }
      if (params.ref !== undefined) args.push("--ref", coordinate(params.ref, "ref"));
      if (params.region !== undefined) {
        if (!/^\d+,\d+,\d+,\d+$/.test(params.region)) throw new Error("region must be X,Y,W,H in framebuffer pixels");
        args.push("--region", params.region);
      }
      if (params.scale !== undefined) {
        if (params.ref === undefined && params.region === undefined) throw new Error("scale needs ref or region");
        args.push("--scale", String(params.scale));
      }
      return args;
    }
    case "click": {
      if (params.says !== undefined) {
        if (params.ref !== undefined || params.x !== undefined || params.y !== undefined) {
          throw new Error("click takes either ref, x/y, or says, not both");
        }
        need(params.says.trim(), "says");
        args.push("click", "--says", params.says);
      } else if (params.ref !== undefined) {
        if (params.x !== undefined || params.y !== undefined) {
          throw new Error("click takes either ref or x/y, not both");
        }
        args.push("click", "--ref", coordinate(params.ref, "ref"));
      } else {
        args.push("click", coordinate(params.x, "x"), coordinate(params.y, "y"));
      }
      if (params.button) args.push("--button", params.button);
      if (params.count !== undefined) {
        need(params.count, "count");
        if (!Number.isInteger(params.count) || params.count < 1) throw new Error("count must be at least 1");
        args.push("--count", String(params.count));
      }
      args.push(...shotArgs, ...observeArg, ...replyArgs);
      return args;
    }
    case "type": {
      need(params.text, "text");
      // The guest takes the keystrokes in slower than they are sent, so the picture after typing
      // waits longer for longer text (a fixed 0.5 s caught a half-typed command line).
      const settle = shot ? ["--settle", typeSettle(params.text!).toFixed(2)] : [];
      args.push("type", params.text!, ...shotArgs, ...observeArg, ...replyArgs, ...settle);
      return args;
    }
    case "key": {
      need(params.key, "key");
      args.push("key", params.key!, ...shotArgs, ...observeArg, ...replyArgs);
      return args;
    }
    case "scroll": {
      if (params.ref !== undefined) {
        if (params.x !== undefined || params.y !== undefined) {
          throw new Error("scroll takes either ref or x/y, not both");
        }
        args.push("scroll", "--ref", coordinate(params.ref, "ref"));
      } else {
        args.push("scroll", coordinate(params.x, "x"), coordinate(params.y, "y"));
      }
      if (params.dy !== undefined) args.push("--dy", String(params.dy));
      if (params.dx !== undefined) args.push("--dx", String(params.dx));
      args.push(...shotArgs, ...observeArg, ...replyArgs);
      return args;
    }
    case "steps": {
      if (!Array.isArray(params.steps) || params.steps.length === 0) {
        throw new Error("steps is required for this vnc action");
      }
      args.push("steps", "--batch", JSON.stringify(params.steps), ...shotArgs, ...observeArg, ...replyArgs);
      return args;
    }
    case "ground": {
      need(params.description?.trim(), "description");
      if (params.escalate !== undefined && !["auto", "always", "never"].includes(params.escalate)) {
        throw new Error("escalate must be auto, always or never");
      }
      args.push("ground", params.description!);
      if (shot) args.push("--shot", shot);
      if (params.escalate) args.push("--escalate", params.escalate);
      return args;
    }
    case "drag": {
      const hasRefs = params.from_ref !== undefined || params.to_ref !== undefined;
      const hasCoords = [params.from_x, params.from_y, params.to_x, params.to_y].some((v) => v !== undefined);
      if (hasRefs) {
        if (hasCoords) throw new Error("drag takes either from_ref/to_ref or from_x/from_y/to_x/to_y, not both");
        need(params.from_ref, "from_ref");
        need(params.to_ref, "to_ref");
        args.push(
          "drag",
          "--from-ref", coordinate(params.from_ref, "from_ref"),
          "--to-ref", coordinate(params.to_ref, "to_ref")
        );
      } else {
        args.push(
          "drag",
          coordinate(params.from_x, "from_x"),
          coordinate(params.from_y, "from_y"),
          coordinate(params.to_x, "to_x"),
          coordinate(params.to_y, "to_y")
        );
      }
      args.push(...shotArgs, ...observeArg, ...replyArgs);
      return args;
    }
  }
}

// Persistent sessions are on unless WRANGLE_VNC_SESSION=0 (only "0" disables them).
export function sessionEnabled(env: { WRANGLE_VNC_SESSION?: string }): boolean {
  return env.WRANGLE_VNC_SESSION?.trim() !== "0";
}

export function sessionStartArguments(config: VncConfig): string[] {
  return [...endpointArgs(config), "session", "start"];
}

// Starts the persistent session once per tool process, on the first vnc call. A failed start is
// forgotten so a later call can retry; WRANGLE_VNC_SESSION=0 skips it entirely.
export function createSessionStarter(
  env: { WRANGLE_VNC_SESSION?: string },
  start: () => Promise<void>
): () => Promise<void> {
  let started: Promise<void> | null = null;
  return () => {
    if (!sessionEnabled(env)) return Promise.resolve();
    if (!started) {
      started = start().catch((error) => {
        started = null;
        throw error;
      });
    }
    return started;
  };
}

// `wrangle vnc ground` prints `point X,Y  (model ...)`; pull the framebuffer point out for details.
export function groundPointFromOutput(output: string): { x: number; y: number } | null {
  const match = output.match(/^point[ \t]+(-?\d+),(-?\d+)\b/m);
  return match ? { x: Number(match[1]), y: Number(match[2]) } : null;
}

// `wrangle vnc` prints `shot PATH` for observe, `shot PATH WxH` for screenshot, and adds `  (close-up of ...)`
// for one with ref or region. Return the path.
export function shotPathFromOutput(output: string): string | null {
  const match = output.match(/^shot[ \t]+(.+?)(?:[ \t]+\d+x\d+(?:[ \t]+\(close-up of .*\))?)?$/m);
  return match ? match[1] : null;
}

// The guidance shown to the model for the pi `vnc` tool, kept here so Node tests can check it.
export const vncGuidance: string[] = [
  "The screen is a remote VM, not this Mac: observe first to see what is on it, and act only on refs from the latest observe or input-action reply.",
  "Act by ref (click, scroll, drag) whenever the target is visible text or an [icon] box; fall back to x/y only when there is no ref for the target. If a ref is refused as stale or out of range, observe again instead of guessing coordinates.",
  "Use key combos for shortcuts (for example super+return to open a terminal on Hyprland, super+w to close a window, ctrl+shift+t for a new tab); do not hunt for menu items when a shortcut exists.",
  "On a macOS guest, super/cmd is Command (for example key cmd+space opens Spotlight); macOS ignores input in a session's first seconds, so each input action takes about 3 s or more there. Mac screens may be 3200x2000 (Retina), so use refs from observe rather than guessing coordinates.",
  "After every action, check the fresh refs and screenshot that come back to confirm the result before acting again.",
  "When you can already see the whole sequence (click a field, select, type, press Return), send it as one steps call. Use says for a menu item or button that an earlier step in the same batch will bring up; prefer a ref for what you can already see. Refs all come from the last look. When the rest of the batch depends on a step landing right (a click on a cell or field by x/y, a page or dialog opening), give that step expect with text that proves it, such as the cell address or the dialog's title; the batch stops there if the screen does not say so. When you do not know the exact words an unseen menu, dialog or page will show, end the batch there and look; never batch past something consequential or something you need to read first.",
  "Replies after an input action are brief by default: they list only refs whose text is new or changed since the previous observe and refs near the input point (the header gives the counts). Call observe for the full list, or pass match (a case-insensitive regex) to list only refs whose text matches (refs keep their numbers, so click ref N still works for a ref that was hidden).",
  "To change part of a text field, put the cursor where the change goes (click there, or arrow keys, home/end) and edit in place, selecting just the span to replace with shift+arrows; do not select all and retype the whole field, because replacing it empties it for a moment and a page that reacts to its content sees that.",
  "Use type for text into an already focused field, including emoji and symbols outside Latin-1: type handles them itself by setting the guest clipboard and pasting, so never open the macOS emoji picker or type them by hand. Finish commands with a literal \\n in the text or press Return with key. Pasting replaces the guest clipboard (it is not restored).",
  "Never type passwords or secrets. Stop and ask before anything consequential on the remote machine.",
  "Use screenshot only when layout, images or the annotated view matters; observe already returns the text list and annotated image.",
  "To read small or hard text (a CAPTCHA, fine print, a tiny label), take screenshot with ref (that ref's box) or region (X,Y,W,H): it comes back cropped and enlarged up to 4x. Never zoom the page or the app (cmd+plus) to read something; zoom changes the layout and stays after you leave.",
  "Use ground for icons and controls with no OCR text (Dock icons, menu-bar status items, toolbar buttons, canvas controls); describe the target plainly, e.g. 'the Control Center icon in the menu bar' or 'the Calculator icon in the Dock'.",
  "ground auto-escalates to a stronger model unless its first point lands on a text ref whose text matches the description: it escalates when the point hits an [icon] ref (unverifiable), no ref, or text that does not match (escalate: auto, the default); pass escalate 'always' for a hard target or 'never' to skip. The point line says which model answered and why it escalated or accepted; act on the final 'answer:' line (click that ref or x,y).",
  "ground also saves the refs it observed, and prints the ref the final point landed on (number and text or [icon]) when there is one, so after ground you can click --ref N or the reported x/y.",
  "After ground, check the close-up image to confirm the dot is on the target before clicking; then click the reported x/y (or its ref) with the click action.",
  "ground needs WRANGLE_VNC_GROUNDER in the environment; if it is unavailable, ask the user to set it rather than guessing coordinates.",
];
