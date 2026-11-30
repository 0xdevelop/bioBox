const tz = "Asia/Shanghai";

export function formatClock(iso: string): string {
  if (iso === "") {
    return "";
  }
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) {
    return "";
  }
  return new Intl.DateTimeFormat("zh-CN", {
    timeZone: tz,
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hour12: false,
  }).format(date);
}

export function formatElapsed(startedAt: string, completedAt = "", now = Date.now()): string {
  const start = Date.parse(startedAt);
  if (!Number.isFinite(start)) {
    return "";
  }
  const end = completedAt !== "" ? Date.parse(completedAt) : now;
  if (!Number.isFinite(end) || end < start) {
    return "";
  }
  const sec = Math.floor((end - start) / 1000);
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  if (h > 0) {
    return `${h}h ${String(m).padStart(2, "0")}m`;
  }
  if (m > 0) {
    return `${m}m ${String(s).padStart(2, "0")}s`;
  }
  return `${s}s`;
}

export function shortId(taskId: string): string {
  return taskId.length > 8 ? taskId.slice(0, 8) : taskId;
}

export function bandToken(line: string, limit = 28): string {
  let text = line.trim();
  if (text === "") {
    return "";
  }
  text = text.replace(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi, (id) => id.slice(0, 8));
  if (text.includes("/") || text.includes("\\")) {
    const base = text.split(/[/\\]/).filter(Boolean).pop();
    if (base) {
      text = base;
    }
  }
  if (text.length > limit) {
    return `${text.slice(0, limit - 1)}…`;
  }
  return text;
}
