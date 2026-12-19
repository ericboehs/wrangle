import { existsSync, readFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";

// A typed front for Wrangle's Safari session, so an agent drives a real Safari window through one
// tool instead of composing shell commands. Every call is one `wrangle` command against a session
// that lives between calls; Wrangle keeps its own rules about what may be clicked and when.

const ACTIONS = ["windows", "open", "attach", "observe", "act", "text", "screenshot", "close"] as const;

const Parameters = Type.Object({
  action: StringEnum(ACTIONS, {
    description:
      "windows: list Safari windows. open: open a URL in a new window Wrangle owns. attach: take over an existing " +
      "(signed-in) window by window_id. observe: list the numbered actions on the page. act: do one action by ref. " +
      "text: read the whole page's text. screenshot: see the window. close: release the session.",
  }),
  url: Type.Optional(Type.String({ description: "open: the URL to load" })),
  window_id: Type.Optional(Type.Integer({ description: "attach: a window_id from action=windows" })),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "act: the action number from the latest observe or act output" })),
  text: Type.Optional(
    Type.String({ minLength: 1, maxLength: 2000, description: "act: text to type, only for a fill action" })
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

// The checkout's own executable when this extension is loaded from one, so the tool and the engine
// it drives are the same version; otherwise whatever `wrangle` is on PATH.
function wrangleCommand(): string[] {
  if (process.env.WRANGLE_BIN) return [process.env.WRANGLE_BIN];
  const local = resolve(dirname(fileURLToPath(import.meta.url)), "..", "exe", "wrangle");
  return existsSync(local) ? ["ruby", local] : ["wrangle"];
}

const EXIT_HINTS: Record<number, string> = {
  2: "Usage error.",
  3: "The page moved or the ref is stale. Call observe and choose from the fresh list.",
  4: "This session is over. Open or attach a new one.",
  5: "No session or Safari is unavailable. Open or attach first.",
};

function argumentsFor(params: Params, session: string, shot: string | null, placement: string[]): string[] {
  const common = ["--session", session];
  const settle = params.settle === undefined ? [] : ["--settle", String(params.settle)];
  switch (params.action) {
    case "windows":
      return ["windows", "--titles"];
    case "open": {
      if (!params.url) throw new Error("open needs a url");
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
    if (params.action !== "open" || params.backend === "mcp") return [];
    if (params.display !== undefined) return ["--display", String(params.display), "--side", "left"];
    const listed = await pi.exec(command, [...prefix, "displays", "--json"], { signal, timeout: 20_000 });
    let displays: Array<{ display: number }> = [];
    try {
      displays = JSON.parse(listed.stdout);
    } catch {
      displays = [];
    }
    if (displays.some((screen) => screen.display === 1)) return ["--display", "1", "--side", "left"];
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
      "Use text to read content (the whole page, paged; pass match to search it, with context: 2 or so to bring the surrounding lines, since a matching line such as a date often sits apart from the title it belongs to). Sites word dates many ways, so match them broadly, e.g. 'ago|last week|yesterday|today|on [A-Z]', rather than one word like 'ago'. Use screenshot when labels are ambiguous or the page is visual.",
      "Page dialogs never block: a confirm is answered Cancel and reported. To accept one, act on its 'Allow the next confirm' ref, then press the control again, but only if the user wants that outcome.",
      "Never type passwords or secrets. Stop and ask before anything consequential: sending, posting, purchasing, deleting, or changing settings.",
      "Always call close when finished. Closing an attached window leaves it open for the user.",
    ],
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: Params, signal) {
      const session = params.session || "pi";
      const shot =
        params.action === "screenshot" ? join(mkdtempSync(join(tmpdir(), "wrangle-shot-")), "window.png") : null;
      const [command, ...prefix] = wrangleCommand();
      const placement = await placementFor(params, command, prefix, signal);
      const run = await pi.exec(command, [...prefix, ...argumentsFor(params, session, shot, placement)], {
        signal,
        timeout: 120_000,
      });
      const output = [run.stdout.trim(), run.stderr.trim()].filter(Boolean).join("\n");
      if (run.code !== 0) {
        const hint = EXIT_HINTS[run.code] ?? "Wrangle failed.";
        throw new Error(`${output || "no output"}\n${hint}`);
      }

      if (shot) {
        const data = readFileSync(shot).toString("base64");
        return {
          content: [
            { type: "text", text: `Screenshot of the scoped window: ${shot}` },
            { type: "image", data, mimeType: "image/png" },
          ],
          details: { action: params.action, session, path: shot },
        };
      }
      return {
        content: [{ type: "text", text: output || "(no output)" }],
        details: { action: params.action, session },
      };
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
