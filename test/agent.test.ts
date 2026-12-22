import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";

// No pi installation, files, sips or subprocesses. Stub the imports before loading the private extension.
test("only screen and act, one at a time, with a hard limit on act", async () => {
  const stubs = new Map([
    ["typebox", "export const Type = { Object: x => x, String: x => x }"],
    ["node:fs/promises", 'export async function rm() {} export async function readFile() { return Buffer.from("fake") }'],
    ["node:child_process", `export const calls = [];
      export function execFile(cmd, args, opts, cb) {
        calls.push([cmd, ...args]);
        cb(null, {stdout: 'done\\nshot test.jpg 1920x1080'});
      }`],
  ]);
  const hooks = registerHooks({
    resolve(specifier, context, next) {
      const source = stubs.get(specifier);
      return source ? { url: `data:text/javascript,${encodeURIComponent(source)}`, shortCircuit: true } : next(specifier, context);
    },
  });
  try {
    const { calls } = await import("node:child_process");
    const tools = new Map();
    const extension = await import("../agent/extension.ts");
    extension.default({ registerTool(tool) { tools.set(tool.name, tool); } });
    assert.deepEqual([...tools.keys()], ["screen", "act"]);
    for (const tool of tools.values()) assert.equal(tool.executionMode, "sequential");
    const result = await tools.get("screen").execute();
    assert.equal(result.content[0].text, "done");
    assert.equal(result.content[1].data, Buffer.from("fake").toString("base64"));
    assert.deepEqual(calls[0].slice(2), ["agent-tool", "look"]);
    assert.deepEqual(calls[1].slice(0, 3), ["/usr/bin/sips", "--resampleWidth", "1400"]);
    const act = () => tools.get("act").execute("id", { request: "test" });
    for (let i = 0; i < 20; i++) await act();
    assert.deepEqual(calls.at(-2).slice(2), ["agent-tool", "act", "test"]);
    await assert.rejects(act, /20 actions/);
    assert.equal(calls.length, 42);
  } finally {
    hooks.deregister();
  }
});
