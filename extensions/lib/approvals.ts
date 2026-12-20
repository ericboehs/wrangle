// A ref has no trusted label here. The server applies scoped rules to the live proposal.
export function approvalArgs(rules: string, operation?: string): string[] {
  const args: string[] = [];
  for (const rule of rules.split(",").filter(Boolean)) {
    if (operation && rule === operation) args.push("--approve");
    else if (!operation || rule.startsWith(`${operation}:`)) args.push("--approve-op", rule);
  }
  return args;
}
