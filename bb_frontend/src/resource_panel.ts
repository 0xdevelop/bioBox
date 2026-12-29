import { asRecord } from "./task_view.ts";

export type ResourcePanelKind = "loading" | "empty" | "error" | "ready";

export type ResourceAvailability = { available: boolean; message: string };
export const RESOURCE_CHECK_FAILED = "无法确认可用性，暂不可提交。请在资源面板刷新。";

export function resourceAvailabilityFor(payload: unknown, id: string): ResourceAvailability {
  const sets = asRecord(payload)?.sets;
  const matches = Array.isArray(sets) ? sets.map(asRecord).filter((row) => row?.set === id) : [];
  const row = matches.length === 1 ? matches[0] : null;
  if (!row || typeof row.message !== "string" || !row.message.trim() || typeof row.available !== "boolean") {
    return { available: false, message: RESOURCE_CHECK_FAILED };
  }
  if (row.available && (row.runtime_state !== "ready" || row.resource_state !== "ready")) {
    return { available: false, message: RESOURCE_CHECK_FAILED };
  }
  return { available: row.available, message: row.message };
}

export type ResourceSnapshotView = {
  set: string;
  state: string;
  file: string;
  bytes: string;
  updatedAt: string;
  needsPrepare: boolean;
};

export type ResourcePanelView = {
  kind: ResourcePanelKind;
  message: string;
  rows: ResourceSnapshotView[];
};

export const RESOURCE_LOADING = "正在查询…";
export const RESOURCE_EMPTY = "当前没有已启用的资源集合";

export function setsFromPayload(payload: unknown): string[] {
  const body = asRecord(payload);
  if (body === null || !Array.isArray(body.sets)) {
    return [];
  }
  return body.sets.filter((item): item is string => typeof item === "string" && item.trim() !== "");
}

// 确认指纹仅供提交，按钮还必须满足服务端当前检查结果。
export function resourceCanPrepare(payload: unknown): boolean {
  const body = asRecord(payload);
  return body?.can_prepare === true &&
    ["awaiting_confirmation", "failed", "cancelled", "interrupted"].includes(String(body.state)) &&
    Array.isArray(body.missing) && body.missing.length > 0 &&
    (body.missing_sources === undefined || (Array.isArray(body.missing_sources) && body.missing_sources.length === 0)) &&
    typeof body.confirmation_token === "string" && /^[a-f0-9]{64}$/.test(body.confirmation_token);
}

export function resourceTransferActive(payload: unknown): boolean {
  return ["preparing", "downloading", "verifying", "archive_downloading", "archive_verifying", "archive_ready", "extracting", "file_ready"].includes(String(asRecord(payload)?.state));
}

export function resourcePollDelay(payload: unknown): number {
  if (resourceTransferActive(payload)) return 1000;
  // 页面可能先于本机 CLI 打开。可确认的集合低频检查，外部准备启动后跟随同一快照。
  return resourceCanPrepare(payload) ? 5000 : 0;
}

export function resourceAdminView(payload: unknown, set: string): { text: string; action: string } {
  const body = asRecord(payload);
  if (body?.set !== set || typeof body.message !== "string" || !body.message.trim()) {
    return { text: "无法核实当前集合，请刷新状态。", action: "" };
  }
  const lines = [body.message];
  const partials = Array.isArray(body.partials) ? body.partials.map(asRecord) : [];
  const missing = Array.isArray(body.missing) ? body.missing : [];
  const noSource = new Set(Array.isArray(body.missing_sources) ? body.missing_sources : []);
  if (typeof body.progress_text === "string" && body.progress_text) {
    lines.push(`${body.progress_text}  ·  ${formatShanghaiTime(body.updated_at)}（北京时间）`);
  } else if (numberish(body.total_bytes)) {
    const view = snapshotFromPayload(body);
    lines.push(`最近一次记录  ${view.bytes}  ·  ${view.updatedAt}（北京时间）`);
  }
  if (body.state === "invalid" && typeof body.invalid_file === "string") {
    lines.push(`[校验失败] ${body.invalid_file}`);
  }
  if (missing.length > 0) {
    lines.push("", "缺失文件");
    for (const path of missing) {
      if (typeof path !== "string") continue;
      lines.push(`${noSource.has(path) ? "[缺少有效来源] " : ""}${path}`);
      const part = partials.find((entry) => entry?.path === path);
      if (part?.state === "pending_verification") {
        lines.push(`  本地分片  ${formatBytesPair(numberish(part.bytes), numberish(part.total))}，待复核来源`);
      } else if (part?.state === "restart") {
        lines.push("  现有分片无法复用，需重新开始");
      }
    }
  }
  if (typeof body.guidance === "string" && body.guidance.trim()) {
    lines.push("", body.guidance);
  }
  const resumable = partials.some((part) => part?.state === "pending_verification");
  const retry = body.state !== "awaiting_confirmation" || partials.length > 0;
  const action = resumable ? "复核并尝试续传" : retry ? "重新准备" : "准备缺失资源";
  return { text: lines.join("\n"), action: resourceCanPrepare(body) ? action : "" };
}

export function snapshotFromPayload(payload: unknown, fallbackSet = ""): ResourceSnapshotView {
  const body = asRecord(payload) ?? {};
  const updated = formatShanghaiTime(body.updated_at);
  const downloaded = numberish(body.downloaded_bytes);
  const total = numberish(body.total_bytes);
  return {
    set: stringish(body.set) || fallbackSet,
    state: stringish(body.state) || "—",
    file: body.file === undefined || body.file === null ? "—" : String(body.file),
    bytes: typeof body.progress_text === "string" && body.progress_text ? body.progress_text : formatBytesPair(downloaded, total),
    updatedAt: updated,
    needsPrepare: resourceCanPrepare(body),
  };
}

export function formatShanghaiTime(value: unknown): string {
  if (value === undefined || value === null || value === "") {
    return "—";
  }
  const date = value instanceof Date ? value : new Date(String(value));
  if (Number.isNaN(date.getTime())) {
    return String(value);
  }
  const parts = new Intl.DateTimeFormat("en-CA", {
    timeZone: "Asia/Shanghai",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    second: "2-digit",
    hourCycle: "h23",
  }).formatToParts(date);
  const pick = (type: string) => parts.find((part) => part.type === type)?.value ?? "";
  return `${pick("year")}-${pick("month")}-${pick("day")} ${pick("hour")}:${pick("minute")}:${pick("second")}`;
}

export function formatBytesPair(downloaded: number | null, total: number | null): string {
  if (downloaded === null && total === null) {
    return "—";
  }
  const left = downloaded === null ? "—" : formatBytes(downloaded);
  const right = total === null ? "—" : formatBytes(total);
  return `${left} / ${right}`;
}

export function formatBytes(value: number): string {
  if (!Number.isFinite(value)) {
    return "—";
  }
  if (Math.abs(value) < 1024) {
    return `${Math.round(value)} B`;
  }
  const units = ["KiB", "MiB", "GiB", "TiB"];
  let n = value / 1024;
  let u = 0;
  while (n >= 1024 && u < units.length - 1) {
    n /= 1024;
    u += 1;
  }
  const digits = n >= 100 ? 0 : n >= 10 ? 1 : 2;
  const text = digits === 0 ? String(Math.round(n)) : n.toFixed(digits).replace(/\.0+$/, "").replace(/(\.[0-9]*?)0+$/, "$1");
  return `${text} ${units[u]}`;
}

function stringish(value: unknown): string {
  return typeof value === "string" ? value.trim() : value === undefined || value === null ? "" : String(value);
}

function numberish(value: unknown): number | null {
  if (typeof value === "number" && Number.isFinite(value)) {
    return value;
  }
  if (typeof value === "string" && value.trim() !== "" && Number.isFinite(Number(value))) {
    return Number(value);
  }
  return null;
}

export function loadingView(): ResourcePanelView {
  return { kind: "loading", message: RESOURCE_LOADING, rows: [] };
}

export function emptyView(): ResourcePanelView {
  return { kind: "empty", message: RESOURCE_EMPTY, rows: [] };
}

export function errorView(message: string): ResourcePanelView {
  return { kind: "error", message: message || "无法查询资源状态", rows: [] };
}

export function readyView(rows: ResourceSnapshotView[]): ResourcePanelView {
  return { kind: "ready", message: "", rows };
}

export function renderResourcePanel(host: HTMLElement, view: ResourcePanelView): void {
  host.replaceChildren();
  host.dataset.kind = view.kind;
  if (view.kind !== "ready") {
    const p = document.createElement("p");
    p.className = "resource-msg";
    p.textContent = view.message;
    host.append(p);
    return;
  }
  const list = document.createElement("ul");
  list.className = "resource-list";
  for (const row of view.rows) {
    const item = document.createElement("li");
    item.className = "resource-row";
    item.append(kv("集合", row.set), kv("状态", row.state), kv("最近记录", row.bytes), kv("时间", row.updatedAt));
    if (row.needsPrepare || row.state !== "ready") {
      const hint = document.createElement("p");
      hint.className = "resource-prepare-hint";
      const link = document.createElement("a");
      link.href = `/manage?set=${encodeURIComponent(row.set)}#manage-resources`;
      link.textContent = row.needsPrepare ? "去管理页确认准备" : "查看资源详情与处理提示";
      hint.append(link);
      item.append(hint);
    }
    list.append(item);
  }
  host.append(list);
}

function kv(key: string, value: string): HTMLElement {
  const wrap = document.createElement("span");
  wrap.className = "resource-kv";
  const dt = document.createElement("span");
  dt.className = "resource-k";
  dt.textContent = key;
  const dd = document.createElement("span");
  dd.className = "resource-v";
  dd.textContent = value;
  wrap.append(dt, dd);
  return wrap;
}
