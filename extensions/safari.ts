import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { runWrangle, screenshotContent, shotPath, wrangleCommand } from "./lib/wrangle.ts";

// A typed front for Wrangle's Safari session, so an agent drives a real Safari window through one
// tool instead of composing shell commands. Every call is one `wrangle` command against a session
// that lives between calls; Wrangle keeps its own rules about what may be clicked and when.

const ACTIONS = ["windows", "open", "attach", "observe", "act", "text", "screenshot", "close"] as const;

const Parameters = Type.Object({
  action: StringEnum(ACTIONS, {
    description:
      "windows: list Safari windows. open: open a URL in a new window Wrangle owns. attach: take over an existing " +
      "(signed-in) window by window_id. observe: list the numbered actions on the page. act: do one action by ref. " +
      "text: read the whole page's text. screenshot: see the window with each action's ref drawn on it. " +
      "close: release the session.",
  }),
  url: Type.Optional(Type.String({ description: "open: the URL to load" })),
  window_id: Type.Optional(Type.Integer({ description: "attach: a window_id from action=windows" })),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "act: the action number from the latest observe or act output" })),
  text: Type.Optional(
    Type.String({ minLength: 1, maxLength: 2000, description: "act: text to type, only for a fill action" })
  ),
  select_range: Type.Optional(
    Type.String({ pattern: "^[0-9]+:[0-9]+$", description: "act: select START:END on a fill ref instead of typing (zero-based Unicode code points, end exclusive)" })
  ),
  match: Type.Optional(
    Type.String({ description: "observe/text: case-insensitive regex filter over action labels or text lines" })
  ),
  context: Type.Optional(
    Type.Integer({
      minimum: 0,
      maximum: 50,
      description: "text: with match, also return this many lines before and after each match (like grep -C)",
    })
  ),
  all: Type.Optional(Type.Boolean({ description: "observe: list every action instead of the first 25" })),
  offset: Type.Optional(Type.Integer({ minimum: 0, description: "text: character offset for paging" })),
  limit: Type.Optional(Type.Integer({ minimum: 1, description: "text: characters per page (default 20000)" })),
  viewport: Type.Optional(Type.Boolean({ description: "text: only what is on screen" })),
  settle: Type.Optional(
    Type.Number({ minimum: 0, maximum: 30, description: "observe/act/open: seconds to let the page settle" })
  ),
  display: Type.Optional(
    Type.Integer({ minimum: 0, description: "open: display index; defaults to the left half of the second monitor" })
  ),
  session: Type.Optional(Type.String({ description: "Session name, to run more than one window (default \"pi\")" })),
  tab_of: Type.Optional(
    Type.String({
      description:
        "open: open the URL in a new tab of the window that session opened (e.g. \"pi\"), for a lookup beside its page; close this session to close the tab",
    })
  ),
  backend: Type.Optional(
    StringEnum(["jxa", "mcp"] as const, {
      description: "open: jxa (default) drives your real Safari; mcp uses safaridriver's isolated automation tab",
    })
  ),
});

type Params = {
  action: (typeof ACTIONS)[number];
  url?: string;
  window_id?: number;
  ref?: number;
  text?: string;
  select_range?: string;
  match?: string;
  context?: number;
  all?: boolean;
  offset?: number;
  limit?: number;
  viewport?: boolean;
  settle?: number;
  display?: number;
  session?: string;
  backend?: "jxa" | "mcp";
};

function argumentsFor(params: Params, session: string, shot: string | null, placement: string[]): string[] {
  const common = ["--session", session];
  const settle = params.settle === undefined ? [] : ["--settle", String(params.settle)];
  switch (params.action) {
    case "windows":
      return ["windows", "--titles"];
    case "open": {
      if (!params.url) throw new Error("open needs a url");
      if (params.tab_of) return ["open", params.url, "--tab-of", params.tab_of, ...common, ...(settle.length ? settle : ["--settle", "3"])];
      const backend = params.backend === "mcp" ? ["--backend", "mcp"] : [];
      return ["open", params.url, ...backend, ...placement, ...common, ...(settle.length ? settle : ["--settle", "3"])];
    }
    case "attach":
      if (params.window_id === undefined) throw new Error("attach needs a window_id from action=windows");
      return ["attach", String(params.window_id), ...common];
    case "observe": {
      const args = ["observe", ...common, ...settle];
      if (params.match) args.push("--match", params.match);
      if (params.all) args.push("--all");
      return args;
    }
    case "act": {
      if (params.ref === undefined) throw new Error("act needs a ref from the latest observation");
      const args = ["act", String(params.ref), ...common, ...settle];
      if (params.text !== undefined) args.push("--text", params.text);
      if (params.select_range !== undefined) args.push("--select-range", params.select_range);
      return args;
    }
    case "text": {
      const args = ["text", ...common];
      if (params.match) args.push("--match", params.match);
      if (params.match && params.context !== undefined) args.push("--context", String(params.context));
      if (params.offset !== undefined) args.push("--offset", String(params.offset));
      if (params.limit !== undefined) args.push("--limit", String(params.limit));
      if (params.viewport) args.push("--viewport");
      return args;
    }
    case "screenshot":
      return ["screenshot", ...common, "--output", shot!];
    case "close":
      return ["close", ...common];
  }
}

export default function safari(pi: ExtensionAPI) {
  // A new window goes on the left half of the second monitor, out of the user's way. With no
  // second monitor the agent must ask rather than cover the screen the user is working on.
  async function placementFor(params: Params, command: string, prefix: string[], signal?: AbortSignal) {
    if (params.action !== "open" || params.backend === "mcp" || params.tab_of) return [];
    // A recording (the VM bench) wants the window to fill the screen rather than park on half of it.
    const side = process.env.WRANGLE_SAFARI_PLACEMENT === "full" ? [] : ["--side", "left"];
    if (params.display !== undefined) return ["--display", String(params.display), ...side];
    const listed = await pi.exec(command, [...prefix, "displays", "--json"], { signal, timeout: 20_000 });
    let displays: Array<{ display: number }> = [];
    try {
      displays = JSON.parse(listed.stdout);
    } catch {
      displays = [];
    }
    if (displays.some((screen) => screen.display === 1)) return ["--display", "1", ...side];
    throw new Error(
      "There is no second monitor to park the window on. Ask the user whether to open it on the main display " +
        "(then pass display: 0)."
    );
  }

  pi.registerTool({
    name: "safari",
    label: "Safari",
    description:
      "Drive one real Safari window through Wrangle: open a URL or attach to a window the user is already signed " +
      "in to, observe numbered actions (links, buttons, fields, keys, menus, also inside shadow DOM and same-origin " +
      "frames), act on one by ref, read the whole page's text, take a screenshot, and close. The session persists " +
      "between calls.",
    promptSnippet: "Drive a real Safari window: open/attach, observe, act by ref, read text, screenshot",
    promptGuidelines: [
      "Use safari when the user asks to use their browser or Safari, or a page needs their signed-in session. Prefer plain HTTP fetching for public static pages.",
      "Start with open (a new window Wrangle owns) or windows then attach (an existing signed-in window; attached windows are never navigated or closed by Wrangle).",
      "Act only on a ref from the latest observe or act output. Each act reports what changed and the fresh list; if it says the page moved or the ref is stale, observe again instead of retrying.",
      "Use text to read content (the whole page, paged; pass match to search it, with context: 2 or so to bring the surrounding lines, since a matching line such as a date often sits apart from the title it belongs to). Sites word dates many ways, so match them broadly, e.g. 'ago|last week|yesterday|today|on [A-Z]', rather than one word like 'ago'.",
      "Use screenshot when labels are vague, icons have no text, or layout matters: every control is boxed and numbered with its ref, and the same list comes back as text.",
      "Page dialogs never block: a confirm is answered Cancel and reported. To accept one, act on its 'Allow the next confirm' ref, then press the control again, but only if the user wants that outcome.",
      "When something on the page is time-critical (a countdown, a timer, something spreading, burning or being used up, a warning that work is about to be lost), handle it before anything else and in as few calls as you can: act straight from the latest list without reading or deliberating first. A field the page keeps rewriting still takes a fill.",
      "When you are unsure of a fact the task needs, look it up instead of guessing: open the search in a new tab beside your page (open with session \"lookup\" and tab_of set to your page's session), read what you need, then close the lookup session so the tab goes and your page is back in front. Acting on your page switches back to its tab by itself. Never navigate away from a page whose state the task depends on.",
      "Look back at your page after each lookup. If the task can no longer progress there (it ended, failed, or is waiting on nothing you can do), stop and report instead of searching on.",
      "To format text (bold, italic, a size or colour), use as few selections as you can: select a whole run and apply the format once when it may cover all of it, rather than one character at a time.",
      "Never type passwords or secrets. Stop and ask before anything consequential: sending, posting, purchasing, deleting, or changing settings.",
      "Always call close when finished. Closing an attached window leaves it open for the user.",
    ],
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: Params, signal) {
      const session = params.session || "pi";
      // A pinned session holds state the task would lose (a game tab, a half-filled form), so the
      // agent may open it once and drive it, but never close it; other sessions are new windows.
      const pinned = (process.env.WRANGLE_PINNED_SESSIONS || "").split(",").filter(Boolean);
      if (pinned.includes(session) && params.action === "close") {
        throw new Error(
          `Session "${session}" is pinned and stays open: closing it would lose its state. ` +
            `Keep driving it with observe/act/text; for other sites open a different session name (a new window).`
        );
      }
      const shot = params.action === "screenshot" ? shotPath() : null;
      const [command, ...prefix] = wrangleCommand();
      const placement = await placementFor(params, command, prefix, signal);
      const output = await runWrangle(pi, argumentsFor(params, session, shot, placement), signal);
      const content = shot ? screenshotContent(output) : [{ type: "text" as const, text: output || "(no output)" }];
      return { content, details: { action: params.action, session } };
    },

    renderCall(args: Params, theme) {
      let text = theme.fg("toolTitle", theme.bold(`Safari ${args.action}`));
      const detail = args.url ?? (args.ref !== undefined ? `#${args.ref}` : args.window_id ?? args.match);
      if (detail !== undefined) text += ` ${theme.fg("dim", String(detail).slice(0, 100))}`;
      if (args.text) text += ` ${theme.fg("dim", JSON.stringify(args.text.slice(0, 40)))}`;
      return new Text(text, 0, 0);
    },

    renderResult(result, { isPartial, expanded }, theme) {
      if (isPartial) return new Text(theme.fg("warning", "Working…"), 0, 0);
      const first = result.content?.find((item: any) => item.type === "text") as { text?: string } | undefined;
      const lines = (first?.text ?? "").split("\n");
      const shown = expanded ? lines : lines.slice(0, 3);
      return new Text(theme.fg("dim", shown.join("\n")), 0, 0);
    },
  });
}
