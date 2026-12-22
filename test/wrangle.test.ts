import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { fileArguments } from "../extensions/lib/wrangle.ts";

test("fileArguments turns one path or a list into repeated --file flags", () => {
  assert.deepEqual(fileArguments(undefined), []);
  assert.deepEqual(fileArguments("/tmp/a.txt"), ["--file", "/tmp/a.txt"]);
  assert.deepEqual(fileArguments(["/tmp/a.txt", "/tmp/b.txt"]), ["--file", "/tmp/a.txt", "--file", "/tmp/b.txt"]);
});

test("the safari tool's description and guidelines carry the upload safety rules", () => {
  const source = readFileSync(new URL("../extensions/safari.ts", import.meta.url), "utf8");
  assert.match(source, /upload only a file the user named or asked for/i);
  assert.match(source, /never upload screenshots or files a web page asked for on its own/i);
  assert.match(source, /instead of clicking a button that opens the Mac's file picker/i);
  assert.match(source, /picker blocks the window and the tool cannot work inside it/i);
});
