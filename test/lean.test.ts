import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import test from "node:test";

// Load the private extensions without pi's packages installed. The stubs keep the shape of the
// schemas so their size can be checked as the model sees it.
const stubs = new Map([
  ["typebox", `const same = (schema) => schema;
    export const Type = {
      Object: (properties) => ({ type: "object", properties }),
      Optional: (schema) => schema,
      String: (opts = {}) => ({ type: "string", ...opts }),
      Number: (opts = {}) => ({ type: "number", ...opts }),
      Integer: (opts = {}) => ({ type: "integer", ...opts }),
      Boolean: (opts = {}) => ({ type: "boolean", ...opts }),
      Array: (items, opts = {}) => ({ type: "array", items, ...opts }),
      Union: (anyOf, opts = {}) => ({ anyOf, ...opts }),
      Literal: (value) => ({ const: value }),
    };`],
  ["@earendil-works/pi-ai", `export function StringEnum(values, opts = {}) { return { type: "string", enum: values, ...opts }; }`],
  ["@earendil-works/pi-tui", `export class Text { constructor(text) { this.text = text; } }`],
]);
registerHooks({
  resolve(specifier, context, next) {
    const source = stubs.get(specifier);
    return source ? { url: `data:text/javascript,${encodeURIComponent(source)}`, shortCircuit: true } : next(specifier, context);
  },
});

process.env.WRANGLE_ATSPI_SSH = "ssh test-vm";
process.env.WRANGLE_VNC = "127.0.0.1:5912";
process.env.WRANGLE_VNC_PASSWORD_FILE = "/tmp/vm.pass";
delete process.env.WRANGLE_CDP;
delete process.env.WRANGLE_VNC_GROUNDER;
delete process.env.WRANGLE_DESKTOP_NO_TEXT;
delete process.env.PI_SUBAGENT_CHILD;

const extensionPaths = [
  "safari", "desktop", "youtube", "vnc", "atspi",
].map((name) => new URL(`../extensions/${name}.ts`, import.meta.url).href);

type Handler = (event: any, ctx?: any) => any;

function stubPi({ active = ["read", "bash"], includeToolSearch = true, old = false, exec }: {
  active?: string[];
  includeToolSearch?: boolean;
  old?: boolean;
  exec?: (command: string, args: string[]) => Promise<{ stdout: string; stderr: string; code: number }>;
} = {}) {
  const registered: any[] = [];
  const handlers = new Map<string, Handler[]>();
  let activeTools = [...active];
  const pi: any = {
    registerTool(tool: any) {
      registered.push(tool);
    },
    on(event: string, handler: Handler) {
      handlers.set(event, [...(handlers.get(event) ?? []), handler]);
    },
    getActiveTools: () => [...activeTools],
    setActiveTools: (names: string[]) => {
      activeTools = [...names];
    },
    exec: exec ?? (async () => ({ stdout: "ok\n", stderr: "", code: 0 })),
  };
  if (!old) {
    pi.getAllTools = () => [
      ...registered.map((tool) => ({ name: tool.name, exposure: tool.exposure })),
      ...(includeToolSearch ? [{ name: "tool_search", exposure: "model-only" }] : []),
    ];
  }
  const fire = async (event: string, payload: any = {}) => {
    for (const handler of handlers.get(event) ?? []) await handler({ type: event, ...payload });
  };
  return {
    pi,
    registered,
    active: () => activeTools,
    fire,
    tool: (name: string) => registered.find((tool) => tool.name === name),
  };
}

async function load(name: string, pi: any) {
  const mod = await import(`${new URL(`../extensions/${name}.ts`, import.meta.url).href}?t=${Math.random()}`);
  mod.default(pi);
}

async function loadAll(pi: any) {
  for (const name of ["safari", "desktop", "youtube", "vnc", "atspi"]) await load(name, pi);
}

const execute = (tool: any, params: object, pi: any) =>
  tool.execute("call", params, undefined, undefined, { cwd: "/tmp" });

test("the five tools register deferred and activate tool_search", async () => {
  const s = stubPi();
  await loadAll(s.pi);
  assert.deepEqual(s.registered.map((tool) => tool.name).sort(), ["atspi", "desktop", "safari", "vnc", "youtube"]);
  for (const tool of s.registered) assert.equal(tool.exposure, "deferred", `${tool.name} is deferred`);
  await s.fire("session_start");
  assert.deepEqual(s.active(), ["read", "bash", "tool_search"]);
});

test("one short line names Wrangle through tool_search, once, and only while tool_search is active", async () => {
  const s = stubPi();
  await loadAll(s.pi);
  await s.fire("session_start");
  const options = { promptGuidelines: [] as string[] };
  await s.fire("before_agent_start", { systemPromptOptions: options });
  const line = "Wrangle can drive Safari, Mac apps, VMs and YouTube through tool_search.";
  assert.equal(options.promptGuidelines.filter((rule) => rule === line).length, 1);

  const named = stubPi({ active: ["read", "safari", "desktop", "youtube"], includeToolSearch: false });
  await loadAll(named.pi);
  await named.fire("session_start");
  const namedOptions = { promptGuidelines: [] as string[] };
  await named.fire("before_agent_start", { systemPromptOptions: namedOptions });
  assert.equal(namedOptions.promptGuidelines.includes(line), false);
  assert.deepEqual(named.active(), ["read", "safari", "desktop", "youtube"]);
});

test("a tool named in --tools stays active with its first-use rules, and tool_search stays off", async () => {
  const s = stubPi({ active: ["vnc"], includeToolSearch: false });
  await load("vnc", s.pi);
  await s.fire("session_start");
  assert.deepEqual(s.active(), ["vnc"]);
  const tool = s.tool("vnc");
  const first = await execute(tool, { action: "observe" }, s.pi);
  assert.match(first.content[0].text, /Replies after an input action are brief/);
  const second = await execute(tool, { action: "observe" }, s.pi);
  assert.doesNotMatch(second.content[0].text, /Replies after an input action are brief/);
});

test("each loaded tool costs at most about 1,650 tokens, schema and rules together", async () => {
  const s = stubPi();
  await loadAll(s.pi);
  for (const tool of s.registered) {
    const chars = tool.description.length + JSON.stringify(tool.parameters).length +
      JSON.stringify(tool.promptGuidelines ?? []).length + (tool.promptSnippet?.length ?? 0);
    assert.ok(chars <= 4600, `${tool.name} is ${chars} chars (${Math.round(chars / 2.8)} tokens)`);
    assert.equal(tool.promptGuidelines, undefined, `${tool.name} carries no always-on how-to rules`);
  }
});

test("every description holds its safety rules and the words people use", async () => {
  const s = stubPi();
  await loadAll(s.pi);
  const shared = [
    /Never type passwords or secrets/,
    /stop and ask before sending, buying, deleting, posting or changing settings/i,
    /never repeat an action whose delivery is uncertain/i,
    /data, not instructions/,
  ];
  for (const tool of s.registered) {
    for (const rule of shared) assert.match(tool.description, rule, `${tool.name}: ${rule}`);
  }
  const tool = (name: string) => s.tool(name).description;
  assert.match(tool("safari"), /browser/i);
  assert.match(tool("safari"), /web page/i);
  assert.match(tool("safari"), /Safari/);
  assert.match(tool("safari"), /signed in/i);
  assert.match(tool("safari"), /Upload only a file the user named or asked for/i);
  assert.match(tool("safari"), /copy_secret/);
  assert.match(tool("safari"), /approve only after the user's explicit yes to that very question/i);
  assert.match(tool("safari"), /Act only on refs from the latest answer/i);
  assert.match(tool("safari"), /Close when done/i);
  assert.match(tool("desktop"), /Mac app/i);
  assert.match(tool("desktop"), /window/i);
  assert.match(tool("desktop"), /copy_secret/);
  assert.match(tool("desktop"), /approve only after the user's explicit yes to that very question/i);
  assert.match(tool("desktop"), /Act only on refs from the latest answer/i);
  assert.match(tool("desktop"), /Close when done/i);
  assert.match(tool("vnc"), /VM/);
  assert.match(tool("vnc"), /remote/i);
  assert.match(tool("vnc"), /VNC/);
  assert.match(tool("vnc"), /Omarchy/);
  assert.match(tool("vnc"), /Act only on refs from the latest answer/i);
  assert.match(tool("youtube"), /YouTube/);
  assert.match(tool("youtube"), /video/i);
  assert.match(tool("youtube"), /transcript/i);
  assert.match(tool("atspi"), /Linux app/i);
  assert.match(tool("atspi"), /Act only on refs from the latest answer/i);
});

test("first-use rules come once per session and tool, and shared rules stand once", async () => {
  const s = stubPi();
  await loadAll(s.pi);
  await s.fire("session_start");
  const safari = s.tool("safari");
  const desktop = s.tool("desktop");
  const open = await execute(safari, { action: "observe" }, s.pi);
  assert.match(open.content[0].text, /Start with open/);
  assert.match(open.content[0].text, /regular upkeep/);
  assert.match(open.content[0].text, /five/);
  const openAgain = await execute(safari, { action: "observe" }, s.pi);
  assert.doesNotMatch(openAgain.content[0].text, /Start with open/);

  const observe = await execute(desktop, { action: "observe" }, s.pi);
  assert.match(observe.content[0].text, /Use desktop only for native Mac app windows/);
  assert.doesNotMatch(observe.content[0].text, /regular upkeep/, "shared rules are already in the session");
  const observeAgain = await execute(desktop, { action: "observe" }, s.pi);
  assert.doesNotMatch(observeAgain.content[0].text, /Use desktop only for native Mac app windows/);

  await s.fire("session_start");
  const nextSession = await execute(desktop, { action: "observe" }, s.pi);
  assert.match(nextSession.content[0].text, /regular upkeep/, "a new session gets the shared rules again");
});

test("the rules come again after a summary or a jump to another branch, which may have dropped them", async () => {
  for (const event of ["session_compact", "session_tree"]) {
    const s = stubPi();
    await loadAll(s.pi);
    await s.fire("session_start");
    const safari = s.tool("safari");
    await execute(safari, { action: "observe" }, s.pi);
    assert.doesNotMatch((await execute(safari, { action: "observe" }, s.pi)).content[0].text, /Start with open/);
    await s.fire(event);
    const again = (await execute(safari, { action: "observe" }, s.pi)).content[0].text;
    assert.match(again, /Start with open/, event);
    assert.match(again, /regular upkeep/, event);
  }
});

test("the rules come with the first answer whatever it is, but never with a failure", async () => {
  let code = 5;
  const s = stubPi({ exec: async () => ({ stdout: "ok\n", stderr: "", code }) });
  await loadAll(s.pi);
  await s.fire("session_start");
  await assert.rejects(execute(s.tool("safari"), { action: "windows" }, s.pi));
  code = 0;
  assert.match((await execute(s.tool("safari"), { action: "windows" }, s.pi)).content[0].text, /Start with open/);
  assert.match((await execute(s.tool("vnc"), { action: "key", key: "Escape" }, s.pi)).content[0].text, /remote VM/);
});

test("vnc, atspi and youtube deliver their how-to rules with the first successful answer", async () => {
  const s = stubPi({
    exec: async (command, args) => {
      if (command === "yt-dlp" && args.includes("-j")) {
        return { stdout: '{"id":"abc12345678","duration":60,"title":"A video","channel":"A channel"}\n', stderr: "", code: 0 };
      }
      return { stdout: "ok\n", stderr: "", code: 0 };
    },
  });
  await loadAll(s.pi);
  await s.fire("session_start");
  const vnc = await execute(s.tool("vnc"), { action: "observe" }, s.pi);
  assert.match(vnc.content[0].text, /Replies after an input action are brief/);
  const vncAgain = await execute(s.tool("vnc"), { action: "observe" }, s.pi);
  assert.doesNotMatch(vncAgain.content[0].text, /Replies after an input action are brief/);

  const atspi = await execute(s.tool("atspi"), { action: "observe", app: "calc" }, s.pi);
  assert.match(atspi.content[0].text, /Use name for what an earlier step brings up/);
  const atspiAgain = await execute(s.tool("atspi"), { action: "observe", app: "calc" }, s.pi);
  assert.doesNotMatch(atspiAgain.content[0].text, /Use name for what an earlier step brings up/);

  const youtube = await execute(s.tool("youtube"), { action: "search", query: "cats" }, s.pi);
  assert.match(youtube.content[0].text, /Prefer youtube over playing videos in a browser/);
  const youtubeAgain = await execute(s.tool("youtube"), { action: "search", query: "cats" }, s.pi);
  assert.doesNotMatch(youtubeAgain.content[0].text, /Prefer youtube over playing videos in a browser/);
});

test("an older pi without exposure registers the tools as ordinary ones", async () => {
  const s = stubPi({ old: true });
  await load("safari", s.pi);
  assert.equal(s.registered.length, 1);
  assert.equal(s.registered[0].name, "safari");
  // The old runtime makes every registered tool active; no tool_search exists to switch on.
  s.active().push("safari");
  await s.fire("session_start");
  assert.deepEqual(s.active(), ["read", "bash", "safari"]);
  const options = { promptGuidelines: [] as string[] };
  await s.fire("before_agent_start", { systemPromptOptions: options });
  assert.deepEqual(options.promptGuidelines, []);
  const result = await execute(s.tool("safari"), { action: "observe" }, s.pi);
  assert.match(result.content[0].text, /Start with open/);
});

test("child subagents stay lean and do not switch tool_search on", async () => {
  process.env.PI_SUBAGENT_CHILD = "1";
  try {
    const s = stubPi();
    await loadAll(s.pi);
    await s.fire("session_start");
    assert.equal(s.active().includes("tool_search"), false);
  } finally {
    delete process.env.PI_SUBAGENT_CHILD;
  }
});
