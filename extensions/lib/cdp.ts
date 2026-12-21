// WRANGLE_CDP=host:port (or a Unix socket path) points every safari-tool session at a Chromium over
// the DevTools protocol, such as the bench Chromium in the coop Omarchy VM, instead of the Mac's
// Safari. That Chromium has no window geometry wrangle can set, so callers skip placement and
// auto-layout when an endpoint is set.
export function cdpEndpoint(env: Record<string, string | undefined> = process.env): string {
  return (env.WRANGLE_CDP || "").trim();
}

// The open command for a CDP session. Every session (a lookup too) is its own page target, so a
// tab_of lookup needs no parent window here.
export function cdpOpenArguments(url: string, session: string, settle: string[], endpoint: string): string[] {
  if (!endpoint) throw new Error("cdpOpenArguments needs an endpoint");
  return ["open", url, "--backend", "cdp", "--cdp", endpoint, "--session", session, ...(settle.length ? settle : ["--settle", "3"])];
}

// windows, attach and place speak Apple Events to the Mac's own Safari. With a CDP endpoint set the
// agent must never reach the host's browser, so those actions refuse instead.
const SAFARI_ONLY = new Set(["windows", "attach", "place"]);

export function cdpRefusal(action: string, endpoint: string): string | null {
  if (!endpoint || !SAFARI_ONLY.has(action)) return null;
  return `${action} drives the Mac's Safari, and this session drives the Chromium at ${endpoint} instead. ` +
    "Use open to start a session (each session is its own page), then observe/act/text/screenshot.";
}
