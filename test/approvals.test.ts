import assert from "node:assert/strict";
import test from "node:test";
import { approvalArgs } from "../extensions/lib/approvals.ts";

const rules = "PRESS:Send: now,TOGGLE:^list view$,KEY_RETURN";

test("batch preserves every scoped rule", () => {
  assert.deepEqual(approvalArgs(rules), [
    "--approve-op", "PRESS:Send: now", "--approve-op", "TOGGLE:^list view$", "--approve-op", "KEY_RETURN",
  ]);
});

test("only an unscoped operation can approve a ref without checking its live label", () => {
  assert.deepEqual(approvalArgs(rules, "PRESS"), ["--approve-op", "PRESS:Send: now"]);
  assert.deepEqual(approvalArgs(rules, "KEY_RETURN"), ["--approve"]);
  assert.deepEqual(approvalArgs(rules, "OPEN"), []);
});
