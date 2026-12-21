import assert from "node:assert/strict";
import test from "node:test";
import { shotPathFromOutput, vncArguments, vncConfig, type VncConfig, typeSettle } from "../extensions/lib/vnc.ts";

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

test("screenshot writes to the given path", () => {
  assert.deepEqual(vncArguments({ action: "screenshot" }, config, "/tmp/shot.png"), [
    ...base, "screenshot", "/tmp/shot.png",
  ]);
  assert.throws(() => vncArguments({ action: "screenshot" }, config), /output path/);
});

test("click works by ref or x/y, with button, count and shot", () => {
  assert.deepEqual(
    vncArguments({ action: "click", ref: 7, button: "right", count: 2 }, config, "/tmp/after.png"),
    [...base, "click", "--ref", "7", "--button", "right", "--count", "2", "--shot", "/tmp/after.png"]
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
    ...base, "type", "echo hi\\n", "--shot", "/tmp/a.png", "--settle", "0.77",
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
  assert.equal(shotPathFromOutput("no shot here"), null);
});

test("typing waits longer before its picture for longer text, capped at 3 s", () => {
  assert.equal(typeSettle(""), 0.5);
  assert.equal(typeSettle("echo agent-was-here; uname -sr").toFixed(2), "1.40");
  assert.equal(typeSettle("x".repeat(500)), 3);
});
