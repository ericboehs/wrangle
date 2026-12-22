import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { execFile } from "node:child_process";
import { readFile, rm } from "node:fs/promises";
import { promisify } from "node:util";

// Keep subprocesses in pi's process group so Stop reaches the Mac helper too.
const run = promisify(execFile);

export default function (pi: ExtensionAPI) {
  const ruby = process.env.WRANGLE_AGENT_RUBY!;
  const script = process.env.WRANGLE_AGENT_SCRIPT!;
  const shot = process.env.WRANGLE_AGENT_SHOT!;
  let actions = 0;

  async function tool(args: string[], signal?: AbortSignal) {
    await rm(shot, { force: true });
    const { stdout } = await run(ruby, [script, "agent-tool", ...args], { signal }).catch((error) => {
      throw new Error(error.stderr?.trim() || error.stdout?.trim() || error.message);
    });
    await run("/usr/bin/sips", ["--resampleWidth", "1400", shot], { signal });
    return {
      content: [
        { type: "text" as const, text: stdout.replace(/^shot .*$/m, "").trim() || "Front app" },
        { type: "image" as const, data: (await readFile(shot)).toString("base64"), mimeType: "image/jpeg" },
      ],
      details: {},
    };
  }

  pi.registerTool({
    name: "screen", label: "Look", executionMode: "sequential",
    description: "Look at the front app and menu bar without sending input.",
    parameters: Type.Object({}),
    execute: (_, __, signal) => tool(["look"], signal),
  });
  pi.registerTool({
    name: "act", label: "Act", executionMode: "sequential",
    description: 'Act and see the result. Use click "label", double click, right click, type "text", press cmd+f, scroll down/up, open APP or URL. Join with then.',
    parameters: Type.Object({ request: Type.String({ minLength: 1 }) }),
    async execute(_, { request }, signal) {
      if (++actions > 20) throw new Error("20 actions reached. Stop and tell the user what remains to do by hand.");
      return tool(["act", request], signal);
    },
  });
}
