import assert from "node:assert/strict";
import test from "node:test";
import { cdpEndpoint, cdpOpenArguments, cdpRefusal } from "../extensions/lib/cdp.ts";

test("WRANGLE_CDP selects the endpoint, trimmed; unset or blank means Safari", () => {
  assert.equal(cdpEndpoint({ WRANGLE_CDP: " 127.0.0.1:9333 \n" }), "127.0.0.1:9333");
  assert.equal(cdpEndpoint({ WRANGLE_CDP: "   " }), "");
  assert.equal(cdpEndpoint({}), "");
});

test("a CDP open names the backend and endpoint and keeps the session and settle", () => {
  assert.deepEqual(cdpOpenArguments("https://neal.fun/password-game/", "pi", [], "127.0.0.1:9333"), [
    "open", "https://neal.fun/password-game/", "--backend", "cdp", "--cdp", "127.0.0.1:9333", "--session", "pi", "--settle", "3",
  ]);
  assert.deepEqual(cdpOpenArguments("https://example.com", "lookup", ["--settle", "1"], "/tmp/cdp.sock").slice(-4), [
    "--session", "lookup", "--settle", "1",
  ]);
  assert.throws(() => cdpOpenArguments("https://example.com", "pi", [], ""), /endpoint/);
});

test("with an endpoint, actions that would reach the Mac's Safari refuse; without one nothing changes", () => {
  for (const action of ["windows", "attach", "place"]) {
    assert.match(cdpRefusal(action, "127.0.0.1:9333") ?? "", /Mac's Safari/);
    assert.equal(cdpRefusal(action, ""), null);
  }
  for (const action of ["open", "observe", "act", "steps", "text", "screenshot", "color", "close"]) {
    assert.equal(cdpRefusal(action, "127.0.0.1:9333"), null);
  }
});
