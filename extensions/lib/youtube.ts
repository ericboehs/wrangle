export function videoUrl(input = ""): string {
  const valid = /^[\w-]{11}$/;
  let id: string | null = input.trim();
  if (!valid.test(id)) {
    const url = URL.parse(id);
    id = null;
    if (url && ["http:", "https:"].includes(url.protocol) && !url.username && !url.password && !url.port) {
      const [, path, key] = url.pathname.split("/");
      if (url.hostname === "youtu.be") id = path;
      if (/^(?:[\w-]+\.)*youtube\.com$/.test(url.hostname)) {
        if (path === "watch") id = url.searchParams.get("v");
        if (["shorts", "embed", "live"].includes(path)) id = key;
      }
    }
  }
  if (!id || !valid.test(id)) throw new Error("Provide a YouTube video URL or 11-character video ID.");
  return `https://www.youtube.com/watch?v=${id}`;
}

export function seconds(value: number | string): number {
  const parts = String(value).split(":");
  if (parts.length <= 3 && parts.every((part, i) =>
    (i === parts.length - 1 ? /^\d+(?:\.\d+)?$/ : /^\d+$/).test(part) &&
    (!i || (part.split(".")[0].length === 2 && Number(part) < 60)))) {
    const time = parts.reduce((sum, part) => sum * 60 + Number(part), 0);
    if (time <= Number.MAX_SAFE_INTEGER) return time;
  }
  throw new Error(`Invalid time: ${value}. Use nonnegative seconds, m:ss or h:mm:ss.`);
}

export function timestamp(time: number): string {
  return `${Math.floor(time / 60)}:${String(Math.floor(time % 60)).padStart(2, "0")}`;
}

export function duration(time?: number | null): string {
  return time == null ? "unknown duration" : `${timestamp(time)} (${time}s)`;
}

export function parseVtt(source: string) {
  const lines: { time: number; text: string }[] = [];
  let previous: string[] = [];
  for (const block of source.replaceAll("\r", "").split(/\n\s*\n/)) {
    const cue = block.match(/^([\d:.]+) --> [^\n]+\n([\s\S]+)/m);
    if (!cue) continue;
    const current = cue[2].split("\n").map(line => line.replace(/<[^>]*>/g, "")
      .replaceAll("&lt;", "<").replaceAll("&gt;", ">").replaceAll("&quot;", '"')
      .replaceAll("&#39;", "'").replaceAll("&nbsp;", " ").replaceAll("&amp;", "&").trim()).filter(Boolean);
    // YouTube carries the tail of one cue into the top of the next.
    let overlap = Math.min(previous.length, current.length);
    while (overlap && !previous.slice(-overlap).every((text, i) => text === current[i])) overlap--;
    for (const text of current.slice(overlap)) lines.push({ time: seconds(cue[1]), text });
    if (current.length) previous = current;
  }
  return lines;
}
