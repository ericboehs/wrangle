import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

// Shared by Wrangle's pi tools: register them deferred so they cost nothing until tool_search
// loads them (older pi ignores `exposure` and keeps them as ordinary tools), keep the safety
// rules in their descriptions, and deliver the longer how-to rules once, on first use.

export const TOOL_SEARCH_LINE = "Wrangle can drive Safari, Mac apps, VMs and YouTube through tool_search.";

export const SAFETY_RULE =
  "Never type passwords or secrets; stop and ask before sending, buying, deleting, posting or changing settings; " +
  "never repeat an action whose delivery is uncertain.";
export const SECRETS_RULE = "Secrets come only as placeholders and are handed over with copy_secret; never try to read or reconstruct one.";
export const APPROVE_RULE = "Use approve only after the user's explicit yes to that very question.";
export const REF_RULE = "Act only on refs from the latest answer.";
export const CLOSE_RULE = "Close when done.";

export const SHARED_RULES =
  "Wrangle tips: when something needs regular upkeep (a timer, a pet or character that must be fed, a meter that drains, " +
  "a fire that spreads), check it every few actions, especially during long multi-step work, and tend to it before it runs out. " +
  "When something is time-critical (a countdown, a timer, something spreading, burning or being used up, a warning that work " +
  "may be lost), handle it before anything else and in as few calls as you can. When one requirement has failed about five " +
  "different tries, stop guessing: look up the general idea behind it before trying again.";

let sharedDelivered = false;

export function resetSharedRules(): void {
  sharedDelivered = false;
}

export function takeSharedRules(): string {
  if (sharedDelivered) return "";
  sharedDelivered = true;
  return SHARED_RULES;
}

export function rulesText(parts: string[]): string {
  const text = parts.filter(Boolean).join("\n");
  return text ? `\n\n${text}` : "";
}

export function activateToolSearch(pi: ExtensionAPI): void {
  // Child subagents stay lean, as they do for agent-link; --tools names the tools they need.
  if (process.env.PI_SUBAGENT_CHILD) return;
  if (
    typeof pi.getActiveTools !== "function" ||
    typeof pi.getAllTools !== "function" ||
    typeof pi.setActiveTools !== "function"
  ) {
    return;
  }
  const active = pi.getActiveTools();
  if (active.includes("tool_search")) return;
  if (!pi.getAllTools().some((tool) => tool.name === "tool_search")) return;
  pi.setActiveTools([...active, "tool_search"]);
}

// Registers the session hooks every Wrangle tool uses. `takeFirstUse` is true once per pi session
// and tool, so the how-to rules go out with the first successful open/attach/observe answer.
export function setupWrangleTool(pi: ExtensionAPI, name: string): { takeFirstUse: () => boolean } {
  let delivered = false;
  if (typeof pi.on === "function") {
    pi.on("session_start", () => {
      delivered = false;
      resetSharedRules();
      const active = typeof pi.getActiveTools === "function" ? pi.getActiveTools() : [];
      // Older pi has no exposure and registers the tool active; --tools and defaultTools naming it
      // also make it active from the start. Leave those alone.
      if (active.includes(name)) return;
      activateToolSearch(pi);
    });
    pi.on("before_agent_start", (event) => {
      const options = event?.systemPromptOptions;
      if (!options || !Array.isArray(options.promptGuidelines)) return;
      const active = typeof pi.getActiveTools === "function" ? pi.getActiveTools() : [];
      if (!active.includes("tool_search")) return;
      if (!options.promptGuidelines.includes(TOOL_SEARCH_LINE)) options.promptGuidelines.push(TOOL_SEARCH_LINE);
    });
  }
  return {
    takeFirstUse() {
      if (delivered) return false;
      delivered = true;
      return true;
    },
  };
}
