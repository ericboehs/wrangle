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
  vncGuidance,
  type VncParams,
} from "./lib/vnc.ts";
import { EXIT_HINTS, runWrangle, sendNewestShots, shotPath, wrangleCommand } from "./lib/wrangle.ts";

// A typed front for `wrangle vnc`: observe the remote VM's framebuffer as numbered OCR refs, then
// click, type, key, scroll and drag by ref. Every input action returns the fresh refs and a
// screenshot of the result so the model never needs an extra call to see what changed.

const ALL_ACTIONS = ["observe", "screenshot", "click", "type", "key", "scroll", "drag", "steps", "ground"] as const;
// ground is only offered when a local grounder is configured; the model never sees its URL or key.
const ACTIONS = (grounderConfigured(process.env)
  ? [...ALL_ACTIONS]
  : ALL_ACTIONS.filter((action) => action !== "ground")) as unknown as typeof ALL_ACTIONS;

const Step = Type.Object({
  action: StringEnum(["click", "type", "key", "scroll", "drag"] as const, {
    description: "the input action for this step",
  }),
  ref: Type.Optional(Type.Integer({ minimum: 1 })),
  says: Type.Optional(Type.String({ description: "click step: visible text to click instead of ref/x/y (for a menu item an earlier step opens)" })),
  x: Type.Optional(Type.Integer({ minimum: 0 })),
  y: Type.Optional(Type.Integer({ minimum: 0 })),
  button: Type.Optional(StringEnum(["left", "middle", "right"] as const)),
  count: Type.Optional(Type.Integer({ minimum: 1 })),
  text: Type.Optional(Type.String()),
  key: Type.Optional(Type.String({ minLength: 1 })),
  dy: Type.Optional(Type.Integer()),
  dx: Type.Optional(Type.Integer()),
  from_ref: Type.Optional(Type.Integer({ minimum: 1 })),
  to_ref: Type.Optional(Type.Integer({ minimum: 1 })),
  from_x: Type.Optional(Type.Integer({ minimum: 0 })),
  from_y: Type.Optional(Type.Integer({ minimum: 0 })),
  to_x: Type.Optional(Type.Integer({ minimum: 0 })),
  to_y: Type.Optional(Type.Integer({ minimum: 0 })),
  wait: Type.Optional(Type.Number({ minimum: 0, maximum: 5, description: "seconds to wait after this step" })),
  expect: Type.Optional(Type.String({ minLength: 1, description: "text the screen must show after this step, else the batch stops there" })),
});

const Parameters = Type.Object({
  action: StringEnum(ACTIONS, {
    description:
      "observe: OCR the remote screen into numbered text and [icon] refs (with an annotated image). screenshot: plain image, or with ref/region an enlarged close-up for small text. " +
      "click: ref, x/y, or says (visible text to find on the current screen), with button and count. type: text into the focused field. key: a key combo such as " +
      "super+return or ctrl+shift+t. scroll: at ref or x/y, by dy/dx notches. drag: between two refs or coordinates. " +
      "steps: run 1 to 16 click/type/key/scroll/drag steps in one call, with refs from the last observe and says on click steps; stops before a later ref if the screen changed there, or after a step whose expect text does not show. " +
      "ground: ask the local vision grounder where a described icon or control is, returning a framebuffer point, the " +
      "ref it landed on (if any) and a close-up image with a dot. Auto-escalates to a stronger model unless the first " +
      "point lands on a text ref matching the description (escalates on [icon] refs, no ref, or non-matching text) unless escalate is never. " +
      "Every input action returns the fresh refs and an annotated screenshot taken after it; by default the reply lists only changed refs and refs near the input (call observe for all refs, or pass match).",
  }),
  ref: Type.Optional(Type.Integer({ minimum: 1, description: "click/scroll: the ref number from the latest observe; screenshot: a close-up of that ref" })),
  says: Type.Optional(Type.String({ description: "click: visible text to click instead of ref/x/y; best for a menu item or button an earlier step in the same batch brings up" })),
  region: Type.Optional(Type.String({ description: "screenshot: a close-up of X,Y,W,H in framebuffer pixels" })),
  scale: Type.Optional(Type.Number({ minimum: 1, maximum: 4, description: "screenshot close-up: enlargement (default: up to 4x, to about 1400 px)" })),
  steps: Type.Optional(Type.Array(Step, { minItems: 1, maxItems: 16, description: "steps: the sequence of actions to run in one call" })),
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
  return { type: "image" as const, data: readFileSync(path).toString("base64"), mimeType: "image/jpeg" };
}

export default function vnc(pi: ExtensionAPI) {
  sendNewestShots(pi, "vnc");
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
      "refs and a screenshot of the result; by default the reply lists only changed refs and refs near the input " +
      "(call observe for all refs, or pass match). The endpoint, password and optional macOS username come from the environment.",
    promptSnippet: "Drive a remote VM over VNC: observe numbered OCR refs, act by ref, key combos, screenshot",
    promptGuidelines: vncGuidance,
    parameters: Parameters,
    executionMode: "sequential",

    async execute(_toolCallId, params: Params, signal) {
      await ensureSession();
      // These can stop on purpose (exit 1), and then the reply still shows where things stand.
      if (params.action === "steps" || (params.action === "click" && params.says !== undefined)) {
        const config = vncConfig(process.env);
        const shot = shotPath("window.jpg");
        const [command, ...prefix] = wrangleCommand();
        const run = await pi.exec(command, [...prefix, ...vncArguments(params, config, shot)], { signal, timeout: 180_000 });
        const output = [run.stdout.trim(), run.stderr.trim()].filter(Boolean).join("\n");
        if (run.code !== 0 && run.code !== 1) {
          throw new Error(`${output || "no output"}\n${EXIT_HINTS[run.code] ?? "Wrangle failed."}`);
        }
        const image = imageFor(shotPathFromOutput(output) ?? shot);
        const note = image ? `\n(screenshot taken right after the ${params.action}; each box in the image is labelled with its ref from the list above.)` : "";
        const text = `${output.replace(/^shot[ \t]+.*\n?/m, "").trimEnd()}${note}`;
        return {
          content: [{ type: "text" as const, text }, ...(image ? [image] : [])],
          details: { action: params.action, stopped: run.code === 1 },
        };
      }
      if (params.action === "ground") {
        requireGrounder(process.env);
        const config = vncConfig(process.env);
        const shot = shotPath("window.jpg");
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
      const shot = shotPath("window.jpg");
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
      const detail = args.action === "steps"
        ? `${args.steps?.length ?? 0} steps`
        : args.description !== undefined
        ? args.description
        : args.ref !== undefined
          ? `#${args.ref}`
          : args.from_ref !== undefined
            ? `#${args.from_ref}→#${args.to_ref}`
            : args.x !== undefined
              ? `${args.x},${args.y}`
              : args.says ?? args.key ?? args.text ?? args.match;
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
