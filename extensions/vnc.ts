import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { StringEnum } from "@earendil-works/pi-ai";
import { Text } from "@earendil-works/pi-tui";
import { Type } from "typebox";
import { existsSync, readFileSync } from "node:fs";
import {
  createSessionStarter,
  groundPointFromOutput,
  grounderConfigured,
  requireGrounder,
  sessionStartArguments,
  shotPathFromOutput,
  vncArguments,
  vncConfig,
  type VncParams,
} from "./lib/vnc.ts";
import { EXIT_HINTS, runWrangle, shotPath } from "./lib/wrangle.ts";

// A typed front for `wrangle vnc`: observe the remote VM's framebuffer as numbered OCR refs, then
// click, type, key, scroll and drag by ref. Every input action returns the fresh refs and a
// screenshot of the result so the model never needs an extra call to see what changed.

const ALL_ACTIONS = ["observe", "screenshot", "click", "type", "key", "scroll", "drag", "ground"] as const;
// ground is only offered when a local grounder is configured; the model never sees its URL or key.
const ACTIONS = (grounderConfigured(process.env)
  ? [...ALL_ACTIONS]
  : ALL_ACTIONS.filter((action) => action !== "ground")) as unknown as typeof ALL_ACTIONS;

const Parameters = Type.Object({
  action: StringEnum(ACTIONS, {
    description:
      "observe: OCR the remote screen into numbered text and [icon] refs (with an annotated image). screenshot: plain image. " +
      "click: ref or x/y, with button and count. type: text into the focused field. key: a key combo such as " +
      "super+return or ctrl+shift+t. scroll: at ref or x/y, by dy/dx notches. drag: between two refs or coordinates. " +
      "ground: ask the local vision grounder where a described icon or control is, returning a framebuffer point, the " +
      "ref it landed on (if any) and a close-up image with a dot. Auto-escalates to a stronger model unless the first " +
      "point lands on a text ref matching the description (escalates on [icon] refs, no ref, or non-matching text) unless escalate is never. " +
      "Every input action returns the fresh refs and an annotated screenshot taken after it.",
  }),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "click/scroll: the ref number from the latest observe" })),
  x: Type.Optional(Type.Integer({ minimum: 0, description: "click/scroll: framebuffer X pixel" })),
  y: Type.Optional(Type.Integer({ minimum: 0, description: "click/scroll: framebuffer Y pixel" })),
  button: Type.Optional(StringEnum(["left", "middle", "right"] as const, { description: "click: mouse button (default left)" })),
  count: Type.Optional(Type.Integer({ minimum: 1, description: "click: number of clicks (default 1)" })),
  text: Type.Optional(Type.String({ minLength: 1, description: "type: literal text; a literal \\n presses Return; emoji and symbols outside Latin-1 are pasted via the guest clipboard automatically" })),
  key: Type.Optional(Type.String({ minLength: 1, description: "key: combo, e.g. super+return, ctrl+shift+t, Escape" })),
  dy: Type.Optional(Type.Integer({ description: "scroll: vertical notches; positive is down" })),
  dx: Type.Optional(Type.Integer({ description: "scroll: horizontal notches; positive is right" })),
  from_ref: Type.Optional(Type.Integer({ minimum: 1, description: "drag: ref to start at" })),
  to_ref: Type.Optional(Type.Integer({ minimum: 1, description: "drag: ref to end at" })),
  from_x: Type.Optional(Type.Integer({ minimum: 0, description: "drag: start X pixel" })),
  from_y: Type.Optional(Type.Integer({ minimum: 0, description: "drag: start Y pixel" })),
  to_x: Type.Optional(Type.Integer({ minimum: 0, description: "drag: end X pixel" })),
  to_y: Type.Optional(Type.Integer({ minimum: 0, description: "drag: end Y pixel" })),
  match: Type.Optional(Type.String({ description: "observe and input actions: case-insensitive regex filter over ref texts; refs keep their numbers" })),
  min_confidence: Type.Optional(Type.Number({ minimum: 0, maximum: 1, description: "observe: drop OCR lines below this confidence (default 0.3)" })),
  description: Type.Optional(
    Type.String({
      minLength: 1,
      description: "ground: what to find on the remote screen, e.g. 'the Calculator icon in the Dock'",
    })
  ),
  escalate: Type.Optional(
    StringEnum(["auto", "always", "never"] as const, {
      description: "ground: auto (default) accepts the first point only when it lands on a text ref matching the description, and escalates on an [icon] ref, no ref, or non-matching text; always asks the stronger model; never skips it",
    })
  ),
});

type Params = VncParams;

function imageFor(path: string | null) {
  if (!path || !existsSync(path)) return null;
  return { type: "image" as const, data: readFileSync(path).toString("base64"), mimeType: "image/png" };
}

export default function vnc(pi: ExtensionAPI) {
  const ensureSession = createSessionStarter(process.env, async () => {
    const config = vncConfig(process.env);
    try {
      await runWrangle(pi, sessionStartArguments(config), undefined, 30_000);
    } catch (error) {
      if (String(error).includes("already running")) return;
      throw error;
    }
  });

  pi.registerTool({
    name: "vnc",
    label: "VNC",
    description:
      "Drive a remote VM through a headless VNC connection: observe the screen as numbered OCR text refs, " +
      "click/scroll/drag by ref or pixel, type text and send key combos. Each input action returns the fresh " +
      "refs and a screenshot of the result. The endpoint, password and optional macOS username come from the environment.",
    promptSnippet: "Drive a remote VM over VNC: observe numbered OCR refs, act by ref, key combos, screenshot",
    promptGuidelines: [
      "The screen is a remote VM, not this Mac: observe first to see what is on it, and act only on refs from the latest observe or input-action reply.",
      "Act by ref (click, scroll, drag) whenever the target is visible text or an [icon] box; fall back to x/y only when there is no ref for the target. If a ref is refused as stale or out of range, observe again instead of guessing coordinates.",
      "Use key combos for shortcuts (for example super+return to open a terminal on Hyprland, super+w to close a window, ctrl+shift+t for a new tab); do not hunt for menu items when a shortcut exists.",
      "On a macOS guest, super/cmd is Command (for example key cmd+space opens Spotlight); macOS ignores input in a session's first seconds, so each input action takes about 3 s or more there. Mac screens may be 3200x2000 (Retina), so use refs from observe rather than guessing coordinates.",
      "After every action, check the fresh refs and screenshot that come back to confirm the result before acting again.",
      "On a long page or a screen with many refs, pass match (a case-insensitive regex) to observe or any input action so the reply lists only refs whose text matches (plus a 'refs N of M' count line). Refs keep their numbers, so click ref N still works for a ref the match hid.",
      "Use type for text into an already focused field, including emoji and symbols outside Latin-1: type handles them itself by setting the guest clipboard and pasting, so never open the macOS emoji picker or type them by hand. Finish commands with a literal \\n in the text or press Return with key. Pasting replaces the guest clipboard (it is not restored).",
      "Never type passwords or secrets. Stop and ask before anything consequential on the remote machine.",
      "Use screenshot only when layout, images or the annotated view matters; observe already returns the text list and annotated image.",
      "Use ground for icons and controls with no OCR text (Dock icons, menu-bar status items, toolbar buttons, canvas controls); describe the target plainly, e.g. 'the Control Center icon in the menu bar' or 'the Calculator icon in the Dock'.",
      "ground auto-escalates to a stronger model unless its first point lands on a text ref whose text matches the description: it escalates when the point hits an [icon] ref (unverifiable), no ref, or text that does not match (escalate: auto, the default); pass escalate 'always' for a hard target or 'never' to skip. The point line says which model answered and why it escalated or accepted; act on the final 'answer:' line (click that ref or x,y).",
      "ground also saves the refs it observed, and prints the ref the final point landed on (number and text or [icon]) when there is one, so after ground you can click --ref N or the reported x/y.",
      "After ground, check the close-up image to confirm the dot is on the target before clicking; then click the reported x/y (or its ref) with the click action.",
      "ground needs WRANGLE_VNC_GROUNDER in the environment; if it is unavailable, ask the user to set it rather than guessing coordinates.",
    ],
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: Params, signal) {
      await ensureSession();
      if (params.action === "ground") {
        requireGrounder(process.env);
        const config = vncConfig(process.env);
        const shot = shotPath();
        const output = await runWrangle(pi, vncArguments(params, config, shot), signal, 120_000, {
          ...EXIT_HINTS,
          4: "The grounder returned no point; its reply is above. Check the description or observe the screen.",
        });
        const image = imageFor(shotPathFromOutput(output) ?? shot);
        const point = groundPointFromOutput(output);
        return {
          content: [{ type: "text" as const, text: output }, ...(image ? [image] : [])],
          details: { action: params.action, ...(point ? { point } : {}) },
        };
      }
      const config = vncConfig(process.env);
      const shot = shotPath();
      const output = await runWrangle(pi, vncArguments(params, config, shot), signal);
      const details = { action: params.action };

      if (params.action === "observe") {
        const image = imageFor(shotPathFromOutput(output) ?? shot);
        const text = `${output}\nEach box in the image is labelled with its ref from the list above.`;
        return { content: [{ type: "text" as const, text }, ...(image ? [image] : [])], details };
      }
      if (params.action === "screenshot") {
        const image = imageFor(shotPathFromOutput(output) ?? shot);
        return { content: [{ type: "text" as const, text: output || "(no screenshot)" }, ...(image ? [image] : [])], details };
      }

      // The input action observed in the same session, so its output already has the fresh refs
      // and its shot is the annotated post-action image.
      const refs = output.replace(/^shot[ \t]+.*\n?/m, "").trimEnd();
      const image = imageFor(shotPathFromOutput(output) ?? shot);
      const text = `${refs}\n(screenshot taken right after the ${params.action}; each box in the image is labelled with its ref from the list above.)`;
      return { content: [{ type: "text" as const, text }, ...(image ? [image] : [])], details };
    },

    renderCall(args: Params, theme) {
      let text = theme.fg("toolTitle", theme.bold(`VNC ${args.action}`));
      const detail = args.description !== undefined
        ? args.description
        : args.ref !== undefined
          ? `#${args.ref}`
          : args.from_ref !== undefined
            ? `#${args.from_ref}→#${args.to_ref}`
            : args.x !== undefined
              ? `${args.x},${args.y}`
              : args.key ?? args.text ?? args.match;
      if (detail !== undefined) text += ` ${theme.fg("dim", String(detail).slice(0, 100))}`;
      return new Text(text, 0, 0);
    },

    renderResult(result, { isPartial, expanded }, theme) {
      if (isPartial) return new Text(theme.fg("warning", "Working…"), 0, 0);
      const first = result.content?.find((item: any) => item.type === "text") as { text?: string } | undefined;
      const lines = (first?.text ?? "").split("\n");
      const shown = expanded ? lines : lines.slice(0, 4);
      return new Text(theme.fg("dim", shown.join("\n")), 0, 0);
    },
  });
}
