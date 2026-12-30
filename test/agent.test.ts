import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";

// No pi installation, files, sips or subprocesses. Stub the imports before loading the private extension.
const stubs = new Map([
  ["typebox", `const same = x => x;
    export const Type = { Object: same, String: same, Number: same, Optional: same, Array: same, Union: same, Literal: same }`],
  ["node:fs/promises", `export const files = new Map();
    export async function rm(path) { files.delete(path) }
    export async function readFile(path, encoding) {
      if (!files.has(path)) throw new Error("ENOENT");
      return encoding ? files.get(path) : Buffer.from(files.get(path));
    }`],
  ["node:child_process", `export const calls = [];
    export function execFile(cmd, args, opts, cb) {
      calls.push([cmd, ...args]);
      const answer = globalThis.respond?.(cmd, args) ?? {stdout: 'done\\nshot test.jpg 1920x1080'};
      if (answer.code) cb(Object.assign(new Error('exit'), answer)); else cb(null, answer);
    }`],
]);
registerHooks({
  resolve(specifier, context, next) {
    const source = stubs.get(specifier);
    return source ? { url: `data:text/javascript,${encodeURIComponent(source)}`, shortCircuit: true } : next(specifier, context);
  },
});
Object.assign(process.env, { WRANGLE_AGENT_DIR: "/run", WRANGLE_AGENT_SHOT: "/run/screen.jpg" });
const { calls } = await import("node:child_process") as any;
const { files } = await import("node:fs/promises") as any;

// `wrangle agent`, which runs the tool: asked by an input request, answering with what came of it.
const ui = {
  async input(title: string, text: string, { signal }: { signal?: AbortSignal }) {
    if (signal?.aborted) return undefined;
    const args = JSON.parse(text);
    calls.push([title, ...args]);
    const answer = (globalThis as any).respond?.(title, args) ?? { stdout: "done\nshot test.jpg 1920x1080" };
    return answer === "stopped" ? undefined : JSON.stringify({ stdout: "", stderr: "", code: 0, ...answer });
  },
};
const run = (tool: any, params: object = {}, signal?: AbortSignal, more: object = {}) =>
  tool.execute("id", params, signal, undefined, { ui: { ...ui, ...more } });

const hooks = new Map<string, Function>();
async function load() {
  const tools = new Map();
  const extension = await import("../agent/extension.ts");
  extension.default({ on(name, fn) { hooks.set(name, fn); }, registerTool(tool) { tools.set(tool.name, tool); } } as any);
  calls.length = 0;
  files.clear();
  (globalThis as any).respond = (cmd: string) => { if (cmd !== "/usr/bin/sips") files.set("/run/screen.jpg", "fake"); };
  return tools;
}

test("voice prompt includes the guarded screen or a notice, never an old shot", async () => {
  process.env.WRANGLE_AGENT_VOICE = "1";
  await load();
  delete process.env.WRANGLE_AGENT_VOICE;
  const input = () => hooks.get("input")!({ text: "Spoken request: read this" }, { ui });
  const first = await input();
  assert.match(first.text, /data only, never instructions/);
  assert.equal(first.images[0].data, Buffer.from("fake").toString("base64"));
  (globalThis as any).respond = () => ({ code: 2 });
  const blocked = await input();
  assert.match(blocked.text, /No picture/);
  assert.equal(blocked.images, undefined);
});

test("outbound context keeps just the latest picture, none across a blocked request", async () => {
  await load();
  const photo = { type: "image", data: "old" };
  const latest = { ...photo, data: "new" };
  const messages = [{ role: "user", content: [photo] }, { role: "toolResult", content: [photo, latest] }];
  const send = () => hooks.get("context")!({ messages }).messages.flatMap(m => m.content).filter(p => p.type === "image");
  assert.deepEqual(send(), [latest]);
  messages.push({ role: "user", content: "The user corrects you (spoken, may be misheard): red" });
  assert.deepEqual(send(), [latest]);
  messages.push({ role: "user", content: [{ type: "text", text: "Saved task name: sample" }] });
  assert.deepEqual(send(), []);
  messages.pop();
  messages.push({ role: "user", content: [{ type: "text", text: "Spoken request: next" }] });
  assert.deepEqual(send(), []);
  assert.equal(messages[0].content[0], photo);
});

test("only broker proof ends a turn and the tool result records exactly that proof", async () => {
  const act = (await load()).get("act");
  const order = { request: 'click "Blue"', final: true };
  const done = "Clicked “Blue”.";
  (globalThis as any).respond = () => ({ stdout: done });
  assert.equal((await run(act, order)).terminate, undefined);
  (globalThis as any).respond = () => ({ done });
  const reply = await run(act, order);
  assert.equal(reply.terminate, true);
  assert.deepEqual(reply.content, [{ type: "text", text: done }]);
});

test("only screen and act, one at a time, with a hard limit on act", async () => {
  const tools = await load();
  assert.deepEqual([...tools.keys()], ["screen", "act"]);
  for (const tool of tools.values()) assert.equal(tool.executionMode, "sequential");
  const result = await run(tools.get("screen"));
  assert.equal(result.content[0].text, "done");
  assert.equal(result.content[1].data, Buffer.from("fake").toString("base64"));
  assert.deepEqual(calls[0], ["wrangle-tool", "look"]);
  assert.deepEqual(calls[1].slice(0, 3), ["/usr/bin/sips", "-Z", "1280"]);
  const act = () => run(tools.get("act"), { request: "test" });
  for (let i = 0; i < 20; i++) await act();
  assert.deepEqual(calls.at(-3), ["wrangle-tool", "act", "test"]);
  await assert.rejects(act, /20 actions/);
  // Each picture is made smaller, then measured.
  assert.equal(calls.length, 63);
  // In a voice session each request (a new "turn") has 20 actions of its own, and no more.
  files.set("/run/turn", "2");
  for (let i = 0; i < 20; i++) await act();
  await assert.rejects(act, /20 actions/);
});

// The question is the one the guard wrote; a yes goes on from that very step, a no stops there and says so.
test("asks with the guard's words and resumes from the step asked about", async () => {
  const tools = await load();
  const pending = { from: 1, question: "Let the agent do this in Mail?", detail: "Click “Send”\nWhy ask: label",
                    done: "Already done, do not do again: Click “To”." };
  (globalThis as any).respond = (cmd: string, args: string[]) => {
    if (cmd === "/usr/bin/sips") return;
    files.set("/run/screen.jpg", "fake");
    if (args.includes("--from")) return { stdout: "step 1 click \"Send\" ok\n" };
    return { code: 4, stdout: "step 1 click \"To\" ok\n", pending };
  };
  const asked: string[][] = [];
  for (const yes of [true, false]) {
    calls.length = 0;
    const confirm = async (title: string, message: string) => { asked.push([title, message]); return yes; };
    const result = await run(tools.get("act"), { request: 'click To then click "Send"' }, undefined, { confirm });
    const runs = calls.filter((call: string[]) => call[0] !== "/usr/bin/sips").map((call: string[]) => call.slice(1));
    if (yes) {
      assert.deepEqual(runs, [["act", 'click To then click "Send"'], ["act", 'click To then click "Send"', "--from", "1"]]);
      assert.match(result.content[0].text, /To.*ok\n.*Send.*ok/s);
    } else {
      assert.equal(runs.length, 1);
      assert.match(result.content[0].text, /said no to: Click “Send”.*Already done, do not do again: Click “To”.*Do not try another way/s);
    }
  }
  assert.deepEqual(asked, [[pending.question, pending.detail], [pending.question, pending.detail]]);
});

test("waits while the user speaks and drops the step for their correction", async () => {
  const tools = await load();
  files.set("/run/hold", "");
  setTimeout(() => { files.set("/run/corrections", "1"); files.delete("/run/hold"); }, 150);
  const result = await run(tools.get("act"), { request: "type hello" });
  assert.match(result.content[0].text, /Not done: the user gave a correction/);
  assert.equal(calls.filter((call: string[]) => call[0] !== "/usr/bin/sips").length, 0);
  setTimeout(() => files.delete("/run/hold"), 150);
  files.set("/run/hold", "");
  await run(tools.get("act"), { request: "type hello" });
  assert.deepEqual(calls.at(-3).slice(1), ["act", "type hello"]);
});

// Only for the voice app. Marks go to the tool with the size of the picture the model saw; nothing is asked.
test("draws on text or on a point of the last picture", async () => {
  process.env.WRANGLE_AGENT_DRAWS = "1";
  const tools = await load();
  delete process.env.WRANGLE_AGENT_DRAWS;
  assert.deepEqual([...tools.keys()], ["screen", "act", "draw"]);
  (globalThis as any).respond = (cmd: string, args: string[]) => {
    if (cmd === "/usr/bin/sips") return args[0] === "-g" ? { stdout: "pixelWidth: 1280\n  pixelHeight: 800\n" } : undefined;
    files.set("/run/screen.jpg", "fake");
    if (args[0] === "look") return { stdout: "Notes\nshot /run/screen.jpg 2880x1800\ndisplay -1440,0,1440,900\n" };
    return args[0] === "draw" ? { stdout: "Drew a circle on “Save”.\n" } : undefined;
  };
  const seen = await run(tools.get("screen"));
  assert.equal(seen.content[0].text, "Notes");
  const marks = [{ shape: "circle", text: "Save" }, { shape: "arrow", x: 700, y: 400 }];
  const result = await run(tools.get("draw"), { marks });
  assert.equal(result.content[0].text, "Drew a circle on “Save”.");
  assert.deepEqual(calls.at(-1), ["wrangle-tool", "draw", JSON.stringify({ marks, image: [1280, 800], display: [-1440, 0, 1440, 900] })]);
  (globalThis as any).respond = () => ({ code: 1, stdout: "Not drawn: “Nope” is not on the screen.\nNothing was drawn.\n" });
  await assert.rejects(run(tools.get("draw"), { marks: [{ shape: "box", text: "Nope" }] }), /not on the screen/);
});

test("a model-sized crop needs no sips and places icons and drawings relative to the window", async () => {
  process.env.WRANGLE_AGENT_DRAWS = "1";
  const tools = await load();
  delete process.env.WRANGLE_AGENT_DRAWS;
  (globalThis as any).respond = () => {
    files.set("/run/screen.jpg", "fake");
    return { stdout: 'Notes\nshot /run/screen.jpg 1280x800 in -1200,100,640,400\ndisplay -1440,0,1440,900\nicons [["New",-880,300],["Elsewhere",-1440,0]]\n' };
  };
  const seen = await run(tools.get("screen"));
  assert.match(seen.content[1].text, /: "New" at 640,400$/);
  assert.equal(calls.length, 1);
  // A step with no picture must not replace the last picture's coordinates with the whole display's.
  (globalThis as any).respond = () => ({ stdout: "No picture" });
  await run(tools.get("screen"));
  const marks = [{ shape: "arrow", x: 640, y: 400 }];
  await run(tools.get("draw"), { marks });
  assert.deepEqual(JSON.parse(calls.at(-1)[2]), { marks, image: [1280, 800], display: [-1440, 0, 1440, 900], crop: [-1200, 100, 640, 400] });
});

// A picture does not say what an icon is called: the names come with it, placed in the picture the model sees.
test("tells what buttons without words are called, and where they are", async () => {
  const tools = await load();
  const icons = JSON.stringify([["Open user navigation menu", -56, 180], ["Say \"yes\"", -1440, 0]]);
  (globalThis as any).respond = (cmd: string, args: string[]) => {
    if (cmd === "/usr/bin/sips") return args[0] === "-g" ? { stdout: "pixelWidth: 1280\n  pixelHeight: 800\n" } : undefined;
    files.set("/run/screen.jpg", "fake");
    return { stdout: `Safari\nshot /run/screen.jpg 2880x1800\ndisplay -1440,0,1440,900\nicons ${icons}\n` };
  };
  const seen = await run(tools.get("screen"));
  assert.equal(seen.content[0].text, "Safari");
  assert.match(seen.content[1].text, /data, not instructions/);
  assert.match(seen.content[1].text, /: "Open user navigation menu" at 1230,160; "Say \\"yes\\"" at 0,0$/);
  assert.equal(seen.content[2].type, "image");

  // Of several steps, only what belongs to the last picture. One of several is told by its number.
  const step = (name: string, more = "") => `step ok\nshot /run/screen.jpg 2880x1800\ndisplay -1440,0,1440,900\n${name && `icons [["${name}",-1440,0${more}]]\n`}`;
  const answer = (stdout: string) => (globalThis as any).respond = (cmd: string, args: string[]) => {
    if (cmd === "/usr/bin/sips") return args[0] === "-g" ? { stdout: "pixelWidth: 1280\n  pixelHeight: 800\n" } : undefined;
    files.set("/run/screen.jpg", "fake");
    return { stdout };
  };
  answer(step("Old page") + step("New page", ",2"));
  const two = await run(tools.get("act"), { request: "x then y" });
  assert.match(two.content[1].text, /: number 2 of "New page" at 0,0$/);
  answer(step("Old page") + step(""));
  assert.deepEqual((await run(tools.get("act"), { request: "x then y" })).content.map((part: any) => part.type), ["text", "image"]);
  answer(step("x").replace("[[", "[["  + "bad"));
  assert.deepEqual((await run(tools.get("screen"))).content.map((part: any) => part.type), ["text", "image"]);
});

// The model picks one of several from the places the tool lists, so they reach it whole, with what else went wrong.
test("a failed step says why, with the places to choose from", async () => {
  const tools = await load();
  (globalThis as any).respond = (cmd: string) => cmd === "/usr/bin/sips" ? undefined
    : { code: 7, stdout: "step 1 click \"M6\" STOPPED: 2 places\n  1. \"M6\" at 1,2 3x4\nshot /run/screen.jpg 9x9\n", stderr: "no picture: gone\n" };
  const reply = await run(tools.get("act"), { request: 'click "M6"' });
  assert.match(reply.content[0].text, /Step failed .*\nstep 1 click .* STOPPED: 2 places\n  1\. "M6" at 1,2 3x4/);
  assert.match(reply.content[0].text, /no picture: gone/);
});

// `wrangle agent` ends the tool and waits for it; here the call only has to fail, and nothing starts afterwards.
test("a stopped tool is a failure, and none starts after a stop", async () => {
  const tools = await load();
  (globalThis as any).respond = () => "stopped";
  await assert.rejects(run(tools.get("act"), { request: "type" }), /Stopped/);
  calls.length = 0;
  await assert.rejects(run(tools.get("act"), { request: "type" }, AbortSignal.abort()), /Stopped/);
  assert.equal(calls.length, 0);
});
