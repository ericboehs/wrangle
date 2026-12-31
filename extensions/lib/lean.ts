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
  "may be lost), handle it before anything else and in as few calls as you can: act straight from the latest list, without " +
  "reading or deliberating first; a field the page keeps rewriting still takes a fill. When one requirement has failed about five " +
  "different tries, stop guessing: look up the general idea behind it before trying again.";

// Pi may load this file once for each extension, so what the tools share stands outside it.
const shared = globalThis as unknown as { wrangleSharedRulesGiven?: boolean };

type Part = { type: "text"; text: string } | { type: "image"; data: string; mimeType: string };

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

// Registers the session hooks every Wrangle tool uses. `withRules` adds the how-to rules to a tool's first
// successful answer, whatever the action, and to the first one after the model may have lost them.
export function setupWrangleTool(pi: ExtensionAPI, name: string, rules: () => string[], sharesRules = true) {
  let given = false;
  const forget = () => {
    given = false;
    shared.wrangleSharedRulesGiven = false;
  };
  if (typeof pi.on === "function") {
    // A summary keeps none of an old answer, and another branch may never have had it.
    pi.on("session_compact", forget);
    pi.on("session_tree", forget);
    pi.on("session_start", () => {
      forget();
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
    withRules<T extends Part>(content: T[]): T[] {
      const at = content.findIndex((part) => part.type === "text");
      if (given || at < 0) return content;
      given = true;
      const common = sharesRules && !shared.wrangleSharedRulesGiven ? [SHARED_RULES] : [];
      if (common.length) shared.wrangleSharedRulesGiven = true;
      const text = [...common, ...rules()].join("\n");
      return content.map((part, i) => (i === at && part.type === "text" ? { ...part, text: `${part.text}\n\n${text}` } : part));
    },
  };
}
