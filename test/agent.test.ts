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
    }
    export function spawn(cmd, args) {
      calls.push([cmd, ...args]);
      const answer = globalThis.respond?.(cmd, args) ?? {stdout: 'done\\nshot test.jpg 1920x1080'};
      const stream = (text) => ({ setEncoding() { return this }, on(_, take) { if (text) take(text); return this } });
      return { pid: 0, stdout: stream(answer.stdout), stderr: stream(answer.stderr),
               on(name, take) { if (name === 'close') queueMicrotask(() => take(answer.code ?? 0)); return this } };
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

async function load() {
  const tools = new Map();
  const extension = await import("../agent/extension.ts");
  extension.default({ registerTool(tool) { tools.set(tool.name, tool); } } as any);
  calls.length = 0;
  files.clear();
  (globalThis as any).respond = (cmd: string) => { if (cmd !== "/usr/bin/sips") files.set("/run/screen.jpg", "fake"); };
  return tools;
}

test("only screen and act, one at a time, with a hard limit on act", async () => {
  const tools = await load();
  assert.deepEqual([...tools.keys()], ["screen", "act"]);
  for (const tool of tools.values()) assert.equal(tool.executionMode, "sequential");
  const result = await tools.get("screen").execute();
  assert.equal(result.content[0].text, "done");
  assert.equal(result.content[1].data, Buffer.from("fake").toString("base64"));
  assert.deepEqual(calls[0].slice(2), ["agent-tool", "look"]);
  assert.deepEqual(calls[1].slice(0, 3), ["/usr/bin/sips", "-Z", "1280"]);
  const act = () => tools.get("act").execute("id", { request: "test" });
  for (let i = 0; i < 20; i++) await act();
  assert.deepEqual(calls.at(-3).slice(2), ["agent-tool", "act", "test"]);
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
    files.set("/run/pending.json", JSON.stringify(pending));
    return { code: 4, stdout: "step 1 click \"To\" ok\n" };
  };
  const asked: string[][] = [];
  for (const yes of [true, false]) {
    calls.length = 0;
    const ctx = { ui: { confirm: async (title: string, message: string) => { asked.push([title, message]); return yes; } } };
    const result = await tools.get("act").execute("id", { request: 'click To then click "Send"' }, undefined, undefined, ctx);
    const runs = calls.filter((call: string[]) => call[0] !== "/usr/bin/sips").map((call: string[]) => call.slice(3));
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
  const result = await tools.get("act").execute("id", { request: "type hello" });
  assert.match(result.content[0].text, /Not done: the user gave a correction/);
  assert.equal(calls.filter((call: string[]) => call[0] !== "/usr/bin/sips").length, 0);
  setTimeout(() => files.delete("/run/hold"), 150);
  files.set("/run/hold", "");
  await tools.get("act").execute("id", { request: "type hello" });
  assert.deepEqual(calls.at(-3).slice(3), ["act", "type hello"]);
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
    if (args[2] === "look") return { stdout: "Notes\nshot /run/screen.jpg 2880x1800\ndisplay -1440,0,1440,900\n" };
    return args[2] === "draw" ? { stdout: "Drew a circle on “Save”.\n" } : undefined;
  };
  const seen = await tools.get("screen").execute();
  assert.equal(seen.content[0].text, "Notes");
  const marks = [{ shape: "circle", text: "Save" }, { shape: "arrow", x: 700, y: 400 }];
  const result = await tools.get("draw").execute("id", { marks });
  assert.equal(result.content[0].text, "Drew a circle on “Save”.");
  assert.deepEqual(calls.at(-1).slice(2), ["agent-tool", "draw", JSON.stringify({ marks, image: [1280, 800], display: [-1440, 0, 1440, 900] })]);
  (globalThis as any).respond = () => ({ code: 1, stdout: "Not drawn: “Nope” is not on the screen.\nNothing was drawn.\n" });
  await assert.rejects(tools.get("draw").execute("id", { marks: [{ shape: "box", text: "Nope" }] }), /not on the screen/);
});

// The model picks one of several from the places the tool lists, so they reach it whole, with what else went wrong.
test("a failed step says why, with the places to choose from", async () => {
  const tools = await load();
  (globalThis as any).respond = (cmd: string) => cmd === "/usr/bin/sips" ? undefined
    : { code: 7, stdout: "step 1 click \"M6\" STOPPED: 2 places\n  1. \"M6\" at 1,2 3x4\nshot /run/screen.jpg 9x9\n", stderr: "no picture: gone\n" };
  await assert.rejects(tools.get("act").execute("id", { request: 'click "M6"' }, undefined, undefined, {}), (error: Error) => {
    assert.equal(error.message, "step 1 click \"M6\" STOPPED: 2 places\n  1. \"M6\" at 1,2 3x4\nno picture: gone");
    return true;
  });
});
