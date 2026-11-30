import { HUB_ORDER } from "./hubs.ts";
import type { SceneHistoryLine, SceneSpectrumItem, SceneState, SceneTaskSummary } from "./types.ts";

export type HistoryMotion = {
  count: number;
  speed: number;
  trail: number;
  loop: boolean;
  hot: boolean;
  z: number;
};

export type SpectrumMotion = {
  count: number;
  speed: number;
  length: number;
  reach: number;
  bulge: number;
  hot: boolean;
};

export type LangevinMatrix = {
  D: number;
  T: number;
  k_on: number;
  k_off: number;
  gamma: number;
};

export type BusinessTarget = {
  key: string;
  kind: "hub" | "history" | "spectrum" | "well";
  id: string;
  strength: number;
};

function clamp01(value: number): number {
  return Math.max(0, Math.min(1, value));
}

export function hubStageFraction(hubId: string): number {
  const index = (HUB_ORDER as readonly string[]).indexOf(hubId);
  if (index < 0) {
    return 0;
  }
  return index / Math.max(1, HUB_ORDER.length - 1);
}

export function taskById(state: SceneState, taskId: string): SceneTaskSummary | null {
  if (state.current !== null && state.current.taskId === taskId) {
    return state.current;
  }
  return state.tasks.find((row) => row.taskId === taskId) ?? null;
}

function progress01(task: SceneTaskSummary | null, hubId: string): number {
  if (task !== null && typeof task.progress === "number" && Number.isFinite(task.progress)) {
    return clamp01(task.progress / 100);
  }
  return hubStageFraction(hubId);
}

export function historyMotion(row: SceneHistoryLine, task: SceneTaskSummary | null): HistoryMotion {
  const status = (task?.runStatus || row.runStatus || "").toLowerCase();
  const failed = row.kind === "err" || status === "failed" || (task !== null && task.errorCode !== 0 && task.errorMessage !== "");
  const running = status === "running" || row.kind === "wait";
  const queued = status === "queued";
  const done = status === "done" || row.kind === "ok";
  const progress = progress01(task, row.hubId);
  let speed = 0.08;
  if (failed) {
    speed = 0.06;
  } else if (queued) {
    speed = 0.08;
  } else if (running) {
    speed = 0.16 + 0.28 * progress;
  } else if (done) {
    speed = 0.1;
  }
  const active = row.current && (running || queued);
  return {
    count: active ? 3 : 1,
    speed,
    trail: active ? 0.08 : 0.05,
    loop: running || queued,
    hot: active || (row.current && !failed),
    z: active ? 0.12 : done ? 0.28 : 0.45,
  };
}

export function spectrumMotion(item: SceneSpectrumItem): SpectrumMotion {
  const weight = clamp01(item.weight);
  const plddt = item.scores.plddt;
  const score = typeof plddt === "number" && Number.isFinite(plddt) ? clamp01(plddt / 100) : weight;
  const drive = Math.max(weight, score);
  return {
    count: item.current ? 3 : 1,
    speed: 0.1 + 0.22 * drive + (item.current ? 0.06 : 0),
    length: 0.05 + 0.04 * drive + (item.current ? 0.03 : 0),
    reach: 0.35 + 0.65 * Math.max(0.12, drive),
    bulge: 0.06 + 0.08 * drive,
    hot: item.current,
  };
}

export function langevinMatrix(state: SceneState): LangevinMatrix {
  const progress = progress01(state.current, state.current ? latestHub(state, state.current.taskId) : "accepted");
  const running = state.metrics.running > 0 || state.mode === "running" ? 1 : 0;
  const queued = state.metrics.queued > 0 || state.mode === "queued" ? 1 : 0;
  const lit = state.hubs.filter((hub) => hub.lit || hub.kind === "wait").length;
  const T = 0.55 + 0.45 * running + 0.15 * queued + 0.25 * progress;
  const D = 160 + 280 * T;
  const k_on = 0.32 + 0.4 * (lit / Math.max(1, state.hubs.length)) + 0.15 * running;
  const k_off = 0.3 - 0.1 * running;
  return { D, T, k_on, k_off: Math.max(0.08, k_off), gamma: 3.2 };
}

function latestHub(state: SceneState, taskId: string): string {
  return state.history.find((row) => row.taskId === taskId)?.hubId || "accepted";
}

export function listBusinessTargets(state: SceneState): BusinessTarget[] {
  const targets: BusinessTarget[] = [];
  if (state.history.length === 0 && state.spectrum.length === 0 && state.hubs.every((hub) => !hub.lit)) {
    targets.push({ key: "well", kind: "well", id: "well", strength: 0.8 });
    return targets;
  }
  for (const hub of state.hubs) {
    const strength = hub.kind === "wait" ? 1.2 : hub.lit ? 0.9 : 0.25;
    targets.push({ key: `hub:${hub.id}`, kind: "hub", id: hub.id, strength });
  }
  for (const row of state.history) {
    const strength = row.current ? 1 : row.kind === "ok" ? 0.55 : 0.35;
    targets.push({ key: `history:${row.taskId}`, kind: "history", id: row.hubId, strength });
  }
  for (const item of state.spectrum) {
    targets.push({ key: `spectrum:${item.id}`, kind: "spectrum", id: item.id, strength: item.current ? 1 : Math.max(0.2, item.weight) });
  }
  return targets;
}

export function motionStateKey(state: SceneState): string {
  const tasks = state.tasks.map((row) => `${row.taskId}:${row.runStatus}:${row.progress ?? ""}`).join(",");
  const history = state.history.map((row) => `${row.taskId}:${row.runStatus}:${row.hubId}:${row.current}`).join(",");
  const spectrum = state.spectrum.map((item) => `${item.id}:${item.current}:${item.weight}`).join(",");
  const current = state.current ? `${state.current.taskId}:${state.current.runStatus}:${state.current.progress ?? ""}:${state.current.errorMessage}` : "";
  const sources = state.sources.map((item) => `${item.id}:${item.units}`).join(",");
  return `${state.mode}|${current}|${history}|${tasks}|${spectrum}|${sources}`;
}
