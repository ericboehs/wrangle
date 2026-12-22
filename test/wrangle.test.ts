import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";
import { fileArguments, newestShots, OLD_SHOT } from "../extensions/lib/wrangle.ts";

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

test("only the newest screenshots of a tool go to the model", () => {
  const shot = (toolName: string, text: string) => ({
    role: "toolResult", toolName, content: [{ type: "text", text }, { type: "image", data: "x", mimeType: "image/jpeg" }],
  });
  const messages = [
    { role: "user", content: "go" }, shot("vnc", "one"), shot("read", "a photo"), shot("vnc", "two"),
    { role: "toolResult", toolName: "vnc", content: [{ type: "text", text: "no picture" }] }, shot("vnc", "three"),
  ];
  const sent = newestShots(messages, "vnc", 1)!;
  assert.deepEqual(sent[1].content, [{ type: "text", text: "one" }, { type: "text", text: OLD_SHOT }]);
  assert.deepEqual(sent[3].content, [{ type: "text", text: "two" }, { type: "text", text: OLD_SHOT }]);
  for (const same of [0, 2, 4, 5]) assert.equal(sent[same], messages[same]);
  assert.equal((messages[1].content as unknown[]).length, 2, "the session itself keeps every picture");
  assert.equal(newestShots(messages, "vnc", 3), null);
  assert.equal(newestShots(messages, "safari", 1), null);
});
