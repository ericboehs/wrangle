import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { execFile } from "node:child_process";
import { readFile, rm } from "node:fs/promises";
import { join } from "node:path";
import { promisify } from "node:util";

// Keep subprocesses in pi's process group so Stop reaches the Mac helper too.
const run = promisify(execFile);
// From `wrangle agent-tool`: a question is waiting in the run's folder, or the user is speaking.
const ASK = 4;
const PAUSED = 6;

export default function (pi: ExtensionAPI) {
  const ruby = process.env.WRANGLE_AGENT_RUBY!;
  const script = process.env.WRANGLE_AGENT_SCRIPT!;
  const shot = process.env.WRANGLE_AGENT_SHOT!;
  const dir = process.env.WRANGLE_AGENT_DIR!;
  let actions = 0;
  // In a voice session each request has its own 20 actions: `wrangle agent --session` counts them in "turn".
  let turn = "";
  // The size of the last picture the model saw, for marks it places by x and y in it.
  let image: [number, number] | undefined;
  // The display that picture showed, in points: a mark placed in it is refused once the app is on another.
  let display: number[] | undefined;

  const read = (name: string) => readFile(join(dir, name), "utf8").catch(() => "");
  const sleep = (ms: number, signal?: AbortSignal) =>
    new Promise((done) => { const timer = setTimeout(done, ms); signal?.addEventListener("abort", () => { clearTimeout(timer); done(undefined); }); });

  // Runs the tool; a question or a pause comes back as its exit code, anything else that fails throws.
  async function call(args: string[], signal?: AbortSignal) {
    try {
      const { stdout } = await run(ruby, [script, "agent-tool", ...args], { signal });
      return { stdout, code: 0 };
    } catch (error: any) {
      if (error.code === ASK || error.code === PAUSED) return { stdout: error.stdout ?? "", code: error.code };
      throw new Error(error.stderr?.trim() || error.stdout?.trim() || error.message);
    }
  }

  async function result(text: string, signal?: AbortSignal) {
    const content: any[] = [{ type: "text" as const, text: text.replace(/^(shot|display) .*$/gm, "").trim() || "Front app" }];
    const shown = text.match(/^display (-?\d+),(-?\d+),(\d+),(\d+)$/m);
    try {
      // At most 1280 on the long side, about 1 MP for 16:10, so the API does not scale it again and the pixels
      // the model gives back are the ones measured here.
      await run("/usr/bin/sips", ["-Z", "1280", shot], { signal });
      const { stdout } = await run("/usr/bin/sips", ["-g", "pixelWidth", "-g", "pixelHeight", shot], { signal });
      const size = (name: string) => Number(stdout.match(new RegExp(`${name}: (\\d+)`))?.[1]);
      image = size("pixelWidth") && size("pixelHeight") ? [size("pixelWidth"), size("pixelHeight")] : undefined;
      display = shown ? shown.slice(1).map(Number) : undefined;
      content.push({ type: "image" as const, data: (await readFile(shot)).toString("base64"), mimeType: "image/jpeg" });
    } catch {
      // No step ran, so there is no new picture.
    }
    return { content, details: {} };
  }

  const exists = (name: string) => readFile(join(dir, name)).then(() => true, () => false);

  // While the user speaks a correction nothing runs. If they said one meanwhile, this step is dropped for it.
  async function corrected(signal?: AbortSignal) {
    const before = await read("corrections");
    while (!signal?.aborted && (await exists("hold"))) await sleep(100, signal);
    return (await read("corrections")) !== before;
  }

  pi.registerTool({
    name: "screen", label: "Look", executionMode: "sequential",
    description: "Look at the front app and menu bar without sending input.",
    parameters: Type.Object({}),
    async execute(_, __, signal) {
      await rm(shot, { force: true });
      return result((await call(["look"], signal)).stdout, signal);
    },
  });
  pi.registerTool({
    name: "act", label: "Act", executionMode: "sequential",
    description: 'Act and see the result. Use click "label", double click, type "text", press cmd+f, scroll down/up, open APP or URL (with a path or query, in full: https://site.com/path?q=1). Join with then.',
    parameters: Type.Object({ request: Type.String({ minLength: 1 }) }),
    async execute(_, { request }, signal, __, ctx) {
      const now = await read("turn");
      if (now !== turn) { turn = now; actions = 0; }
      if (++actions > 20) throw new Error("20 actions reached. Stop and tell the user what remains to do by hand.");
      if (await corrected(signal)) return result("Not done: the user gave a correction. Follow it instead.", signal);
      await rm(shot, { force: true });
      let output = "";
      let args = ["act", request];
      for (;;) {
        const { stdout, code } = await call(args, signal);
        output += stdout;
        if (code !== ASK) return result(output, signal);
        // The words are the guard's, from the step it checked; `wrangle agent` reads them from the same file.
        const pending = JSON.parse(await read("pending.json"));
        if (!(await ctx.ui.confirm(pending.question, pending.detail, { signal }))) {
          return result(`${output}\nThe user said no to: ${pending.detail.split("\n")[0]}. That step and the rest were not done. ${pending.done ? `${pending.done} ` : ""}` +
            "Do not try another way to do the same thing; ask in your answer if it is still needed.", signal);
        }
        args = ["act", request, "--from", String(pending.from)];
      }
    },
  });
  // Drawing sends no input: nothing to ask, and it is never in the next picture.
  if (process.env.WRANGLE_AGENT_DRAWS === "1") pi.registerTool({
    name: "draw", label: "Draw", executionMode: "sequential",
    description: "Show the user where something is: circle, box, arrow or a short label drawn over the screen for a few seconds. " +
      "Place each mark on text you see on screen (text, preferred: exact), or for something without text on x, y (and w, h) in pixels of the last picture. " +
      "Use labels like 1, 2, 3 for steps. Sends no clicks or keys.",
    parameters: Type.Object({
      marks: Type.Array(Type.Object({
        shape: Type.Union([Type.Literal("circle"), Type.Literal("box"), Type.Literal("arrow"), Type.Literal("label")]),
        text: Type.Optional(Type.String({ minLength: 1, maxLength: 80, description: "Text on screen to mark" })),
        x: Type.Optional(Type.Number()), y: Type.Optional(Type.Number()),
        w: Type.Optional(Type.Number()), h: Type.Optional(Type.Number()),
        label: Type.Optional(Type.String({ maxLength: 24, description: "A step number (1, 2, 3) or a few plain words" })),
      }), { minItems: 1, maxItems: 5 }),
    }),
    async execute(_, { marks }, signal) {
      const { stdout } = await call(["draw", JSON.stringify({ marks, image, display })], signal);
      return { content: [{ type: "text" as const, text: stdout.trim() || "Nothing was drawn." }], details: {} };
    },
  });
}
