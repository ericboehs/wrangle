import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { execFile, spawn } from "node:child_process";
import { readFile, rm } from "node:fs/promises";
import { join } from "node:path";
import { promisify } from "node:util";

const run = promisify(execFile);
// A stopped tool has this long to let go of what it holds before it is killed.
const GRACE = 1500;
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
    const { stdout, stderr, code } = await tool([script, "agent-tool", ...args], signal);
    if (code === 0 || code === ASK || code === PAUSED) return { stdout, code };
    // Both: stdout says which step stopped and lists the places to choose from, stderr what else went wrong.
    const why = [stdout.replace(/^(shot|display) .*$/gm, ""), stderr].map((text) => text.trim()).filter(Boolean).join("\n");
    throw new Error(why || `Exit ${code}`);
  }

  // The tool leads a process group of its own, whose number it leaves in the run's folder for `wrangle agent`. A stop
  // goes to the whole group, so it reaches the Mac tool, which lets go of any key or button; the call returns only
  // once every process of the group is gone.
  async function tool(args: string[], signal?: AbortSignal) {
    if (signal?.aborted) throw new Error("Stopped");
    const child = spawn(ruby, args, { detached: true, stdio: ["ignore", "pipe", "pipe"] });
    const group = (name: NodeJS.Signals | 0) => { try { return process.kill(-child.pid!, name); } catch { return false; } };
    let deadline = 0;
    let kill: NodeJS.Timeout | undefined;
    const stop = () => {
      deadline = Date.now() + GRACE;
      group("SIGTERM");
      kill = setTimeout(() => group("SIGKILL"), GRACE);
    };
    signal?.addEventListener("abort", stop, { once: true });
    try {
      const out = await new Promise<{ stdout: string; stderr: string; code: number | null }>((resolve, reject) => {
        let stdout = "", stderr = "";
        child.stdout.setEncoding("utf8").on("data", (text: string) => { stdout += text; });
        child.stderr.setEncoding("utf8").on("data", (text: string) => { stderr += text; });
        child.on("error", reject);
        child.on("close", (code) => resolve({ stdout, stderr, code }));
      });
      if (!deadline) return out;
      while (group(0)) {
        if (Date.now() > deadline) group("SIGKILL");
        await sleep(20);
      }
      throw new Error("Stopped");
    } finally {
      clearTimeout(kill);
      signal?.removeEventListener("abort", stop);
      await rm(join(dir, "tool"), { force: true });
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
    description: "Look at the front app, any dialog on top of the screen and the menu bar without sending input.",
    parameters: Type.Object({}),
    async execute(_, __, signal) {
      await rm(shot, { force: true });
      return result((await call(["look"], signal)).stdout, signal);
    },
  });
  pi.registerTool({
    name: "act", label: "Act", executionMode: "sequential",
    description: 'Act and see the result. Use click "words on screen" (when several places say them: click the second "words", counted from the top, then left to right; also first, 4th, last), double click, type "text", select "words" (or select from "words" to "words", select the second paragraph), copy, cut, paste, press cmd+f, scroll down/up (also with an amount: a little, half a page, two pages, a lot; or to the top/bottom), window positions (left half, top right quarter, first third, center, maximize, next display, restore…), open APP or URL (with a path or query, in full: https://site.com/path?q=1). Join with then.',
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
