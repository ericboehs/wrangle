import assert from "node:assert/strict";
import test from "node:test";
import {
  createSessionStarter,
  escalationConfigured,
  groundPointFromOutput,
  grounderConfigured,
  requireGrounder,
  sessionEnabled,
  sessionStartArguments,
  shotPathFromOutput,
  vncArguments,
  vncConfig,
  type VncConfig,
  typeSettle,
  vncGuidance,
} from "../extensions/lib/vnc.ts";

const config: VncConfig = { endpoint: "127.0.0.1:5912", passwordFile: "/tmp/vm.pass" };
const base = ["vnc", "--endpoint", "127.0.0.1:5912", "--password-file", "/tmp/vm.pass"];

test("config comes from WRANGLE_VNC and WRANGLE_VNC_PASSWORD_FILE, trimmed", () => {
  assert.deepEqual(
    vncConfig({ WRANGLE_VNC: " 127.0.0.1:5912\n", WRANGLE_VNC_PASSWORD_FILE: " /tmp/vm.pass " }),
    config
  );
});

test("config reads optional WRANGLE_VNC_USERNAME, trimmed, and omits a blank one", () => {
  assert.deepEqual(
    vncConfig({
      WRANGLE_VNC: "192.168.64.62:5900",
      WRANGLE_VNC_PASSWORD_FILE: "/tmp/mac.pass",
      WRANGLE_VNC_USERNAME: " admin\n",
    }),
    { endpoint: "192.168.64.62:5900", passwordFile: "/tmp/mac.pass", username: "admin" }
  );
  assert.deepEqual(
    vncConfig({ WRANGLE_VNC: "127.0.0.1:5912", WRANGLE_VNC_PASSWORD_FILE: "/tmp/vm.pass", WRANGLE_VNC_USERNAME: "  " }),
    config
  );
});

test("missing endpoint or password file refuses with a clear message", () => {
  assert.throws(() => vncConfig({}), /WRANGLE_VNC.*WRANGLE_VNC_PASSWORD_FILE/);
  assert.throws(() => vncConfig({ WRANGLE_VNC: "127.0.0.1:5912" }), /WRANGLE_VNC_PASSWORD_FILE/);
  assert.throws(() => vncConfig({ WRANGLE_VNC_PASSWORD_FILE: "/tmp/vm.pass" }), /WRANGLE_VNC \(/);
  assert.throws(() => vncConfig({ WRANGLE_VNC: "   ", WRANGLE_VNC_PASSWORD_FILE: "/tmp/vm.pass" }), /WRANGLE_VNC \(/);
  assert.throws(() => vncConfig({ WRANGLE_VNC: "127.0.0.1:5912" }), /WRANGLE_VNC_USERNAME is optional/);
});

test("username is passed as --username after --password-file, and omitted when unset", () => {
  const mac: VncConfig = { endpoint: "192.168.64.62:5900", passwordFile: "/tmp/mac.pass", username: "admin" };
  assert.deepEqual(vncArguments({ action: "observe" }, mac, "/tmp/obs.png"), [
    "vnc", "--endpoint", "192.168.64.62:5900", "--password-file", "/tmp/mac.pass", "--username", "admin",
    "observe", "--shot", "/tmp/obs.png",
  ]);
  assert.deepEqual(vncArguments({ action: "key", key: "cmd+space" }, mac), [
    "vnc", "--endpoint", "192.168.64.62:5900", "--password-file", "/tmp/mac.pass", "--username", "admin",
    "key", "cmd+space",
  ]);
  assert.deepEqual(vncArguments({ action: "key", key: "super+return" }, config), [
    ...base, "key", "super+return",
  ]);
});

test("observe passes the endpoint, match, confidence and annotated shot", () => {
  assert.deepEqual(vncArguments({ action: "observe" }, config, "/tmp/obs.png"), [
    ...base, "observe", "--shot", "/tmp/obs.png",
  ]);
  assert.deepEqual(
    vncArguments({ action: "observe", match: "clock|Update", min_confidence: 0.5 }, config),
    [...base, "observe", "--match", "clock|Update", "--min-confidence", "0.5"]
  );
});

test("input actions pass match to --observe", () => {
  assert.deepEqual(vncArguments({ action: "click", ref: 7, match: "Rule|password" }, config, "/tmp/a.png"), [
    ...base, "click", "--ref", "7", "--shot", "/tmp/a.png", "--observe", "--match", "Rule|password",
  ]);
  assert.deepEqual(vncArguments({ action: "type", text: "abc", match: "egg" }, config, "/tmp/t.png"), [
    ...base, "type", "abc", "--shot", "/tmp/t.png", "--observe", "--match", "egg", "--settle", "0.59",
  ]);
  assert.deepEqual(vncArguments({ action: "key", key: "Escape", match: "Focus" }, config, "/tmp/k.png"), [
    ...base, "key", "Escape", "--shot", "/tmp/k.png", "--observe", "--match", "Focus",
  ]);
  assert.deepEqual(vncArguments({ action: "scroll", ref: 3, dy: 1, match: "Rule" }, config, "/tmp/s.png"), [
    ...base, "scroll", "--ref", "3", "--dy", "1", "--shot", "/tmp/s.png", "--observe", "--match", "Rule",
  ]);
  assert.deepEqual(vncArguments({ action: "drag", from_ref: 2, to_ref: 5, match: "Rule" }, config, "/tmp/d.png"), [
    ...base, "drag", "--from-ref", "2", "--to-ref", "5", "--shot", "/tmp/d.png", "--observe", "--match", "Rule",
  ]);
  assert.deepEqual(vncArguments({ action: "click", ref: 1 }, config, "/tmp/a.png"), [
    ...base, "click", "--ref", "1", "--shot", "/tmp/a.png", "--observe", "--brief",
  ]);
});

test("input actions pass --brief when no match is given, and an explicit match replaces it", () => {
  assert.deepEqual(vncArguments({ action: "click", ref: 1 }, config, "/tmp/a.png"), [
    ...base, "click", "--ref", "1", "--shot", "/tmp/a.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "type", text: "abc" }, config, "/tmp/t.png"), [
    ...base, "type", "abc", "--shot", "/tmp/t.png", "--observe", "--brief", "--settle", "0.59",
  ]);
  assert.deepEqual(vncArguments({ action: "key", key: "Escape" }, config, "/tmp/k.png"), [
    ...base, "key", "Escape", "--shot", "/tmp/k.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "scroll", x: 1, y: 2, dy: 1 }, config, "/tmp/s.png"), [
    ...base, "scroll", "1", "2", "--dy", "1", "--shot", "/tmp/s.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "drag", from_x: 1, from_y: 2, to_x: 3, to_y: 4 }, config, "/tmp/d.png"), [
    ...base, "drag", "1", "2", "3", "4", "--shot", "/tmp/d.png", "--observe", "--brief",
  ]);
  for (const params of [
    { action: "click", ref: 1 } as const,
    { action: "type", text: "abc" } as const,
    { action: "key", key: "Escape" } as const,
    { action: "scroll", x: 1, y: 2, dy: 1 } as const,
    { action: "drag", from_x: 1, from_y: 2, to_x: 3, to_y: 4 } as const,
  ]) {
    const args = vncArguments({ ...params, match: "Rule" }, config, "/tmp/x.png");
    assert.equal(args.includes("--brief"), false, "explicit match wins over --brief");
    assert.ok(args.includes("--match"));
  }
});

test("screenshot writes to the given path", () => {
  assert.deepEqual(vncArguments({ action: "screenshot" }, config, "/tmp/shot.png"), [
    ...base, "screenshot", "/tmp/shot.png",
  ]);
  assert.throws(() => vncArguments({ action: "screenshot" }, config), /output path/);
});

test("screenshot close-ups pass ref or region and scale", () => {
  assert.deepEqual(vncArguments({ action: "screenshot", ref: 7 }, config, "/tmp/s.png"), [
    ...base, "screenshot", "/tmp/s.png", "--ref", "7",
  ]);
  assert.deepEqual(vncArguments({ action: "screenshot", region: "10,20,300,80", scale: 3 }, config, "/tmp/s.png"), [
    ...base, "screenshot", "/tmp/s.png", "--region", "10,20,300,80", "--scale", "3",
  ]);
  assert.throws(() => vncArguments({ action: "screenshot", ref: 7, region: "1,2,3,4" }, config, "/tmp/s.png"), /not both/);
  assert.throws(() => vncArguments({ action: "screenshot", region: "1,2" }, config, "/tmp/s.png"), /X,Y,W,H/);
  assert.throws(() => vncArguments({ action: "screenshot", scale: 2 }, config, "/tmp/s.png"), /needs ref or region/);
});

test("guidance says to take a close-up instead of zooming", () => {
  const text = vncGuidance.join(" ");
  assert.match(text, /screenshot with ref .* or region/);
  assert.match(text, /Never zoom the page/);
});

test("click works by ref or x/y, with button, count and shot", () => {
  assert.deepEqual(
    vncArguments({ action: "click", ref: 7, button: "right", count: 2 }, config, "/tmp/after.png"),
    [...base, "click", "--ref", "7", "--button", "right", "--count", "2", "--shot", "/tmp/after.png", "--observe", "--brief"]
  );
  assert.deepEqual(vncArguments({ action: "click", x: 640, y: 360 }, config), [
    ...base, "click", "640", "360",
  ]);
  assert.throws(() => vncArguments({ action: "click", ref: 1, x: 2, y: 3 }, config), /not both/);
  assert.throws(() => vncArguments({ action: "click", x: 2 }, config), /y is required/);
  assert.throws(() => vncArguments({ action: "click", ref: 1, count: 0 }, config), /at least 1/);
});

test("type, key, scroll and drag build their arguments", () => {
  assert.deepEqual(vncArguments({ action: "type", text: "echo hi\\n" }, config, "/tmp/a.png"), [
    ...base, "type", "echo hi\\n", "--shot", "/tmp/a.png", "--observe", "--brief", "--settle", "0.77",
  ]);
  assert.throws(() => vncArguments({ action: "type", text: "" }, config), /text is required/);
  assert.deepEqual(vncArguments({ action: "key", key: "super+return" }, config), [
    ...base, "key", "super+return",
  ]);
  assert.deepEqual(vncArguments({ action: "scroll", ref: 3, dy: -2, dx: 1 }, config), [
    ...base, "scroll", "--ref", "3", "--dy", "-2", "--dx", "1",
  ]);
  assert.deepEqual(vncArguments({ action: "scroll", x: 10, y: 20, dy: 3 }, config), [
    ...base, "scroll", "10", "20", "--dy", "3",
  ]);
  assert.deepEqual(vncArguments({ action: "drag", from_ref: 2, to_ref: 5 }, config), [
    ...base, "drag", "--from-ref", "2", "--to-ref", "5",
  ]);
  assert.deepEqual(vncArguments({ action: "key", key: "Escape" }, config, "/tmp/k.png"), [
    ...base, "key", "Escape", "--shot", "/tmp/k.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "scroll", x: 10, y: 20, dy: 3 }, config, "/tmp/s.png"), [
    ...base, "scroll", "10", "20", "--dy", "3", "--shot", "/tmp/s.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "drag", from_x: 1, from_y: 2, to_x: 3, to_y: 4 }, config, "/tmp/d.png"), [
    ...base, "drag", "1", "2", "3", "4", "--shot", "/tmp/d.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "drag", from_x: 1, from_y: 2, to_x: 3, to_y: 4 }, config), [
    ...base, "drag", "1", "2", "3", "4",
  ]);
  assert.throws(() => vncArguments({ action: "drag", from_ref: 2 }, config), /to_ref is required/);
  assert.throws(
    () => vncArguments({ action: "drag", from_ref: 1, to_ref: 2, from_x: 1, from_y: 2, to_x: 3, to_y: 4 }, config),
    /not both/
  );
});

test("the shot path is read from both shot line formats", () => {
  assert.equal(shotPathFromOutput("screen 1920x1080  refs 1  state abc\nshot /tmp/obs.png"), "/tmp/obs.png");
  assert.equal(shotPathFromOutput("shot /tmp/shot.png 1920x1080"), "/tmp/shot.png");
  assert.equal(shotPathFromOutput("shot /tmp/a b.png 1920x1080"), "/tmp/a b.png");
  assert.equal(
    shotPathFromOutput("shot /tmp/a b.jpg 660x600  (close-up of region at 1320,280 330x300, 2.0x)"),
    "/tmp/a b.jpg"
  );
  assert.equal(shotPathFromOutput("no shot here"), null);
});

test("typing waits longer before its picture for longer text, capped at 3 s", () => {
  assert.equal(typeSettle(""), 0.5);
  assert.equal(typeSettle("echo agent-was-here; uname -sr").toFixed(2), "1.40");
  assert.equal(typeSettle("x".repeat(500)), 3);
});

test("ground passes the description and close-up path, and requires a description", () => {
  assert.deepEqual(
    vncArguments({ action: "ground", description: "the Calculator icon in the Dock" }, config, "/tmp/close.png"),
    [...base, "ground", "the Calculator icon in the Dock", "--shot", "/tmp/close.png"]
  );
  assert.deepEqual(vncArguments({ action: "ground", description: "the trash in the Dock" }, config), [
    ...base, "ground", "the trash in the Dock",
  ]);
  assert.throws(() => vncArguments({ action: "ground" }, config), /description is required/);
  assert.throws(() => vncArguments({ action: "ground", description: "   " }, config), /description is required/);
});

test("ground is configured only from WRANGLE_VNC_GROUNDER, and refusal says how to set it", () => {
  assert.equal(grounderConfigured({}), false);
  assert.equal(grounderConfigured({ WRANGLE_VNC_GROUNDER: "   " }), false);
  assert.equal(grounderConfigured({ WRANGLE_VNC_GROUNDER: " http://127.0.0.1:8090/v1 " }), true);
  assert.equal(requireGrounder({ WRANGLE_VNC_GROUNDER: " http://127.0.0.1:8090/v1 " }), "http://127.0.0.1:8090/v1");
  assert.throws(() => requireGrounder({}), /WRANGLE_VNC_GROUNDER is not set.*http:\/\/127\.0\.0\.1:8090\/v1.*vnc\/grounder\/README\.md/);
  // The model is never given the URL or key by the tool arguments.
  const args = vncArguments(
    { action: "ground", description: "the Wi-Fi icon" },
    config,
    "/tmp/c.png"
  );
  assert.equal(args.includes("http://127.0.0.1:8090/v1"), false);
  assert.equal(args.some((arg) => arg.includes("WRANGLE_VNC_GROUNDER")), false);
});

test("ground passes the escalate mode and rejects an unknown one", () => {
  assert.deepEqual(
    vncArguments({ action: "ground", description: "the Wi-Fi icon", escalate: "auto" }, config, "/tmp/c.png"),
    [...base, "ground", "the Wi-Fi icon", "--shot", "/tmp/c.png", "--escalate", "auto"]
  );
  assert.deepEqual(
    vncArguments({ action: "ground", description: "the Wi-Fi icon", escalate: "always" }, config),
    [...base, "ground", "the Wi-Fi icon", "--escalate", "always"]
  );
  assert.deepEqual(
    vncArguments({ action: "ground", description: "the Wi-Fi icon", escalate: "never" }, config),
    [...base, "ground", "the Wi-Fi icon", "--escalate", "never"]
  );
  assert.throws(
    () => vncArguments({ action: "ground", description: "x", escalate: "sometimes" as any }, config),
    /escalate must be auto, always or never/
  );
});

test("escalation and width env are recognized and never become arguments", () => {
  const env = {
    WRANGLE_VNC_GROUNDER: "http://127.0.0.1:8090/v1",
    WRANGLE_VNC_GROUNDER_WIDTH: "1024",
    WRANGLE_VNC_GROUNDER_ESCALATE: " http://127.0.0.1:8091/v1 ",
    WRANGLE_VNC_GROUNDER_ESCALATE_MODEL: "mlx-community/Holo4-35B-A3B-4bit",
    WRANGLE_VNC_GROUNDER_ESCALATE_KEY: "test-key",
  };
  assert.equal(escalationConfigured({}), false);
  assert.equal(escalationConfigured({ WRANGLE_VNC_GROUNDER_ESCALATE: "  " }), false);
  assert.equal(escalationConfigured(env), true);
  const args = vncArguments({ action: "ground", description: "the Wi-Fi icon", escalate: "auto" }, config);
  assert.equal(args.some((arg) => arg.includes("127.0.0.1:809") || arg.includes("test-key")), false);
});


test("persistent session starts once on the first call unless WRANGLE_VNC_SESSION=0", async () => {
  assert.equal(sessionEnabled({}), true);
  assert.equal(sessionEnabled({ WRANGLE_VNC_SESSION: "1" }), true);
  assert.equal(sessionEnabled({ WRANGLE_VNC_SESSION: "0" }), false);
  assert.equal(sessionEnabled({ WRANGLE_VNC_SESSION: " 0 " }), false);
  assert.deepEqual(sessionStartArguments(config), [...base, "session", "start"]);
  assert.deepEqual(sessionStartArguments({ ...config, username: "admin" }), [
    ...base, "--username", "admin", "session", "start",
  ]);

  let calls = 0;
  const ensure = createSessionStarter({}, async () => { calls += 1; });
  await ensure();
  await ensure();
  assert.equal(calls, 1, "later vnc calls reuse the first session start");

  let disabledCalls = 0;
  const disabled = createSessionStarter({ WRANGLE_VNC_SESSION: "0" }, async () => { disabledCalls += 1; });
  await disabled();
  await disabled();
  assert.equal(disabledCalls, 0, "WRANGLE_VNC_SESSION=0 disables session start");

  let attempts = 0;
  const retrying = createSessionStarter({}, async () => {
    attempts += 1;
    if (attempts === 1) throw new Error("boom");
  });
  await assert.rejects(retrying(), /boom/);
  await retrying();
  assert.equal(attempts, 2, "a failed start is retried on the next call");
});

test("the grounded point is read from the point line", () => {
  assert.deepEqual(
    groundPointFromOutput("point 1517,1840  (model 512,230 of 1000; 0.71 s)\nshot /tmp/c.png"),
    { x: 1517, y: 1840 }
  );
  assert.deepEqual(groundPointFromOutput("point 0,0  (model 0,0 of 1000; 0.50 s)"), { x: 0, y: 0 });
  assert.equal(groundPointFromOutput("no point here"), null);
  assert.equal(groundPointFromOutput("point 12,nope"), null);
  assert.deepEqual(
    groundPointFromOutput(
      "point 2830,35  (model 884,18 of 1000; width 1280; holo4-35b escalated: holo-3.1-4b point hit no ref; 0.96 s)\nref 7  [icon]  at 2810,5 70x60"
    ),
    { x: 2830, y: 35 }
  );
});

test("guidance covers brief input replies and in-place text editing", () => {
  const text = vncGuidance.join("\n");
  assert.match(text, /Replies after an input action are brief/);
  assert.match(text, /Call observe for the full list, or pass match/);
  assert.match(text, /edit in place/);
  assert.match(text, /shift\+arrows/);
  assert.match(text, /do not select all and retype the whole field/);
  assert.match(text, /empties it for a moment/);
});

test("steps passes the batch JSON with observe, brief and shot", () => {
  const steps = [
    { action: "click" as const, ref: 4 },
    { action: "type" as const, text: "hello", wait: 0.4 },
    { action: "key" as const, key: "cmd+return" },
  ];
  assert.deepEqual(vncArguments({ action: "steps", steps }, config, "/tmp/s.png"), [
    ...base,
    "steps",
    "--batch",
    JSON.stringify(steps),
    "--shot",
    "/tmp/s.png",
    "--observe",
    "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "steps", steps, match: "Rule" }, config, "/tmp/s.png"), [
    ...base,
    "steps",
    "--batch",
    JSON.stringify(steps),
    "--shot",
    "/tmp/s.png",
    "--observe",
    "--match",
    "Rule",
  ]);
  assert.throws(() => vncArguments({ action: "steps" }, config), /steps is required/);
  assert.throws(() => vncArguments({ action: "steps", steps: [] }, config), /steps is required/);
});

test("click can target visible text with says, alone or in a step", () => {
  assert.deepEqual(vncArguments({ action: "click", says: "Sort Ascending" }, config, "/tmp/a.png"), [
    ...base, "click", "--says", "Sort Ascending", "--shot", "/tmp/a.png", "--observe", "--brief",
  ]);
  assert.deepEqual(vncArguments({ action: "click", says: "Sort Ascending", button: "right", count: 2 }, config), [
    ...base, "click", "--says", "Sort Ascending", "--button", "right", "--count", "2",
  ]);
  const steps = [{ action: "click" as const, says: "Sort Ascending" }];
  assert.deepEqual(vncArguments({ action: "steps", steps }, config), [
    ...base, "steps", "--batch", JSON.stringify(steps),
  ]);
  assert.throws(() => vncArguments({ action: "click", says: "Sort", ref: 1 }, config), /not both/);
  assert.throws(() => vncArguments({ action: "click", says: "Sort", x: 1, y: 2 }, config), /not both/);
  assert.throws(() => vncArguments({ action: "click", says: "   " }, config), /says is required/);
});

test("guidance says when to send one steps call and where to stop", () => {
  const text = vncGuidance.join(" ");
  assert.match(text, /send it as one steps call/);
  assert.match(text, /Refs all come from the last look/);
  assert.match(text, /never batch past something consequential/);
  assert.match(text, /Use says for a menu item or button/);
  assert.match(text, /prefer a ref for what you can already see/);
  assert.match(text, /When you do not know the exact words an unseen menu/);
});
