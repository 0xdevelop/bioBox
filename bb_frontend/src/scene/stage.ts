import { scenePalette, type ScenePalette } from "./theme.ts";
import type { SceneHistoryLine, SceneState } from "./types.ts";
import {
  type CubicPath,
  type Geo,
  type Point,
  cubicPoint,
  historyLabelMaxX,
  historyPath,
  historyPoint,
  hubPoint,
  hubPointById,
  layoutGeometry,
  onVisibleArc,
  quadPoint,
  readHudSafeRect,
  readStageInsets,
  rectsOverlap,
  sampleCubic,
  strokeCubic,
  textBlockRect,
  wrapPi,
  type Rect,
} from "./layout.ts";
import { fitWrappedText } from "./wrap_text.ts";
import { createVisionWorld, executeEnabled, getAlgorithm, num, placeParticlesNearOrigins, projectPoint, resizeVisionWorld, setAlgorithmParams, type VisionWorld } from "./vision.ts";
import { historyMotion, langevinMatrix, listBusinessTargets, motionStateKey, spectrumMotion, taskById } from "./motion.ts";
import { flowDestinationHubId, sourceConduitFor, sourceFieldOrigins, sourceMotion, sourcePoint, visionParticleBudget, wiringActive } from "./source_link.ts";

export type NucleusLayout = { x: number; y: number; r: number; w: number; h: number };

const TAU = Math.PI * 2;
const WHEEL_SPIN = 0.32;

export type StageDebug = {
  hudSafe: Rect | null;
  cabinBoxes: Rect[];
  overlapArea: number;
};

export type StageHandle = {
  dispose: () => void;
  fps: () => number;
  nucleus: () => NucleusLayout;
  debug: () => StageDebug;
  setOnSelect: (fn: (path: string, taskId: string) => void) => void;
};

type HistoryFloater = { key: string; taskId: string; u: number; v: number; trail: number; hot: boolean; z: number; loop: boolean };
type SpectrumDash = { key: string; itemId: string; p: number; v: number; len: number; z: number; hot: boolean; reach: number };
type SourceFloater = { key: string; sourceId: string; u: number; v: number; trail: number; reach: number; hot: boolean; loop: boolean; z: number };
type Packet = CubicPath & { start: number };

export function mountSceneStage(canvas: HTMLCanvasElement, getState: () => SceneState, hooks?: { syncLayout?: () => void }): StageHandle {
  const host = canvas.parentElement;
  if (host === null) {
    throw new Error("scene canvas needs a host");
  }
  let frame = 0;
  let disposed = false;
  let last = 0;
  let spin = 0;
  let fpsEma = 0;
  let framesInWindow = 0;
  let windowStart = 0;
  let displayedFps = 0;
  let prevHubKey = "";
  const packets: Packet[] = [];
  const historyFloaters: HistoryFloater[] = [];
  const spectrumDashes: SpectrumDash[] = [];
  const sourceFloaters: SourceFloater[] = [];
  let floaterKey = "";
  let sourcePlaceKey = "";
  const world = createVisionWorld(1, 1, 0);
  let layout: NucleusLayout = { x: 0, y: 0, r: 80, w: 1, h: 1 };
  let onSelect: ((path: string, taskId: string) => void) | null = null;
  const hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }> = [];
  let lastFlow = 0;
  let layer: HTMLCanvasElement | null = null;
  let layerKey = "";
  let lastHudSafe: Rect | null = null;
  let lastCabinBoxes: Rect[] = [];
  let lastOverlapArea = 0;

  const paint = (now: number) => {
    if (disposed) {
      return;
    }
    frame = requestAnimationFrame(paint);
    if (document.hidden) {
      last = 0;
      return;
    }
    const ctx = canvas.getContext("2d");
    if (ctx === null) {
      return;
    }
    const bounds = host.getBoundingClientRect();
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const w = Math.max(1, Math.floor(bounds.width));
    const h = Math.max(1, Math.floor(bounds.height));
    const tw = Math.round(w * dpr);
    const th = Math.round(h * dpr);
    if (canvas.width !== tw || canvas.height !== th) {
      canvas.width = tw;
      canvas.height = th;
    }
    canvas.style.width = `${w}px`;
    canvas.style.height = `${h}px`;
    if (last === 0) {
      last = now;
      windowStart = now;
    }
    const dt = Math.min(0.05, (now - last) / 1000);
    last = now;
    framesInWindow += 1;
    if (now - windowStart >= 500) {
      displayedFps = (framesInWindow * 1000) / Math.max(1, now - windowStart);
      fpsEma = fpsEma === 0 ? displayedFps : fpsEma * 0.7 + displayedFps * 0.3;
      framesInWindow = 0;
      windowStart = now;
    }
    const state = getState();
    const P = scenePalette(state.theme);
    hooks?.syncLayout?.();
    void host.offsetHeight;
    const hudSafe = readHudSafeRect(host);
    const geo = layoutGeometry(w, h, readStageInsets(host));
    lastHudSafe = hudSafe;
    layout = { x: geo.nucleusX, y: geo.nucleusY, r: geo.nucleusR, w, h };

    const hubKey = state.hubs.map((hub) => `${hub.id}:${hub.lit}:${hub.kind}`).join("|");
    if (hubKey !== prevHubKey) {
      if (prevHubKey !== "") {
        spawnPackets(geo, state, packets, now, true);
      }
      prevHubKey = hubKey;
    }
    if (state.mode === "running" && now - lastFlow > 220) {
      spawnPackets(geo, state, packets, now, false);
      lastFlow = now;
    }

    spin += dt * WHEEL_SPIN;
    syncMotion(state, historyFloaters, spectrumDashes, floaterKey);
    syncSourceFloaters(state, sourceFloaters, floaterKey);
    floaterKey = motionKey(state);
    advanceMotion(historyFloaters, spectrumDashes, dt);
    advanceSourceFloaters(sourceFloaters, dt);
    const budget = visionParticleBudget(state);
    resizeVisionWorld(world, w, h, budget);
    const located = locateBusinessTargets(geo, state);
    const origins = sourceFieldOrigins(geo, state);
    const placeKey = `${floaterKey}|${w}x${h}|${budget}`;
    if (budget > 0 && origins.length > 0 && placeKey !== sourcePlaceKey) {
      const destId = flowDestinationHubId(state);
      placeParticlesNearOrigins(world, origins, destId !== "" ? `hub:${destId}` : "well");
      sourcePlaceKey = placeKey;
    } else if (budget === 0 || origins.length === 0) {
      sourcePlaceKey = "";
    }
    if (budget > 0) {
      const matrix = langevinMatrix(state);
      setAlgorithmParams("langevin_brown", matrix);
      executeEnabled({ dt, geo, sources: origins, world, targets: located });
    }

    const cacheKey = `${w}x${h}x${dpr}x${P.name}x${geo.insets.top}`;
    if (layerKey !== cacheKey || layer === null) {
      layer = buildStaticLayer(w, h, dpr, P, geo);
      layerKey = cacheKey;
    }

    ctx.setTransform(1, 0, 0, 1, 0, 0);
    ctx.globalAlpha = 1;
    ctx.globalCompositeOperation = "source-over";
    ctx.fillStyle = P.bg;
    ctx.fillRect(0, 0, tw, th);
    ctx.globalAlpha = 1;
    ctx.drawImage(layer, 0, 0);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    drawVignette(ctx, P, geo);
    hits.length = 0;
    drawSourcesAndHubs(ctx, P, geo, state, now, hits);
    drawSourceWiring(ctx, P, geo, state, sourceFloaters, hits);
    drawHistoryFloaters(ctx, P, geo, state, historyFloaters);
    const bandDebug = drawWheel(ctx, P, geo, state, spin, hudSafe);
    lastCabinBoxes = bandDebug.cabinBoxes;
    lastOverlapArea = bandDebug.overlapArea;
    host.dataset.overlapArea = String(bandDebug.overlapArea);
    host.dataset.hudSafe = hudSafe === null ? "" : [hudSafe.x, hudSafe.y, hudSafe.w, hudSafe.h].map((n) => n.toFixed(1)).join(",");

    drawVisionParticles(ctx, P, geo, world);
    drawSpectrum(ctx, P, geo, state, spin, spectrumDashes, hits);
    drawPackets(ctx, P, packets, now);
    if (state.idle) {
      drawIdleMark(ctx, P, geo);
    }
  };

  canvas.addEventListener("click", (event) => {
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    for (let i = hits.length - 1; i >= 0; i -= 1) {
      const hit = hits[i];
      if (x >= hit.x && x <= hit.x + hit.w && y >= hit.y && y <= hit.y + hit.h) {
        onSelect?.(hit.path, hit.taskId);
        return;
      }
    }
  });
  canvas.addEventListener("mousemove", (event) => {
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    let hint = "";
    for (let i = hits.length - 1; i >= 0; i -= 1) {
      const hit = hits[i];
      if (x >= hit.x && x <= hit.x + hit.w && y >= hit.y && y <= hit.y + hit.h) {
        hint = hit.hint;
        break;
      }
    }
    canvas.title = hint;
  });

  frame = requestAnimationFrame(paint);
  return {
    dispose() {
      if (disposed) {
        return;
      }
      disposed = true;
      cancelAnimationFrame(frame);
    },
    fps: () => Math.round(fpsEma || displayedFps),
    nucleus: () => layout,
    debug: () => ({ hudSafe: lastHudSafe, cabinBoxes: lastCabinBoxes, overlapArea: lastOverlapArea }),
    setOnSelect(fn) {
      onSelect = fn;
    },
  };
}

function motionKey(state: SceneState): string {
  return motionStateKey(state);
}

function syncMotion(state: SceneState, historyFloaters: HistoryFloater[], spectrumDashes: SpectrumDash[], prevKey: string): void {
  const keepFloat = new Map(historyFloaters.map((row) => [row.key, row]));
  const keepDash = new Map(spectrumDashes.map((row) => [row.key, row]));
  const unchanged = motionKey(state) === prevKey && historyFloaters.length + spectrumDashes.length > 0;
  if (unchanged) {
    for (const row of historyFloaters) {
      const hist = state.history.find((item) => item.taskId === row.taskId);
      if (hist === undefined) {
        continue;
      }
      const mot = historyMotion(hist, taskById(state, hist.taskId));
      row.v = mot.speed;
      row.trail = mot.trail;
      row.hot = mot.hot;
      row.z = mot.z;
      row.loop = mot.loop;
    }
    for (const row of spectrumDashes) {
      const item = state.spectrum.find((entry) => entry.id === row.itemId);
      if (item === undefined) {
        continue;
      }
      const mot = spectrumMotion(item);
      row.v = mot.speed;
      row.len = mot.length;
      row.hot = mot.hot;
      row.reach = mot.reach;
    }
    return;
  }
  historyFloaters.length = 0;
  for (const row of state.history) {
    const mot = historyMotion(row, taskById(state, row.taskId));
    for (let i = 0; i < mot.count; i += 1) {
      const key = `${row.taskId}:${i}`;
      const prev = keepFloat.get(key);
      historyFloaters.push({
        key,
        taskId: row.taskId,
        u: prev?.u ?? (mot.count === 1 ? 0 : i / mot.count),
        v: mot.speed,
        trail: mot.trail,
        hot: mot.hot,
        z: mot.z,
        loop: mot.loop,
      });
    }
  }
  spectrumDashes.length = 0;
  for (const item of state.spectrum) {
    const mot = spectrumMotion(item);
    for (let i = 0; i < mot.count; i += 1) {
      const key = `${item.id}:${i}`;
      const prev = keepDash.get(key);
      spectrumDashes.push({
        key,
        itemId: item.id,
        p: prev?.p ?? (mot.count === 1 ? 0 : i / mot.count),
        v: mot.speed,
        len: mot.length,
        z: 0.25,
        hot: mot.hot,
        reach: mot.reach,
      });
    }
  }
}

function advanceMotion(historyFloaters: HistoryFloater[], spectrumDashes: SpectrumDash[], dt: number): void {
  for (const row of historyFloaters) {
    const next = row.u + row.v * dt;
    row.u = row.loop ? next % 1 : Math.min(1, next);
  }
  for (const row of spectrumDashes) {
    row.p = (row.p + row.v * dt) % 1;
  }
}


function depthAlpha(z: number, base: number): number {
  return base * (1 - 0.62 * Math.max(0, Math.min(1, z)));
}

function depthBlur(z: number): number {
  const t = Math.max(0, Math.min(1, z));
  return t * t * 2.4;
}

function depthWidth(z: number, base: number): number {
  return base * (1 - 0.4 * Math.max(0, Math.min(1, z)));
}

function conduitFor(geo: Geo, row: SceneHistoryLine, index: number, total: number, hubs: { id: string }[]): CubicPath {
  const start = historyPoint(geo, index, total);
  const dest = hubPointById(geo, hubs, row.hubId) ?? { x: lipFallback(geo), y: geo.cy };
  return historyPath(geo, dest, start, index);
}

function lipFallback(geo: Geo): number {
  return geo.cx + geo.r1;
}

function locateBusinessTargets(geo: Geo, state: SceneState): Array<{ key: string; x: number; y: number; strength: number }> {
  const found: Array<{ key: string; x: number; y: number; strength: number }> = [];
  for (const target of listBusinessTargets(state)) {
    let point = { x: geo.nucleusX, y: geo.nucleusY };
    if (target.kind === "hub" || target.kind === "history") {
      point = hubPointById(geo, state.hubs, target.id) ?? { x: lipFallback(geo), y: geo.cy };
    } else if (target.kind === "spectrum") {
      const index = state.spectrum.findIndex((item) => item.id === target.id);
      if (index >= 0) {
        const item = state.spectrum[index];
        const spread = Math.min(geo.visOuter * 2 - 0.08, 1.35);
        const t = state.spectrum.length === 1 ? 0 : (index / (state.spectrum.length - 1)) * 2 - 1;
        const a = wrapPi(t * (spread / 2));
        const mot = spectrumMotion(item);
        const reach = Math.max(60, (geo.w - 10 - (geo.cx + Math.cos(a) * geo.r2))) * mot.reach;
        point = {
          x: geo.cx + Math.cos(a) * (geo.r2 + reach * 0.65),
          y: geo.cy + Math.sin(a) * (geo.r2 + reach * 0.65),
        };
      }
    }
    found.push({ key: target.key, x: point.x, y: point.y, strength: target.strength });
  }
  if (found.length === 0) {
    found.push({ key: "well", x: geo.nucleusX, y: geo.nucleusY, strength: 0.8 });
  }
  return found;
}

function buildStaticLayer(w: number, h: number, dpr: number, P: ScenePalette, geo: Geo): HTMLCanvasElement {
  const cv = document.createElement("canvas");
  cv.width = Math.round(w * dpr);
  cv.height = Math.round(h * dpr);
  const ctx = cv.getContext("2d");
  if (ctx === null) {
    return cv;
  }
  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
  ctx.strokeStyle = P.hair;
  ctx.lineWidth = 1;
  ctx.globalAlpha = P.dark ? 0.32 : 0.5;
  const step = 28;
  ctx.beginPath();
  for (let x = 0; x <= w; x += step) {
    ctx.moveTo(x + 0.5, 0);
    ctx.lineTo(x + 0.5, h);
  }
  for (let y = 0; y <= h; y += step) {
    ctx.moveTo(0, y + 0.5);
    ctx.lineTo(w, y + 0.5);
  }
  ctx.stroke();
  const fade = ctx.createRadialGradient(geo.nucleusX, geo.cy, geo.hole * 0.4, geo.cx, geo.cy, Math.max(w, h));
  fade.addColorStop(0, "rgba(0,0,0,0)");
  fade.addColorStop(0.55, "rgba(0,0,0,0)");
  fade.addColorStop(1, P.dark ? "rgba(3,6,5,0.35)" : "rgba(20,20,16,0.16)");
  ctx.globalAlpha = 1;
  ctx.fillStyle = fade;
  ctx.fillRect(0, 0, w, h);
  return cv;
}

function drawVignette(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo): void {
  const grd = ctx.createRadialGradient(geo.nucleusX, geo.cy, geo.hole * 0.45, geo.cx, geo.cy, Math.max(geo.w, geo.h) * 0.85);
  grd.addColorStop(0, "rgba(0,0,0,0)");
  grd.addColorStop(0.58, "rgba(0,0,0,0)");
  grd.addColorStop(1, P.dark ? "rgba(0,0,0,0.42)" : "rgba(20,20,16,0.18)");
  ctx.fillStyle = grd;
  ctx.globalAlpha = 1;
  ctx.fillRect(0, 0, geo.w, geo.h);
}

function drawVisionParticles(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, world: VisionWorld): void {
  const depth = getAlgorithm("depth_project");
  const focal = num(depth?.params ?? {}, "focal", 1.15);
  const origin = { x: geo.nucleusX, y: geo.cy };
  ctx.save();
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const p of world.particles) {
    const q = projectPoint(p.x, p.y, p.z, origin, focal);
    const z = Math.max(0, Math.min(1, q.z));
    const radius = depthWidth(z, 1.15) * q.scale * (1 + 0.35 * p.bound);
    ctx.fillStyle = P.hot;
    ctx.globalAlpha = depthAlpha(z, 0.18 + 0.16 * p.life);
    ctx.beginPath();
    ctx.arc(q.x, q.y, radius + 1.1, 0, TAU);
    ctx.fill();
    ctx.globalAlpha = depthAlpha(z, 0.42 + 0.28 * p.life);
    ctx.beginPath();
    ctx.arc(q.x, q.y, radius, 0, TAU);
    ctx.fill();
  }
  ctx.restore();
}

function drawSourcesAndHubs(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  now: number,
  hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }>,
): void {
  const history = state.history;
  const hubs = state.hubs;
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  ctx.textBaseline = "middle";
  for (let i = 0; i < history.length; i += 1) {
    const row = history[i];
    const s = historyPoint(geo, i, history.length);
    const path = conduitFor(geo, row, i, history.length, hubs);
    const color = row.kind === "err" ? P.err : row.kind === "wait" ? P.wait : row.kind === "ok" ? P.hot : P.line;
    ctx.strokeStyle = color;
    ctx.globalAlpha = row.current ? 0.16 : 0.06;
    ctx.lineWidth = row.current ? 4.2 : 2.4;
    ctx.beginPath();
    strokeCubic(ctx, path);
    ctx.stroke();
    ctx.globalAlpha = row.current ? 0.5 : 0.16;
    ctx.lineWidth = row.current ? 1.35 : 0.8;
    ctx.beginPath();
    strokeCubic(ctx, path);
    ctx.stroke();
    ctx.globalAlpha = row.current ? 1 : 0.7;
    ctx.fillStyle = P.bg;
    ctx.beginPath();
    ctx.arc(s.x, s.y, row.current ? 3.4 : 2.3, 0, TAU);
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1;
    ctx.stroke();
    ctx.textAlign = "left";
    ctx.textBaseline = "middle";
    const maxX = historyLabelMaxX(geo);
    const tagWidth = Math.max(36, maxX - (s.x + 8));
    const fitted = fitWrappedText((size, value) => {
      ctx.font = `${row.current ? 700 : 500} ${size}px ${P.font}`;
      return ctx.measureText(value).width;
    }, row.label, { width: tagWidth, height: 28 }, { maxFont: 10, minFont: 8, lineHeight: 1.1, maxLines: 2 });
    const lh = fitted.fontSize * 1.1;
    const textH = Math.max(fitted.fontSize, (fitted.lines.length - 1) * lh + fitted.fontSize);
    const plateW = Math.min(tagWidth, Math.max(...fitted.lines.map((line) => line.width), 12)) + 8;
    const plateX = s.x + 6;
    const plateY = s.y - textH / 2 - 2;
    ctx.globalAlpha = row.current ? 0.88 : 0.72;
    ctx.fillStyle = P.dark ? "rgba(6,16,12,0.82)" : "rgba(246,245,241,0.86)";
    ctx.beginPath();
    ctx.roundRect?.(plateX, plateY, plateW, textH + 4, 2);
    if (typeof ctx.roundRect !== "function") {
      ctx.rect(plateX, plateY, plateW, textH + 4);
    }
    ctx.fill();
    ctx.globalAlpha = 1;
    ctx.fillStyle = row.current ? P.hi : P.text;
    ctx.font = `${row.current ? 700 : 500} ${fitted.fontSize}px ${P.font}`;
    const textTop = s.y - ((fitted.lines.length - 1) * lh) / 2;
    for (let line = 0; line < fitted.lines.length; line += 1) {
      ctx.fillText(fitted.lines[line].text, s.x + 10, textTop + line * lh);
    }
    hits.push({ path: "", taskId: row.taskId, hint: `${row.method} ${row.runStatus} ${row.processStatus}`.trim(), x: plateX, y: plateY, w: plateW, h: textH + 4 });
  }
  const pulse = 0.5 + 0.5 * Math.sin(now / 220);
  for (let i = 0; i < hubs.length; i += 1) {
    const pt = hubPoint(geo, i, hubs.length);
    const hub = hubs[i];
    const color = hub.kind === "err" ? P.err : hub.kind === "wait" ? P.wait : hub.lit ? P.hot : P.dim;
    const inward = { x: geo.cx + (pt.x - geo.cx) * 0.55, y: geo.cy + (pt.y - geo.cy) * 0.55 };
    const bend = { x: (pt.x + inward.x) / 2 + (pt.y - geo.cy) * 0.14, y: (pt.y + inward.y) / 2 - (pt.x - geo.cx) * 0.14 };
    ctx.globalAlpha = 0.4;
    ctx.strokeStyle = color;
    ctx.lineWidth = 1.1;
    ctx.beginPath();
    ctx.moveTo(pt.x, pt.y);
    ctx.quadraticCurveTo(bend.x, bend.y, inward.x, inward.y);
    ctx.stroke();
    ctx.globalAlpha = 1;
    ctx.beginPath();
    ctx.arc(pt.x, pt.y, hub.lit ? 7 : 4.5, 0, TAU);
    ctx.fillStyle = P.bg;
    ctx.fill();
    ctx.lineWidth = hub.lit ? 2 : 1;
    ctx.strokeStyle = color;
    ctx.stroke();
    if (hub.kind === "wait") {
      ctx.beginPath();
      ctx.arc(pt.x, pt.y, 10 + pulse * 7, 0, TAU);
      ctx.globalAlpha = 0.28 + pulse * 0.45;
      ctx.stroke();
      ctx.globalAlpha = 1;
    }
    ctx.lineWidth = 1;
    ctx.fillStyle = color;
    ctx.font = `700 11px ${P.font}`;
    ctx.textAlign = pt.x < geo.nucleusX ? "right" : "left";
    const labelX = pt.x < geo.nucleusX ? pt.x - 12 : pt.x + 12;
    ctx.textBaseline = "middle";
    ctx.fillText(hub.title, labelX, pt.y);
    if (hub.detail !== "" && hub.lit) {
      ctx.font = `400 9px ${P.font}`;
      ctx.fillStyle = P.mute;
      ctx.fillText(hub.detail.slice(0, 22), labelX, pt.y + 11);
    }
    const titleW = ctx.measureText(hub.title).width;
    const hx = pt.x < geo.nucleusX ? labelX - titleW : labelX;
    hits.push({ path: "", taskId: "", hint: hub.hint, x: hx - 4, y: pt.y - 10, w: titleW + 12, h: 22 });
  }
}

function drawHistoryFloaters(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  floaters: HistoryFloater[],
): void {
  const indexById = new Map(state.history.map((row, index) => [row.taskId, index] as const));
  ctx.save();
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const floater of floaters) {
    const taskId = floater.key.split(":")[0];
    const index = indexById.get(taskId);
    if (index === undefined) {
      continue;
    }
    const row = state.history[index];
    const path = conduitFor(geo, row, index, state.history.length, state.hubs);
    const fromU = Math.max(0, floater.u - floater.trail);
    const samples = sampleCubic(path, fromU, floater.u, 8);
    const to = samples[samples.length - 1];
    const fcol = floater.hot ? P.hi : P.hot;
    const fa = depthAlpha(floater.z, floater.hot ? 0.95 : 0.4);
    const fw = depthWidth(floater.z, floater.hot ? 2.6 : 1.4);
    ctx.strokeStyle = fcol;
    ctx.globalAlpha = fa * 0.32;
    ctx.lineWidth = fw + depthBlur(floater.z) * 2.2 + 1.6;
    strokeSamples(ctx, samples);
    ctx.globalAlpha = fa;
    ctx.lineWidth = fw;
    strokeSamples(ctx, samples);
    ctx.fillStyle = floater.hot ? P.hi : P.hot;
    ctx.beginPath();
    ctx.arc(to.x, to.y, depthWidth(floater.z, floater.hot ? 2.8 : 1.7), 0, TAU);
    ctx.fill();
  }
  ctx.restore();
}

function syncSourceFloaters(state: SceneState, rows: SourceFloater[], prevKey: string): void {
  const kept = new Map(rows.map((row) => [row.key, row]));
  const unchanged = motionKey(state) === prevKey && rows.length > 0;
  if (unchanged) {
    for (const row of rows) {
      const source = state.sources.find((item) => item.id === row.sourceId);
      if (source === undefined) {
        continue;
      }
      const mot = sourceMotion(source, state);
      row.v = mot.speed;
      row.trail = mot.trail;
      row.reach = mot.reach;
      row.hot = mot.hot;
      row.loop = mot.loop;
      row.z = mot.hot ? 0.12 + 0.22 * row.u : 0.34;
    }
    return;
  }
  rows.length = 0;
  if (!wiringActive(state)) {
    return;
  }
  for (const source of state.sources) {
    const mot = sourceMotion(source, state);
    for (let n = 0; n < mot.count; n += 1) {
      const key = `${source.id}:${n}`;
      const prev = kept.get(key);
      const start = prev?.u ?? (n / Math.max(1, mot.count)) * 0.45;
      rows.push({
        key,
        sourceId: source.id,
        u: start,
        v: mot.speed,
        trail: mot.trail,
        reach: mot.reach,
        hot: mot.hot,
        loop: mot.loop,
        z: mot.hot ? 0.12 + 0.22 * start : 0.34,
      });
    }
  }
}

function advanceSourceFloaters(rows: SourceFloater[], dt: number): void {
  for (const row of rows) {
    if (row.loop) {
      row.u = (row.u + row.v * dt) % 1;
      if (row.u > row.reach) {
        row.u = row.u % Math.max(0.001, row.reach);
      }
    } else if (row.u < row.reach) {
      row.u = Math.min(row.reach, row.u + row.v * dt);
    }
    row.z = row.hot ? 0.12 + 0.22 * row.u : 0.34;
  }
}

function drawSourceWiring(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  floaters: SourceFloater[],
  hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }>,
): void {
  if (!wiringActive(state)) {
    return;
  }
  ctx.save();
  ctx.lineCap = "round";
  ctx.lineJoin = "round";
  const destFailed = state.hubs.some((hub) => hub.kind === "err") || (state.current !== null && (state.current.processStatus === "failed" || state.current.processStatus === "system_error" || state.current.errorCode !== 0));
  const color = destFailed ? P.err : state.mode === "queued" ? P.wait : P.hot;
  for (let i = 0; i < state.sources.length; i += 1) {
    const source = state.sources[i];
    const start = sourcePoint(geo, i, state.sources.length);
    const path = sourceConduitFor(geo, state, i);
    if (path === null) {
      continue;
    }
    ctx.strokeStyle = color;
    ctx.globalAlpha = 0.35;
    ctx.lineWidth = 1.2;
    ctx.beginPath();
    ctx.moveTo(start.x, geo.h);
    ctx.lineTo(start.x, start.y);
    ctx.stroke();
    ctx.globalAlpha = 0.2;
    ctx.lineWidth = 4.4;
    ctx.beginPath();
    strokeCubic(ctx, path);
    ctx.stroke();
    ctx.globalAlpha = 0.72;
    ctx.lineWidth = 1.5;
    ctx.setLineDash([5, 5]);
    ctx.beginPath();
    strokeCubic(ctx, path);
    ctx.stroke();
    ctx.setLineDash([]);
    ctx.globalAlpha = 1;
    ctx.fillStyle = P.bg;
    ctx.beginPath();
    ctx.arc(start.x, start.y, 6, 0, TAU);
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1.6;
    ctx.stroke();
    ctx.fillStyle = color;
    ctx.beginPath();
    ctx.arc(start.x, start.y, 2.2, 0, TAU);
    ctx.fill();
    ctx.font = `700 11px ${P.font}`;
    ctx.textAlign = "left";
    ctx.textBaseline = "bottom";
    ctx.fillStyle = P.hi;
    const title = source.label !== "" ? source.label : source.kind;
    ctx.fillText(title, start.x + 10, start.y - 2);
    ctx.font = `400 9px ${P.font}`;
    ctx.fillStyle = P.mute;
    const detail = source.detail !== "" ? source.detail : `${source.units} u`;
    ctx.fillText(detail, start.x + 10, start.y + 11);
    const labelW = Math.max(ctx.measureText(title).width, ctx.measureText(detail).width);
    hits.push({
      path: "",
      taskId: state.current?.taskId ?? "",
      hint: `source ${title} ${detail}`.trim(),
      x: start.x - 8,
      y: start.y - 16,
      w: labelW + 24,
      h: 28,
    });
  }
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  const indexById = new Map(state.sources.map((row, index) => [row.id, index] as const));
  for (const floater of floaters) {
    const index = indexById.get(floater.sourceId);
    if (index === undefined) {
      continue;
    }
    const path = sourceConduitFor(geo, state, index);
    if (path === null) {
      continue;
    }
    const fromU = Math.max(0, floater.u - floater.trail);
    const samples = sampleCubic(path, fromU, floater.u, 10);
    if (samples.length === 0) {
      continue;
    }
    const to = samples[samples.length - 1];
    const fa = depthAlpha(floater.z, floater.hot ? 0.95 : 0.55);
    const fw = depthWidth(floater.z, floater.hot ? 2.8 : 1.8);
    ctx.strokeStyle = floater.hot ? P.hi : color;
    ctx.globalAlpha = fa * 0.35;
    ctx.lineWidth = fw + depthBlur(floater.z) * 2.2 + 1.6;
    strokeSamples(ctx, samples);
    ctx.globalAlpha = fa;
    ctx.lineWidth = fw;
    strokeSamples(ctx, samples);
    ctx.fillStyle = floater.hot ? P.hi : color;
    ctx.beginPath();
    ctx.arc(to.x, to.y, depthWidth(floater.z, floater.hot ? 3.2 : 2.2), 0, TAU);
    ctx.fill();
  }
  ctx.restore();
}

function strokeSamples(ctx: CanvasRenderingContext2D, samples: Point[]): void {
  if (samples.length === 0) {
    return;
  }
  ctx.beginPath();
  ctx.moveTo(samples[0].x, samples[0].y);
  for (let i = 1; i < samples.length; i += 1) {
    ctx.lineTo(samples[i].x, samples[i].y);
  }
  ctx.stroke();
}

function drawWheel(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, state: SceneState, spin: number, hudSafe: Rect | null): { cabinBoxes: Rect[]; overlapArea: number } {
  const vis = geo.visOuter;
  const innerVis = geo.visInner;
  ctx.save();
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r2, -vis, vis);
  ctx.arc(geo.cx, geo.cy, geo.r1, vis, -vis, true);
  ctx.closePath();
  const bandFill = ctx.createRadialGradient(geo.cx, geo.cy, geo.r1, geo.cx, geo.cy, geo.r2);
  bandFill.addColorStop(0, P.dark ? "rgba(8,28,20,0.88)" : "rgba(228,226,218,0.9)");
  bandFill.addColorStop(1, P.dark ? "rgba(4,16,12,0.55)" : "rgba(236,235,228,0.7)");
  ctx.fillStyle = bandFill;
  ctx.globalAlpha = 1;
  ctx.fill();

  ctx.strokeStyle = P.line;
  ctx.globalAlpha = P.dark ? 0.2 : 0.16;
  ctx.lineWidth = 5;
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r2, -vis, vis);
  ctx.stroke();
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r1, -innerVis, innerVis);
  ctx.stroke();
  ctx.globalAlpha = P.dark ? 0.95 : 0.85;
  ctx.lineWidth = 1.2;
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r1, -innerVis, innerVis);
  ctx.stroke();
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r2, -vis, vis);
  ctx.stroke();
  ctx.globalAlpha = 0.28;
  ctx.lineWidth = 0.7;
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, (geo.r1 + geo.r2) / 2, -vis, vis);
  ctx.stroke();

  ctx.strokeStyle = P.line;
  ctx.lineWidth = 1;
  ctx.beginPath();
  const innerStep = TAU / 96;
  for (let i = 0; i < 96; i += 1) {
    const a = i * innerStep + spin;
    if (!onVisibleArc(geo, a, geo.r1 + 8, 8)) {
      continue;
    }
    const far = i % 8 === 0 ? 0.22 : 0.45;
    const ri = geo.r1 + 2;
    const ro = geo.r1 + (i % 8 === 0 ? 14 : 7);
    ctx.globalAlpha = depthAlpha(far, 0.78);
    ctx.moveTo(geo.cx + Math.cos(a) * ri, geo.cy + Math.sin(a) * ri);
    ctx.lineTo(geo.cx + Math.cos(a) * ro, geo.cy + Math.sin(a) * ro);
  }
  ctx.globalAlpha = 0.72;
  ctx.stroke();

  ctx.beginPath();
  const outerStep = TAU / 72;
  for (let i = 0; i < 72; i += 1) {
    const a = i * outerStep + spin;
    if (!onVisibleArc(geo, a, geo.r2 + 8, 10)) {
      continue;
    }
    const inner = geo.r2 + (i % 6 === 0 ? 8 : 3);
    const outer = geo.r2 + (i % 6 === 0 ? 16 : 8);
    ctx.moveTo(geo.cx + Math.cos(a) * inner, geo.cy + Math.sin(a) * inner);
    ctx.lineTo(geo.cx + Math.cos(a) * outer, geo.cy + Math.sin(a) * outer);
  }
  ctx.strokeStyle = P.dim;
  ctx.globalAlpha = depthAlpha(0.7, 0.7);
  ctx.stroke();

  const sweep = wrapPi(spin * 1.7);
  if (Math.abs(sweep) < vis) {
    ctx.save();
    ctx.beginPath();
    ctx.arc(geo.cx, geo.cy, geo.r2 - 1, sweep - 0.18, sweep + 0.02);
    ctx.arc(geo.cx, geo.cy, geo.r1 + 1, sweep + 0.02, sweep - 0.18, true);
    ctx.closePath();
    const glow = ctx.createRadialGradient(geo.cx, geo.cy, geo.r1, geo.cx, geo.cy, geo.r2);
    glow.addColorStop(0, "rgba(61,255,166,0)");
    glow.addColorStop(0.6, P.dark ? "rgba(61,255,166,0.07)" : "rgba(20,20,16,0.05)");
    glow.addColorStop(1, "rgba(61,255,166,0)");
    ctx.fillStyle = glow;
    ctx.globalAlpha = 1;
    ctx.fill();
    ctx.restore();
  }

  const bandDebug = drawBandLabels(ctx, P, geo, state, spin, hudSafe);
  ctx.restore();

  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.hole, 0, TAU);
  ctx.fillStyle = P.dark ? "rgba(3,6,5,0.88)" : "rgba(238,237,232,0.9)";
  ctx.fill();
  ctx.save();
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.hole, -innerVis, innerVis);
  ctx.strokeStyle = P.hot;
  ctx.globalAlpha = 0.55;
  ctx.lineWidth = 1.5;
  ctx.stroke();
  ctx.restore();
  ctx.globalAlpha = 1;
  return bandDebug;
}

function drawBandLabels(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, state: SceneState, spin: number, hudSafe: Rect | null): { cabinBoxes: Rect[]; overlapArea: number } {
  const raw = state.bandLines.filter((line) => line !== "" && !(state.idle && line === "IDLE"));
  const unique: string[] = [];
  for (const line of raw) {
    if (!unique.includes(line)) {
      unique.push(line);
    }
  }
  const tracks = 3;
  const aspect = geo.w / Math.max(1, geo.h);
  const band = geo.r2 - geo.r1;
  const cabinBoxes: Rect[] = [];
  let overlapArea = 0;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillStyle = P.text;
  for (let track = 0; track < tracks; track += 1) {
    const mid = geo.r1 + band * (0.26 + track * 0.26);
    const tokens = unique.filter((_, i) => i % tracks === track);
    if (tokens.length === 0) {
      continue;
    }
    const z = 0.18 + track * 0.16;
    const maxLines = aspect < 1.15 ? 3 : aspect < 1.6 ? 2 : 2;
    const boxH = Math.max(18, band * 0.36);
    const boxW = Math.max(48, mid * 0.85 * (TAU / Math.max(tokens.length, 1)) * 0.62);
    const maxFont = Math.max(10, Math.min(22, Math.floor(boxH * 0.48)));
    const minFont = Math.max(8, Math.min(maxFont, Math.floor(boxH * 0.26)));
    for (let i = 0; i < tokens.length; i += 1) {
      const a = ((i + 0.5) / tokens.length) * TAU + track * 0.21 + spin;
      if (!onVisibleArc(geo, a, mid, 8)) {
        continue;
      }
      const x = geo.cx + Math.cos(a) * mid;
      const y = geo.cy + Math.sin(a) * mid;
      const fitted = fitWrappedText((size, value) => {
        ctx.font = `500 ${size}px ${P.font}`;
        return ctx.measureText(value).width;
      }, tokens[i], { width: boxW, height: boxH }, { maxFont, minFont, lineHeight: 1.15, maxLines });
      const box = textBlockRect(x, y, fitted.lines, fitted.fontSize, 1.15);
      if (hudSafe !== null && rectsOverlap(box, hudSafe)) {
        overlapArea += 0;
        continue;
      }
      cabinBoxes.push(box);
      ctx.globalAlpha = depthAlpha(z, 0.88);
      ctx.font = `500 ${fitted.fontSize}px ${P.font}`;
      const lh = fitted.fontSize * 1.15;
      const top = y - ((fitted.lines.length - 1) * lh) / 2;
      for (let line = 0; line < fitted.lines.length; line += 1) {
        ctx.fillText(fitted.lines[line].text, x, top + line * lh);
      }
    }
  }
  if (hudSafe !== null) {
    for (const box of cabinBoxes) {
      overlapArea += intersectionNeeded(box, hudSafe);
    }
  }
  return { cabinBoxes, overlapArea };
}

function intersectionNeeded(a: Rect, b: Rect): number {
  return Math.max(0, Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x)) * Math.max(0, Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y));
}

function drawSpectrum(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  spin: number,
  dashes: SpectrumDash[],
  hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }>,
): void {
  const items = state.spectrum;
  const right = geo.w - 10;
  if (items.length === 0) {
    return;
  }
  const spread = Math.min(geo.visOuter * 2 - 0.08, 1.35);
  const byKey = new Map<string, SpectrumDash[]>();
  for (const dash of dashes) {
    const id = dash.key.slice(0, dash.key.lastIndexOf(":"));
    const list = byKey.get(id) ?? [];
    list.push(dash);
    byKey.set(id, list);
  }

  ctx.lineCap = "round";
  items.forEach((item, i) => {
    const t = items.length === 1 ? 0 : (i / (items.length - 1)) * 2 - 1;
    const a = wrapPi(t * (spread / 2) + spin * 0.15);
    if (!onVisibleArc(geo, a, geo.r2, 8)) {
      return;
    }
    const cp = Math.cos(a);
    const sp = Math.sin(a);
    const x0 = geo.cx + cp * geo.r2;
    const y0 = geo.cy + sp * geo.r2;
    const mot = spectrumMotion(item);
    const reachBase = Math.max(50, (right - x0) / Math.max(0.35, cp));
    const reach = reachBase * mot.reach;
    const selected = item.id === state.selectedSpectrumId;
    const current = item.current;
    const x1 = x0 + cp * reach;
    const y1 = y0 + sp * reach;
    const bulge = mot.bulge * reach * (t === 0 ? 0.4 : Math.sign(t) || 1);
    const ctrl = { x: (x0 + x1) / 2 - sp * bulge, y: (y0 + y1) / 2 + cp * bulge };
    const grad = ctx.createLinearGradient(x0, y0, x1, y1);
    const near = selected || current ? P.hot : P.line;
    grad.addColorStop(0, near);
    grad.addColorStop(1, "rgba(0,0,0,0)");
    if (P.dark) {
      ctx.globalCompositeOperation = "lighter";
      ctx.globalAlpha = depthAlpha(0.35, selected ? 0.22 : current ? 0.1 : 0.05);
      ctx.lineWidth = depthWidth(0.35, selected ? 4 : current ? 2.2 : 1.1);
      ctx.strokeStyle = selected || current ? P.hot : P.line;
      ctx.beginPath();
      ctx.moveTo(x0, y0);
      ctx.quadraticCurveTo(ctrl.x, ctrl.y, x1, y1);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = depthAlpha(0.45, selected ? 1 : current ? 0.7 : 0.26);
    ctx.lineWidth = depthWidth(0.45, selected ? 1.5 : current ? 0.9 : 0.55);
    ctx.strokeStyle = grad;
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    ctx.quadraticCurveTo(ctrl.x, ctrl.y, x1, y1);
    ctx.stroke();

    if (current || selected) {
      ctx.globalAlpha = selected ? 1 : 0.8;
      ctx.fillStyle = selected ? P.hi : P.hot;
      ctx.beginPath();
      ctx.arc(x1, y1, selected ? 2.4 : 1.6, 0, TAU);
      ctx.fill();
    }

    const itemDashes = byKey.get(item.id) ?? [];
    ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
    for (const dash of itemDashes) {
      const from = quadPoint({ x: x0, y: y0 }, ctrl, { x: x1, y: y1 }, dash.p);
      const to = quadPoint({ x: x0, y: y0 }, ctrl, { x: x1, y: y1 }, Math.min(1, dash.p + dash.len));
      const z = 0.2 + 0.65 * dash.p;
      const dcol = dash.hot || current || selected ? P.hi : P.hot;
      const da = depthAlpha(z, current || selected ? 0.95 : 0.55);
      const dw = depthWidth(z, current || selected ? 2.4 : 1.5);
      ctx.strokeStyle = dcol;
      ctx.globalAlpha = da * 0.3;
      ctx.lineWidth = dw + depthBlur(z) * 2.4 + 1.4;
      ctx.beginPath();
      ctx.moveTo(from.x, from.y);
      ctx.lineTo(to.x, to.y);
      ctx.stroke();
      ctx.globalAlpha = da;
      ctx.lineWidth = dw;
      ctx.beginPath();
      ctx.moveTo(from.x, from.y);
      ctx.lineTo(to.x, to.y);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
  });

  const labeledItems = items.filter((item) => item.current || item.id === state.selectedSpectrumId).slice(0, 18);
  const colRight = geo.w - 12;
  const colWidth = Math.min(260, Math.max(90, colRight - Math.max(geo.cx + geo.r2, geo.w * 0.55) - 20));
  const colX = colRight - colWidth;
  ctx.textAlign = "left";
  ctx.textBaseline = "middle";
  let ly = Math.max(24, geo.insets.top + 12);
  const aspect = geo.w / Math.max(1, geo.h);
  for (const item of labeledItems) {
    const selected = item.id === state.selectedSpectrumId;
    const title = item.scoreText !== "" ? `${item.label}  ${item.scoreText}` : item.label;
    const fitted = fitWrappedText((size, value) => {
      ctx.font = `${selected ? 700 : 500} ${size}px ${P.font}`;
      return ctx.measureText(value).width;
    }, title, { width: colWidth, height: aspect < 1.35 ? 28 : 14 }, { maxFont: 10, minFont: 8, lineHeight: 1.15, maxLines: aspect < 1.35 ? 2 : 1 });
    ctx.fillStyle = selected ? P.hi : P.text;
    ctx.globalAlpha = selected ? 1 : 0.85;
    ctx.font = `${selected ? 700 : 500} ${fitted.fontSize}px ${P.font}`;
    const lh = fitted.fontSize * 1.15;
    if (ly + fitted.lines.length * lh > geo.h - 16) {
      break;
    }
    let tw = 0;
    for (let i = 0; i < fitted.lines.length; i += 1) {
      ctx.fillText(fitted.lines[i].text, colX, ly + i * lh);
      tw = Math.max(tw, fitted.lines[i].width);
    }
    hits.push({ path: item.path, taskId: item.taskId, hint: `${item.label} ${item.scoreText}`.trim(), x: colX - 2, y: ly - 7, w: tw + 8, h: fitted.lines.length * lh + 4 });
    ly += fitted.lines.length * lh + 4;
  }
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = "source-over";
}

function spawnPackets(geo: Geo, state: SceneState, packets: Packet[], now: number, burst: boolean): void {
  const currentId = lastLit(state);
  const index = state.hubs.findIndex((hub) => hub.id === currentId);
  if (index < 0) {
    return;
  }
  const dest = hubPoint(geo, index, state.hubs.length);
  const currentIndex = Math.max(0, state.history.findIndex((row) => row.current));
  const from = index > 0 ? hubPoint(geo, index - 1, state.hubs.length) : (state.history[0] ? historyPoint(geo, currentIndex, Math.max(state.history.length, 1)) : dest);
  const count = burst ? 3 : 1;
  for (let i = 0; i < count; i += 1) {
    packets.push(historyPath(geo, dest, from, index + i));
    packets[packets.length - 1].start = now + i * 40;
  }
  while (packets.length > 36) {
    packets.shift();
  }
}

function lastLit(state: SceneState): string {
  let id = "";
  for (const hub of state.hubs) {
    if (hub.lit) {
      id = hub.id;
    }
  }
  return id;
}

function drawPackets(ctx: CanvasRenderingContext2D, P: ScenePalette, packets: Packet[], now: number): void {
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const pkt of packets) {
    const u = (now - pkt.start) / 1200;
    if (u < 0 || u > 1) {
      continue;
    }
    const trail = sampleCubic(pkt, Math.max(0, u - 0.12), u, 7);
    const pos = trail[trail.length - 1];
    const z = 0.12 + 0.25 * u;
    ctx.strokeStyle = P.hot;
    ctx.globalAlpha = depthAlpha(z, 0.45 * (1 - u));
    ctx.lineWidth = 6;
    ctx.lineCap = "round";
    strokeSamples(ctx, trail);
    ctx.fillStyle = P.hot;
    ctx.globalAlpha = depthAlpha(z, 0.35 * (1 - u));
    ctx.beginPath();
    ctx.arc(pos.x, pos.y, 10, 0, TAU);
    ctx.fill();
    ctx.globalAlpha = depthAlpha(z, 0.95 * (1 - u * 0.6));
    ctx.beginPath();
    ctx.arc(pos.x, pos.y, 5.2, 0, TAU);
    ctx.fill();
    ctx.fillStyle = P.hi;
    ctx.globalAlpha = depthAlpha(z, 0.9 * (1 - u));
    ctx.beginPath();
    ctx.arc(pos.x, pos.y, 2.2, 0, TAU);
    ctx.fill();
  }
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = "source-over";
}

function drawIdleMark(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo): void {
  ctx.save();
  ctx.font = `800 28px ${P.font}`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillStyle = P.hi;
  ctx.globalAlpha = 0.22;
  ctx.fillText("IDLE", geo.nucleusX, geo.nucleusY);
  ctx.restore();
}

export { layoutGeometry };
