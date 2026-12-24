import assert from "node:assert/strict";
import { mkdtempSync, existsSync, readFileSync, statSync, writeFileSync } from "node:fs";
import { registerHooks } from "node:module";
import { tmpdir } from "node:os";
import { join } from "node:path";
import test from "node:test";

// Real processes, standing in for Ruby and the Mac tool under it: a stop must reach the one that types.
registerHooks({
  resolve(specifier, context, next) {
    return specifier === "typebox"
      ? { url: `data:text/javascript,${encodeURIComponent("const same = x => x; export const Type = { Object: same, String: same }")}`, shortCircuit: true }
      : next(specifier, context);
  },
});
const dir = mkdtempSync(join(tmpdir(), "wrangle-stop-"));
const typed = join(dir, "typed"), released = join(dir, "released"), stubborn = join(dir, "stubborn");
// The "Mac tool" types a character every 20 ms and lets go of its keys on TERM, unless it is stubborn.
writeFileSync(join(dir, "mac.sh"), `
trap '[ -e "${stubborn}" ] || { sleep 0.2; echo yes > "${released}"; exit 143; }' TERM
while :; do printf x >> "${typed}"; sleep 0.02; done
`);
// Ruby waits for it, as agent-tool does with Open3.
writeFileSync(join(dir, "tool.sh"), `echo $$ > "${dir}/tool"\n/bin/bash "${dir}/mac.sh" >/dev/null 2>&1 &\nwait\n`);
Object.assign(process.env, { WRANGLE_AGENT_DIR: dir, WRANGLE_AGENT_SHOT: join(dir, "shot.jpg"), WRANGLE_AGENT_RUBY: "/bin/bash",
  WRANGLE_AGENT_SCRIPT: join(dir, "tool.sh") });
const tools = new Map<string, any>();
(await import("../agent/extension.ts")).default({ registerTool(tool: any) { tools.set(tool.name, tool); } } as any);
const pause = (ms: number) => new Promise((done) => setTimeout(done, ms));

async function stopWhileTyping() {
  writeFileSync(typed, "");
  const abort = new AbortController();
  const running = tools.get("act").execute("id", { request: "type a lot" }, abort.signal);
  const ended = assert.rejects(running, /Stopped/);
  while (statSync(typed).size < 5) await pause(10);
  const from = Date.now();
  abort.abort();
  await ended;
  const took = Date.now() - from;
  const size = statSync(typed).size;
  await pause(200);
  assert.equal(statSync(typed).size, size, "typing went on after the stop was reported");
  assert.equal(existsSync(join(dir, "tool")), false);
  return took;
}

test("a stop ends the Mac tool under Ruby and is over only once it has let go", async () => {
  const took = await stopWhileTyping();
  assert.equal(readFileSync(released, "utf8"), "yes\n");
  assert.ok(took < 1400, `took ${took} ms`);
});

test("a tool that ignores TERM is killed", async () => {
  writeFileSync(stubborn, "");
  const took = await stopWhileTyping();
  assert.ok(took >= 1400 && took < 4000, `took ${took} ms`);
});

test("nothing starts after a stop", async () => {
  const size = statSync(typed).size;
  await assert.rejects(tools.get("act").execute("id", { request: "type" }, AbortSignal.abort()), /Stopped/);
  assert.equal(statSync(typed).size, size);
});
