import assert from "node:assert/strict";
import test from "node:test";
import { MAX_LINES, atspiArguments, atspiConfigured, atspiGuidance, atspiReply } from "../extensions/lib/atspi.ts";

test("the tool needs an ssh command", () => {
  assert.equal(atspiConfigured({}, "darwin"), false);
  assert.equal(atspiConfigured({ WRANGLE_ATSPI_SSH: " " }, "darwin"), false);
  assert.equal(atspiConfigured({ WAYLAND_DISPLAY: "wayland-1" }, "linux"), true);
  assert.equal(atspiConfigured({}, "linux"), false);
  assert.equal(atspiConfigured({ WRANGLE_ATSPI_SSH: "ssh vm" }), true);
});

test("a match also searches closed menus", () => {
  assert.deepEqual(atspiArguments({ action: "observe", app: "calc", match: "sort" }), [
    "atspi", "observe", "--label=pi", "--match=sort", "--all", "--", "calc",
  ]);
  assert.deepEqual(atspiArguments({ action: "observe", app: "calc" }), ["atspi", "observe", "--label=pi", "--", "calc"]);
});

test("values that look like options stay values", () => {
  assert.deepEqual(atspiArguments({ action: "set_text", ref: 4, text: "--all" }), [
    "atspi", "set-text", "--label=pi", "--", "4", "--all",
  ]);
  assert.deepEqual(atspiArguments({ action: "set_text", ref: 4, text: "" }).at(-1), "");
  assert.equal(atspiArguments({ action: "observe", app: "-x", match: "-1" })[3], "--match=-1");
});

test("missing or unusable parameters are named", () => {
  assert.throws(() => atspiArguments({ action: "observe" }), /observe needs app/);
  assert.throws(() => atspiArguments({ action: "press" }), /press needs ref/);
  assert.throws(() => atspiArguments({ action: "set_text", ref: 1 }), /needs text/);
  assert.throws(() => atspiArguments({ action: "set_text", ref: 1, text: "-" }), /single dash/);
});

test("an unconfirmed action is a reply, a stale ref is an error", () => {
  assert.match(atspiReply(1, "NOT CONFIRMED: nothing changed\n", ""), /^NOT CONFIRMED/);
  assert.throws(() => atspiReply(3, "", "that element is gone"), /gone\nThat ref is stale/);
  assert.throws(() => atspiReply(5, "", ""), /no output/);
});

test("a long list is cut with a count", () => {
  const long = Array.from({ length: MAX_LINES + 5 }, (_, i) => `line ${i}`).join("\n");
  assert.match(atspiReply(0, long, ""), /\n\(5 more lines; narrow it with match\)$/);
});

test("steps passes the whole batch as JSON", () => {
  const steps = [
    { action: "press" as const, ref: 4 },
    { action: "press" as const, name: "Amount" },
    { action: "set_text" as const, name: "Field", text: "--all" },
  ];
  assert.deepEqual(atspiArguments({ action: "steps", steps }), [
    "atspi", "steps", "--label=pi", "--batch", JSON.stringify(steps),
  ]);
  assert.throws(() => atspiArguments({ action: "steps" }), /non-empty steps list/);
  assert.throws(() => atspiArguments({ action: "steps", steps: [] }), /non-empty steps list/);
});

test("a stopped batch is a normal reply", () => {
  assert.match(atspiReply(1, "step 2 press \"Go\" STOPPED: nothing changed\nbatch   1 of 2 done\n", "", true), /batch/);
  assert.match(atspiReply(3, "", "step 1: no ref 9; observe again", true), /no ref 9/);
  assert.throws(() => atspiReply(3, "", "that element is gone"), /That ref is stale/);
  assert.throws(() => atspiReply(5, "", "no guest", true), /unavailable/);
});

test("guidance says when to batch and where to stop", () => {
  const text = atspiGuidance.join(" ");
  assert.match(text, /send it as one steps call/);
  assert.match(text, /Use name for what an earlier step brings up/);
  assert.match(text, /Never batch past something consequential/);
});
