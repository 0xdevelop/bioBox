import { HUB_ORDER, hubIdFromFailedStep, failedStepPrefix } from "./hubs.ts";
import type { CubicPath, Geo, Point } from "./layout.ts";
import { hubPointById } from "./layout.ts";
import type { SceneSource, SceneState } from "./types.ts";

export type SourceMotion = {
  count: number;
  speed: number;
  trail: number;
  reach: number;
  loop: boolean;
  hot: boolean;
  fieldStrength: number;
};

export type LocatedOrigin = {
  key: string;
  id: string;
  x: number;
  y: number;
  strength: number;
};

function clamp01(value: number): number {
  return Math.max(0, Math.min(1, value));
}

function lipFallback(geo: Geo): Point {
  return { x: geo.cx + geo.r1, y: geo.cy };
}

export function materialDrive(units: number): number {
  return clamp01(Math.log2(1 + Math.max(1, units)) / 6);
}

export function flowDestinationHubId(state: SceneState): string {
  if (state.mode === "idle" || state.current === null) {
    return "";
  }
  const message = state.current.errorMessage;
  const failedHub = hubIdFromFailedStep(failedStepPrefix(message));
  if (state.mode === "done") {
    const failed = state.current.processStatus === "failed"
      || state.current.processStatus === "system_error"
      || state.current.processStatus === "cancelled"
      || (state.current.errorCode !== 0 && message !== "")
      || failedHub !== "";
    if (failed) {
      if (failedHub !== "") {
        return failedHub;
      }
      const marked = [...state.hubs].reverse().find((hub) => hub.kind === "err");
      if (marked !== undefined) {
        return marked.id;
      }
      return "cli_execution";
    }
    return "finished";
  }
  if (state.mode === "queued") {
    return "accepted";
  }
  const waiting = [...state.hubs].reverse().find((hub) => hub.kind === "wait");
  if (waiting !== undefined) {
    return waiting.id;
  }
  const lit = [...state.hubs].reverse().find((hub) => hub.lit);
  if (lit !== undefined) {
    return lit.id;
  }
  const progress = state.current.progress;
  if (typeof progress === "number" && Number.isFinite(progress)) {
    const index = Math.max(0, Math.min(HUB_ORDER.length - 1, Math.round((progress / 100) * (HUB_ORDER.length - 1))));
    return HUB_ORDER[index];
  }
  return "accepted";
}

export function sourcePoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const y = geo.h - 22;
  const left = Math.max(geo.insets.left + 28, 36);
  const rightLimit = Math.min(geo.w - geo.insets.right - 24, Math.max(left + 120, geo.cx + geo.hole * 0.9));
  const t = n === 1 ? 0.35 : index / (n - 1);
  return { x: left + (rightLimit - left) * t, y };
}

export function sourceConduit(geo: Geo, start: Point, dest: Point, index: number): CubicPath {
  const dx = dest.x - start.x;
  const dy = dest.y - start.y;
  const swing = (index % 3 - 1) * 14;
  return {
    a: { x: start.x, y: start.y - 4 },
    c1: { x: start.x + dx * 0.16 + swing, y: start.y + dy * 0.2 - 40 },
    c2: { x: dest.x - Math.max(20, Math.abs(dx) * 0.2), y: dest.y + Math.max(16, -dy * 0.08) + swing * 0.4 },
    b: dest,
  };
}

export function sourceConduitFor(geo: Geo, state: SceneState, index: number): CubicPath | null {
  if (index < 0 || index >= state.sources.length) {
    return null;
  }
  const destId = flowDestinationHubId(state);
  if (destId === "") {
    return null;
  }
  const start = sourcePoint(geo, index, state.sources.length);
  const dest = hubPointById(geo, state.hubs.length > 0 ? state.hubs : HUB_ORDER.map((id) => ({ id })), destId) ?? lipFallback(geo);
  return sourceConduit(geo, start, dest, index);
}

export function sourceMotion(source: SceneSource, state: SceneState): SourceMotion {
  const drive = materialDrive(source.units);
  const progress = state.current !== null && typeof state.current.progress === "number" && Number.isFinite(state.current.progress)
    ? clamp01(state.current.progress / 100)
    : 0;
  const failed = state.mode === "done" && (state.current?.processStatus === "failed"
    || state.current?.processStatus === "system_error"
    || state.current?.processStatus === "cancelled"
    || (state.current !== null && state.current.errorCode !== 0 && state.current.errorMessage !== "")
    || failedStepPrefix(state.current?.errorMessage ?? "") !== "");
  if (state.mode === "queued") {
    return {
      count: 1 + (drive > 0.45 ? 1 : 0),
      speed: 0.09 + 0.05 * drive,
      trail: 0.07,
      reach: 1,
      loop: true,
      hot: true,
      fieldStrength: 0.7 + 0.5 * drive,
    };
  }
  if (state.mode === "running") {
    return {
      count: 2 + (drive > 0.35 ? 1 : 0) + (drive > 0.7 ? 1 : 0),
      speed: 0.18 + 0.28 * progress + 0.08 * drive,
      trail: 0.09 + 0.03 * drive,
      reach: 1,
      loop: true,
      hot: true,
      fieldStrength: 0.9 + 0.7 * drive,
    };
  }
  if (state.mode === "done") {
    return {
      count: failed ? 1 : 2,
      speed: failed ? 0.05 : 0.11 + 0.06 * drive,
      trail: 0.06,
      reach: failed ? 0.92 : 1,
      loop: false,
      hot: !failed,
      fieldStrength: failed ? 0.35 : 0.8 + 0.4 * drive,
    };
  }
  return {
    count: 0,
    speed: 0,
    trail: 0,
    reach: 0,
    loop: false,
    hot: false,
    fieldStrength: 0,
  };
}

export function sourceFieldOrigins(geo: Geo, state: SceneState): LocatedOrigin[] {
  if (state.sources.length === 0 || flowDestinationHubId(state) === "") {
    return [];
  }
  return state.sources.map((source, index) => {
    const point = sourcePoint(geo, index, state.sources.length);
    return {
      key: `source:${source.id}`,
      id: source.id,
      x: point.x,
      y: point.y,
      strength: sourceMotion(source, state).fieldStrength,
    };
  });
}

export function wiringActive(state: SceneState): boolean {
  return state.sources.length > 0 && flowDestinationHubId(state) !== "";
}

// Field particles only exist while a current task is wired. Count follows
// sourceMotion (units + phase), not a fixed roaming cloud.
export function visionParticleBudget(state: SceneState): number {
  if (!wiringActive(state)) {
    return 0;
  }
  let n = 0;
  for (const source of state.sources) {
    n += sourceMotion(source, state).count * 3;
  }
  return Math.min(24, Math.max(0, n));
}
