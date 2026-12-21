// Pure logic for the pi `vnc` tool: read the endpoint and password file from the environment,
// turn one tool call into `wrangle vnc` arguments, and pull the screenshot path out of its reply.
// Kept free of pi packages so Node can test it without the agent harness.

export type VncAction = "observe" | "screenshot" | "click" | "type" | "key" | "scroll" | "drag";

export type VncParams = {
  action: VncAction;
  ref?: number;
  x?: number;
  y?: number;
  button?: "left" | "middle" | "right";
  count?: number;
  text?: string;
  key?: string;
  dy?: number;
  dx?: number;
  from_ref?: number;
  to_ref?: number;
  from_x?: number;
  from_y?: number;
  to_x?: number;
  to_y?: number;
  match?: string;
  min_confidence?: number;
};

export type VncConfig = { endpoint: string; passwordFile: string; username?: string };

export type VncEnv = {
  WRANGLE_VNC?: string;
  WRANGLE_VNC_PASSWORD_FILE?: string;
  WRANGLE_VNC_USERNAME?: string;
};

// The model never passes or sees these: they come from the environment the tool runs in.
export function vncConfig(env: VncEnv): VncConfig {
  const endpoint = env.WRANGLE_VNC?.trim();
  const passwordFile = env.WRANGLE_VNC_PASSWORD_FILE?.trim();
  const username = env.WRANGLE_VNC_USERNAME?.trim();
  if (!endpoint || !passwordFile) {
    const missing = [
      !endpoint && "WRANGLE_VNC (the VNC endpoint, HOST:PORT)",
      !passwordFile && "WRANGLE_VNC_PASSWORD_FILE (the path to the VNC password file)",
    ].filter(Boolean).join(" and ");
    throw new Error(
      `The vnc tool is not configured: ${missing} ${missing.includes(" and ") ? "are" : "is"} not set. ` +
        "(WRANGLE_VNC_USERNAME is optional, only for a macOS guest's Screen Sharing.) " +
        "Ask the user to set the environment variables; do not guess or pass them yourself."
    );
  }
  return username ? { endpoint, passwordFile, username } : { endpoint, passwordFile };
}

export function typeSettle(text: string): number {
  return Math.min(3, 0.5 + 0.03 * [...text].length);
}

function need(value: unknown, name: string): void {
  if (value === undefined || value === null || value === "") {
    throw new Error(`${name} is required for this vnc action`);
  }
}

function coordinate(value: unknown, name: string): string {
  need(value, name);
  if (!Number.isInteger(value)) throw new Error(`${name} must be an integer framebuffer pixel`);
  return String(value);
}

function endpointArgs(config: VncConfig): string[] {
  const args = ["vnc", "--endpoint", config.endpoint, "--password-file", config.passwordFile];
  if (config.username) args.push("--username", config.username);
  return args;
}

// Build one `wrangle vnc` argument list. `shot` is the output path for screenshot and the
// post-action capture for observe and every input action.
export function vncArguments(params: VncParams, config: VncConfig, shot?: string | null): string[] {
  const args = endpointArgs(config);
  const shotArgs = shot ? ["--shot", shot] : [];
  switch (params.action) {
    case "observe": {
      args.push("observe");
      if (params.match) args.push("--match", params.match);
      if (params.min_confidence !== undefined) args.push("--min-confidence", String(params.min_confidence));
      args.push(...shotArgs);
      return args;
    }
    case "screenshot": {
      need(shot, "an output path");
      args.push("screenshot", shot!);
      return args;
    }
    case "click": {
      if (params.ref !== undefined) {
        if (params.x !== undefined || params.y !== undefined) {
          throw new Error("click takes either ref or x/y, not both");
        }
        args.push("click", "--ref", coordinate(params.ref, "ref"));
      } else {
        args.push("click", coordinate(params.x, "x"), coordinate(params.y, "y"));
      }
      if (params.button) args.push("--button", params.button);
      if (params.count !== undefined) {
        need(params.count, "count");
        if (!Number.isInteger(params.count) || params.count < 1) throw new Error("count must be at least 1");
        args.push("--count", String(params.count));
      }
      args.push(...shotArgs);
      return args;
    }
    case "type": {
      need(params.text, "text");
      // The guest takes the keystrokes in slower than they are sent, so the picture after typing
      // waits longer for longer text (a fixed 0.5 s caught a half-typed command line).
      const settle = shot ? ["--settle", typeSettle(params.text!).toFixed(2)] : [];
      args.push("type", params.text!, ...shotArgs, ...settle);
      return args;
    }
    case "key": {
      need(params.key, "key");
      args.push("key", params.key!, ...shotArgs);
      return args;
    }
    case "scroll": {
      if (params.ref !== undefined) {
        if (params.x !== undefined || params.y !== undefined) {
          throw new Error("scroll takes either ref or x/y, not both");
        }
        args.push("scroll", "--ref", coordinate(params.ref, "ref"));
      } else {
        args.push("scroll", coordinate(params.x, "x"), coordinate(params.y, "y"));
      }
      if (params.dy !== undefined) args.push("--dy", String(params.dy));
      if (params.dx !== undefined) args.push("--dx", String(params.dx));
      args.push(...shotArgs);
      return args;
    }
    case "drag": {
      const hasRefs = params.from_ref !== undefined || params.to_ref !== undefined;
      const hasCoords = [params.from_x, params.from_y, params.to_x, params.to_y].some((v) => v !== undefined);
      if (hasRefs) {
        if (hasCoords) throw new Error("drag takes either from_ref/to_ref or from_x/from_y/to_x/to_y, not both");
        need(params.from_ref, "from_ref");
        need(params.to_ref, "to_ref");
        args.push(
          "drag",
          "--from-ref", coordinate(params.from_ref, "from_ref"),
          "--to-ref", coordinate(params.to_ref, "to_ref")
        );
      } else {
        args.push(
          "drag",
          coordinate(params.from_x, "from_x"),
          coordinate(params.from_y, "from_y"),
          coordinate(params.to_x, "to_x"),
          coordinate(params.to_y, "to_y")
        );
      }
      args.push(...shotArgs);
      return args;
    }
  }
}

// `wrangle vnc` prints `shot PATH` for observe and `shot PATH WxH` for screenshot. Return the path.
export function shotPathFromOutput(output: string): string | null {
  const match = output.match(/^shot[ \t]+(.+?)(?:[ \t]+\d+x\d+)?$/m);
  return match ? match[1] : null;
}
