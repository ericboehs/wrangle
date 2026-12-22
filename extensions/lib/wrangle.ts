import { existsSync, mkdtempSync, readFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Shared by the safari and desktop tools: find the wrangle executable, run one command, and turn
// its reply into tool content. Wrangle keeps its own rules about what may be done; this only
// carries requests in and results out.

// The checkout's own executable when loaded from one, so the tool and the engine it drives are the
// same version; otherwise $WRANGLE_BIN, otherwise whatever `wrangle` is on PATH.
export function wrangleCommand(): string[] {
  if (process.env.WRANGLE_BIN) return [process.env.WRANGLE_BIN];
  const local = resolve(dirname(fileURLToPath(import.meta.url)), "..", "..", "exe", "wrangle");
  return existsSync(local) ? ["ruby", local] : ["wrangle"];
}

export const EXIT_HINTS: Record<number, string> = {
  2: "Usage error, or Wrangle refused the action.",
  3: "The window moved or the ref is stale. Call observe and choose from the fresh list.",
  4: "This session is over. Open or attach a new one.",
  5: "No session, or the app is unavailable. Open or attach first.",
};

export type Content = Array<{ type: "text"; text: string } | { type: "image"; data: string; mimeType: string }>;

export async function runWrangle(
  pi: ExtensionAPI,
  args: string[],
  signal?: AbortSignal,
  timeout = 120_000,
  hints: Record<number, string> = EXIT_HINTS
) {
  const [command, ...prefix] = wrangleCommand();
  const run = await pi.exec(command, [...prefix, ...args], { signal, timeout });
  const output = [run.stdout.trim(), run.stderr.trim()].filter(Boolean).join("\n");
  if (run.code !== 0) throw new Error(`${output || "no output"}\n${hints[run.code] ?? "Wrangle failed."}`);
  return output;
}

// The act tool takes one path or a list for a multiple file input; both become repeated --file flags.
export function fileArguments(files: string | string[] | undefined): string[] {
  if (files === undefined) return [];
  const list = Array.isArray(files) ? files : [files];
  return list.flatMap((file) => ["--file", file]);
}

export function shotPath(name = "window.png"): string {
  return join(mkdtempSync(join(tmpdir(), "wrangle-shot-")), name);
}

export const OLD_SHOT = "(An older screenshot was here. Take a new one to see the screen as it is now.)";

type Message = { role: string; toolName?: string; content?: unknown };

// Every request carries the whole conversation, pictures included: with ten screenshots in it a turn took
// 8 s instead of 1. An old one shows a screen that is gone, so only the newest `keep` of a tool are sent.
// Returns null when there is nothing to drop.
export function newestShots<T extends Message>(messages: T[], tool: string, keep: number): T[] | null {
  let seen = 0;
  let dropped = false;
  const kept = [...messages].reverse().map((message) => {
    if (message.role !== "toolResult" || message.toolName !== tool || !Array.isArray(message.content)) return message;
    if (!message.content.some((part) => part.type === "image")) return message;
    seen += 1;
    if (seen <= keep) return message;
    dropped = true;
    const content = message.content.map((part) => (part.type === "image" ? { type: "text", text: OLD_SHOT } : part));
    return { ...message, content };
  });
  return dropped ? kept.reverse() : null;
}

export function sendNewestShots(pi: ExtensionAPI, tool: string): void {
  const keep = Number(process.env.WRANGLE_KEEP_SHOTS || 1);
  pi.on("context", (event) => {
    const messages = newestShots(event.messages, tool, keep);
    return messages ? { messages } : undefined;
  });
}

// A screenshot reply names the numbered picture on its `shot` line and lists the same refs below.
// The picture goes to the model as an image; the list goes as text, so the two can be read together.
export function screenshotContent(output: string, numbered = true): Content {
  const path = output.match(/^shot[ \t]+(.+)$/m)?.[1];
  if (!path || !existsSync(path)) return [{ type: "text", text: output || "(no screenshot)" }];
  return [
    { type: "text", text: numbered ? `${output}\nEach box in the image is labelled with its ref from the list above.` : output },
    { type: "image", data: readFileSync(path).toString("base64"), mimeType: "image/png" },
  ];
}
