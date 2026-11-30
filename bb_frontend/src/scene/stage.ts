import { scenePalette, type ScenePalette } from "./theme.ts";
import type { SceneHistoryLine, SceneState } from "./types.ts";

export type NucleusLayout = { x: number; y: number; r: number; w: number; h: number };

type Point = { x: number; y: number };

const TAU = Math.PI * 2;
// Visible rigid-body rate: ~33° in a 3.6s (12×300ms) strip, in every mode.
const WHEEL_SPIN = 0.16;

export type StageHandle = {
  dispose: () => void;
  fps: () => number;
  nucleus: () => NucleusLayout;
  setOnSelect: (fn: (path: string, taskId: string) => void) => void;
};

type HistoryFloater = { key: string; u: number; v: number; trail: number; hot: boolean; z: number };
type SpectrumDash = { key: string; p: number; v: number; len: number; z: number; hot: boolean };

export function mountSceneStage(canvas: HTMLCanvasElement, getState: () => SceneState): StageHandle {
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
  const packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }> = [];
  const historyFloaters: HistoryFloater[] = [];
  const spectrumDashes: SpectrumDash[] = [];
  let floaterKey = "";
  const particles: Array<{ a: number; r: number; s: number; z: number }> = [];
  for (let i = 0; i < 80; i += 1) {
    particles.push({ a: Math.random() * TAU, r: 0.2 + Math.random() * 0.9, s: 0.04 + Math.random() * 0.08, z: 0.35 + Math.random() * 0.65 });
  }
  let layout: NucleusLayout = { x: 0, y: 0, r: 80, w: 1, h: 1 };
  let onSelect: ((path: string, taskId: string) => void) | null = null;
  const hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }> = [];
  let lastFlow = 0;
  let layer: HTMLCanvasElement | null = null;
  let layerKey = "";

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
    const geo = layoutGeometry(w, h);
    layout = { x: geo.cx, y: geo.cy, r: geo.hole, w, h };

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
    floaterKey = motionKey(state);
    advanceMotion(historyFloaters, spectrumDashes, dt);

    const cacheKey = `${w}x${h}x${dpr}x${P.name}`;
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
    drawParticles(ctx, P, geo, spin, particles);
    hits.length = 0;
    drawSourcesAndHubs(ctx, P, geo, state, now, hits);
    drawHistoryFloaters(ctx, P, geo, state, historyFloaters);
    drawWheel(ctx, P, geo, state, spin);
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
    setOnSelect(fn) {
      onSelect = fn;
    },
  };
}

function layoutGeometry(w: number, h: number) {
  const hole = Math.max(86, Math.min(w, h) * 0.205);
  const r1 = hole + 10;
  const r2 = Math.max(r1 + 70, Math.min(w, h) * 0.42);
  return { cx: w * 0.46, cy: h * 0.50, hole, r1, r2, w, h };
}

type Geo = ReturnType<typeof layoutGeometry>;

function historyTop(w: number): number {
  return w < 1200 ? 222 : 152;
}

function motionKey(state: SceneState): string {
  return `${state.history.map((row) => `${row.taskId}:${row.current}`).join(",")}|${state.spectrum.map((item) => `${item.id}:${item.current}`).join(",")}`;
}

function syncMotion(state: SceneState, historyFloaters: HistoryFloater[], spectrumDashes: SpectrumDash[], prevKey: string): void {
  if (motionKey(state) === prevKey && historyFloaters.length + spectrumDashes.length > 0) {
    return;
  }
  const keepHist = new Map(historyFloaters.map((row) => [row.key, row]));
  historyFloaters.length = 0;
  for (const row of state.history) {
    const count = row.current ? 3 : 1;
    for (let i = 0; i < count; i += 1) {
      const key = `${row.taskId}:${i}`;
      const prev = keepHist.get(key);
      historyFloaters.push(prev ?? {
        key,
        u: (i * 0.31 + hash01(key)) % 1,
        v: (row.current ? 0.22 : 0.11) + hash01(`${key}:v`) * 0.12,
        trail: row.current ? 0.08 : 0.05,
        hot: row.current,
        z: row.current ? 0.15 + i * 0.08 : 0.4 + hash01(`${key}:z`) * 0.35,
      });
    }
  }
  const keepDash = new Map(spectrumDashes.map((row) => [row.key, row]));
  spectrumDashes.length = 0;
  for (const item of state.spectrum) {
    const count = item.current ? 3 : 2;
    for (let i = 0; i < count; i += 1) {
      const key = `${item.id}:${i}`;
      const prev = keepDash.get(key);
      spectrumDashes.push(prev ?? {
        key,
        p: (i * 0.29 + hash01(key)) % 1,
        v: (item.current ? 0.28 : 0.16) + hash01(`${key}:v`) * 0.18,
        len: 0.045 + hash01(`${key}:l`) * 0.06,
        z: 0.25 + i * 0.2,
        hot: item.current || item.id === "",
      });
    }
  }
}

function advanceMotion(historyFloaters: HistoryFloater[], spectrumDashes: SpectrumDash[], dt: number): void {
  for (const row of historyFloaters) {
    row.u = (row.u + row.v * dt) % 1;
  }
  for (const row of spectrumDashes) {
    row.p = (row.p + row.v * dt) % 1;
  }
}

function hash01(text: string): number {
  let n = 2166136261;
  for (let i = 0; i < text.length; i += 1) {
    n ^= text.charCodeAt(i);
    n = Math.imul(n, 16777619);
  }
  return ((n >>> 0) % 1000) / 1000;
}

function quadPoint(a: Point, c: Point, b: Point, u: number): Point {
  const inv = 1 - u;
  return {
    x: inv * inv * a.x + 2 * inv * u * c.x + u * u * b.x,
    y: inv * inv * a.y + 2 * inv * u * c.y + u * u * b.y,
  };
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
  return cv;
}

function drawVignette(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo): void {
  const grd = ctx.createRadialGradient(geo.cx, geo.cy, geo.hole * 0.6, geo.cx, geo.cy, Math.max(geo.w, geo.h) * 0.75);
  grd.addColorStop(0, "rgba(0,0,0,0)");
  grd.addColorStop(0.62, "rgba(0,0,0,0)");
  grd.addColorStop(1, P.dark ? "rgba(0,0,0,0.42)" : "rgba(20,20,16,0.18)");
  ctx.fillStyle = grd;
  ctx.globalAlpha = 1;
  ctx.fillRect(0, 0, geo.w, geo.h);
}

function hubPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const a0 = Math.PI * 0.72;
  const a1 = Math.PI * 1.28;
  const t = n === 1 ? 0.5 : index / (n - 1);
  const a = a0 + (a1 - a0) * t;
  return { x: geo.cx + Math.cos(a) * geo.r2, y: geo.cy + Math.sin(a) * geo.r2 };
}

function historyPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const top = historyTop(geo.w);
  const bot = geo.h - 12;
  const t = n === 1 ? 0.5 : index / (n - 1);
  return { x: 18, y: top + (bot - top) * t };
}

function hubPointById(geo: Geo, hubs: { id: string }[], id: string): Point | null {
  const index = hubs.findIndex((hub) => hub.id === id);
  if (index < 0) {
    return null;
  }
  return hubPoint(geo, index, Math.max(hubs.length, 1));
}

function historyPath(geo: Geo, row: SceneHistoryLine, index: number, total: number, hubs: { id: string }[]): { a: Point; c: Point; b: Point } {
  const s = historyPoint(geo, index, total);
  const dest = hubPointById(geo, hubs, row.hubId) ?? { x: geo.cx - geo.r2, y: geo.cy };
  return {
    a: { x: s.x + 6, y: s.y },
    c: { x: (s.x + dest.x) / 2 - 10, y: s.y },
    b: dest,
  };
}

function drawParticles(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  spin: number,
  particles: Array<{ a: number; r: number; s: number; z: number }>,
): void {
  ctx.save();
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const p of particles) {
    const a = p.a + spin * p.s;
    const r = geo.r2 * 0.2 + p.r * Math.max(geo.w, geo.h) * 0.45;
    const x = geo.cx + Math.cos(a) * r;
    const y = geo.cy + Math.sin(a) * r * 0.72;
    ctx.globalAlpha = depthAlpha(p.z, 0.16);
    ctx.fillStyle = P.hot;
    ctx.beginPath();
    ctx.arc(x, y, depthWidth(p.z, 1.4), 0, TAU);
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
  ctx.lineWidth = 1;
  ctx.font = `500 10px ${P.font}`;
  ctx.textBaseline = "middle";
  for (let i = 0; i < history.length; i += 1) {
    const row = history[i];
    const s = historyPoint(geo, i, history.length);
    const path = historyPath(geo, row, i, history.length, hubs);
    const color = row.kind === "err" ? P.err : row.kind === "wait" ? P.wait : row.kind === "ok" ? P.hot : P.line;
    ctx.strokeStyle = color;
    ctx.globalAlpha = row.current ? 0.45 : 0.14;
    ctx.lineWidth = row.current ? 1.2 : 0.7;
    ctx.beginPath();
    ctx.moveTo(path.a.x, path.a.y);
    ctx.quadraticCurveTo(path.c.x, path.c.y, path.b.x, path.b.y);
    ctx.stroke();
    ctx.globalAlpha = row.current ? 1 : 0.7;
    ctx.fillStyle = P.bg;
    ctx.beginPath();
    ctx.arc(s.x, s.y, row.current ? 3.4 : 2.3, 0, TAU);
    ctx.fill();
    ctx.strokeStyle = color;
    ctx.lineWidth = 1;
    ctx.stroke();
    ctx.fillStyle = row.current ? P.hi : P.text;
    ctx.textAlign = "left";
    ctx.font = `${row.current ? 700 : 400} 10px ${P.font}`;
    const tag = row.label.length > 22 ? `${row.label.slice(0, 21)}…` : row.label;
    ctx.fillText(tag, s.x + 8, s.y);
    const width = ctx.measureText(tag).width;
    hits.push({ path: "", taskId: row.taskId, hint: `${row.method} ${row.runStatus} ${row.processStatus}`.trim(), x: s.x - 4, y: s.y - 8, w: width + 16, h: 16 });
  }
  const pulse = 0.5 + 0.5 * Math.sin(now / 220);
  for (let i = 0; i < hubs.length; i += 1) {
    const pt = hubPoint(geo, i, hubs.length);
    const hub = hubs[i];
    const color = hub.kind === "err" ? P.err : hub.kind === "wait" ? P.wait : hub.lit ? P.hot : P.dim;
    ctx.globalAlpha = 0.45;
    ctx.strokeStyle = color;
    ctx.lineWidth = 1;
    ctx.beginPath();
    ctx.moveTo(pt.x, pt.y);
    ctx.lineTo(geo.cx + (pt.x - geo.cx) * 0.55, geo.cy + (pt.y - geo.cy) * 0.55);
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
    ctx.textAlign = pt.x < geo.cx ? "right" : "left";
    const labelX = pt.x < geo.cx ? pt.x - 12 : pt.x + 12;
    ctx.fillText(hub.title, labelX, pt.y);
    if (hub.detail !== "" && hub.lit) {
      ctx.font = `400 9px ${P.font}`;
      ctx.fillStyle = P.mute;
      ctx.fillText(hub.detail.slice(0, 22), labelX, pt.y + 11);
    }
    const titleW = ctx.measureText(hub.title).width;
    const hx = pt.x < geo.cx ? labelX - titleW : labelX;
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
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const floater of floaters) {
    const taskId = floater.key.split(":")[0];
    const index = indexById.get(taskId);
    if (index === undefined) {
      continue;
    }
    const row = state.history[index];
    const path = historyPath(geo, row, index, state.history.length, state.hubs);
    const from = quadPoint(path.a, path.c, path.b, Math.max(0, floater.u - floater.trail));
    const to = quadPoint(path.a, path.c, path.b, floater.u);
    const mid = quadPoint(path.a, path.c, path.b, Math.max(0, floater.u - floater.trail * 0.45));
    const fcol = floater.hot ? P.hi : P.hot;
    const fa = depthAlpha(floater.z, floater.hot ? 0.95 : 0.4);
    const fw = depthWidth(floater.z, floater.hot ? 2.6 : 1.4);
    ctx.strokeStyle = fcol;
    ctx.globalAlpha = fa * 0.32;
    ctx.lineWidth = fw + depthBlur(floater.z) * 2.2 + 1.6;
    ctx.beginPath();
    ctx.moveTo(from.x, from.y);
    ctx.lineTo(mid.x, mid.y);
    ctx.lineTo(to.x, to.y);
    ctx.stroke();
    ctx.globalAlpha = fa;
    ctx.lineWidth = fw;
    ctx.beginPath();
    ctx.moveTo(from.x, from.y);
    ctx.lineTo(mid.x, mid.y);
    ctx.lineTo(to.x, to.y);
    ctx.stroke();
    ctx.fillStyle = floater.hot ? P.hi : P.hot;
    ctx.beginPath();
    ctx.arc(to.x, to.y, depthWidth(floater.z, floater.hot ? 2.8 : 1.7), 0, TAU);
    ctx.fill();
  }
  ctx.restore();
}

function drawWheel(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, state: SceneState, spin: number): void {
  // Circles are rotationally invariant; ticks, outer scale and band text share one rigid spin.
  ctx.save();
  ctx.translate(geo.cx, geo.cy);
  ctx.strokeStyle = P.line;
  ctx.globalAlpha = 0.35;
  ctx.lineWidth = 1;
  ctx.beginPath();
  ctx.arc(0, 0, geo.r1, 0, TAU);
  ctx.stroke();
  ctx.beginPath();
  ctx.arc(0, 0, geo.r2, 0, TAU);
  ctx.stroke();
  ctx.globalAlpha = P.dark ? 0.22 : 0.12;
  ctx.beginPath();
  ctx.arc(0, 0, (geo.r1 + geo.r2) / 2, 0, TAU);
  ctx.lineWidth = geo.r2 - geo.r1 - 8;
  ctx.stroke();

  ctx.rotate(spin);
  ctx.lineWidth = 1;
  ctx.beginPath();
  for (let i = 0; i < 96; i += 1) {
    const a = (i / 96) * TAU;
    const far = i % 8 === 0 ? 0.22 : 0.45;
    const ri = geo.r1 + 2;
    const ro = geo.r1 + (i % 8 === 0 ? 14 : 7);
    ctx.globalAlpha = depthAlpha(far, 0.78);
    ctx.moveTo(Math.cos(a) * ri, Math.sin(a) * ri);
    ctx.lineTo(Math.cos(a) * ro, Math.sin(a) * ro);
  }
  ctx.strokeStyle = P.line;
  ctx.globalAlpha = 0.72;
  ctx.stroke();

  // Outer scale used to live on the static layer, so the disk looked frozen.
  ctx.beginPath();
  for (let i = 0; i < 72; i += 1) {
    const a = (i / 72) * TAU;
    const inner = geo.r2 + (i % 6 === 0 ? 8 : 3);
    const outer = geo.r2 + (i % 6 === 0 ? 16 : 8);
    ctx.moveTo(Math.cos(a) * inner, Math.sin(a) * inner);
    ctx.lineTo(Math.cos(a) * outer, Math.sin(a) * outer);
  }
  ctx.strokeStyle = P.dim;
  ctx.globalAlpha = depthAlpha(0.7, 0.7);
  ctx.stroke();

  const raw = state.bandLines.filter((line) => line !== "" && !(state.idle && line === "IDLE"));
  const unique: string[] = [];
  for (const line of raw) {
    if (!unique.includes(line)) {
      unique.push(line);
    }
  }
  const tracks = 3;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillStyle = P.text;
  for (let track = 0; track < tracks; track += 1) {
    const mid = geo.r1 + (geo.r2 - geo.r1) * (0.26 + track * 0.26);
    const tokens = unique.filter((_, i) => i % tracks === track);
    if (tokens.length === 0) {
      continue;
    }
    const z = 0.18 + track * 0.16;
    for (let i = 0; i < tokens.length; i += 1) {
      const text = tokens[i];
      const a = ((i + 0.5) / tokens.length) * TAU + track * 0.21;
      ctx.save();
      ctx.rotate(a);
      ctx.translate(mid, 0);
      ctx.rotate(Math.PI / 2);
      ctx.globalAlpha = depthAlpha(z, 0.82);
      ctx.font = `500 9px ${P.font}`;
      const maxW = mid * 0.9 * TAU / Math.max(tokens.length, 1) - 8;
      let drawn = text;
      while (drawn.length > 4 && ctx.measureText(drawn).width > maxW) {
        drawn = `${drawn.slice(0, Math.max(1, drawn.length - 2))}…`;
      }
      ctx.fillText(drawn, 0, 0);
      ctx.restore();
    }
  }
  ctx.restore();

  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.hole, 0, TAU);
  ctx.fillStyle = P.dark ? "rgba(3,6,5,0.88)" : "rgba(238,237,232,0.9)";
  ctx.fill();
  ctx.strokeStyle = P.hot;
  ctx.globalAlpha = 0.55;
  ctx.lineWidth = 1.5;
  ctx.stroke();
  ctx.globalAlpha = 1;
}

function wrapPi(a: number): number {
  let x = a;
  while (x > Math.PI) {
    x -= TAU;
  }
  while (x < -Math.PI) {
    x += TAU;
  }
  return x;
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
  const spread = 1.22;
  const byKey = new Map<string, SpectrumDash[]>();
  for (const dash of dashes) {
    const id = dash.key.slice(0, dash.key.lastIndexOf(":"));
    const list = byKey.get(id) ?? [];
    list.push(dash);
    byKey.set(id, list);
  }

  ctx.lineCap = "butt";
  items.forEach((item, i) => {
    const t = items.length === 1 ? 0 : (i / (items.length - 1)) * 2 - 1;
    const a = wrapPi(t * (spread / 2) + spin);
    const cp = Math.cos(a);
    if (cp < 0.08) {
      return;
    }
    const sp = Math.sin(a);
    const x0 = geo.cx + cp * geo.r2;
    const y0 = geo.cy + sp * geo.r2;
    const reachBase = Math.max(50, (right - x0) / Math.max(0.35, cp));
    const reach = reachBase * (0.35 + 0.65 * Math.max(0.12, Math.min(1, item.weight)));
    const selected = item.id === state.selectedSpectrumId;
    const current = item.current;
    const x1 = x0 + cp * reach;
    const y1 = y0 + sp * reach;
    if (P.dark) {
      ctx.globalCompositeOperation = "lighter";
      ctx.globalAlpha = depthAlpha(0.35, selected ? 0.22 : current ? 0.1 : 0.05);
      ctx.lineWidth = depthWidth(0.35, selected ? 4 : current ? 2.2 : 1.1);
      ctx.strokeStyle = selected || current ? P.hot : P.line;
      ctx.beginPath();
      ctx.moveTo(x0, y0);
      ctx.lineTo(x1, y1);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = depthAlpha(0.45, selected ? 1 : current ? 0.7 : 0.26);
    ctx.lineWidth = depthWidth(0.45, selected ? 1.5 : current ? 0.9 : 0.55);
    ctx.strokeStyle = selected || current ? P.hot : P.line;
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    ctx.lineTo(x1, y1);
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
      const a0 = dash.p * reach;
      const a1 = Math.min(reach, a0 + dash.len * reach);
      const z = 0.2 + 0.65 * dash.p;
      const dcol = dash.hot || current || selected ? P.hi : P.hot;
      const da = depthAlpha(z, current || selected ? 0.95 : 0.55);
      const dw = depthWidth(z, current || selected ? 2.4 : 1.5);
      ctx.strokeStyle = dcol;
      ctx.globalAlpha = da * 0.3;
      ctx.lineWidth = dw + depthBlur(z) * 2.4 + 1.4;
      ctx.beginPath();
      ctx.moveTo(x0 + cp * a0, y0 + sp * a0);
      ctx.lineTo(x0 + cp * a1, y0 + sp * a1);
      ctx.stroke();
      ctx.globalAlpha = da;
      ctx.lineWidth = dw;
      ctx.beginPath();
      ctx.moveTo(x0 + cp * a0, y0 + sp * a0);
      ctx.lineTo(x0 + cp * a1, y0 + sp * a1);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
  });

  const labeledItems = items.filter((item) => item.current || item.id === state.selectedSpectrumId).slice(0, 18);
  const colRight = geo.w - 12;
  const colWidth = Math.min(260, Math.max(90, colRight - (geo.cx + geo.r2) - 20));
  const colX = colRight - colWidth;
  ctx.textAlign = "left";
  ctx.textBaseline = "middle";
  let ly = 78;
  for (const item of labeledItems) {
    const selected = item.id === state.selectedSpectrumId;
    ctx.font = `${selected ? 700 : 500} 10px ${P.font}`;
    ctx.fillStyle = selected ? P.hi : P.text;
    ctx.globalAlpha = selected ? 1 : 0.85;
    const title = item.scoreText !== "" ? `${item.label}  ${item.scoreText}` : item.label;
    let text = title;
    while (text.length > 4 && ctx.measureText(text).width > colWidth) {
      text = `${text.slice(0, Math.max(1, text.length - 2))}…`;
    }
    const tw = ctx.measureText(text).width;
    if (ly > geo.h - 16) {
      break;
    }
    ctx.fillText(text, colX, ly);
    hits.push({ path: item.path, taskId: item.taskId, hint: `${item.label} ${item.scoreText}`.trim(), x: colX - 2, y: ly - 7, w: tw + 8, h: 14 });
    ly += 13;
  }
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = "source-over";
}

function spawnPackets(
  geo: Geo,
  state: SceneState,
  packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }>,
  now: number,
  onlyNew: boolean,
): void {
  const active = state.hubs
    .map((hub, index) => ({ hub, index }))
    .filter(({ hub }) => hub.kind === "wait" || (hub.lit && hub.kind === "ok" && !onlyNew && state.current?.runStatus === "running" && hub.id === lastLit(state)));
  for (const { hub, index } of active) {
    if (onlyNew && hub.kind !== "wait" && !hub.lit) {
      continue;
    }
    if (!onlyNew && hub.kind !== "wait") {
      continue;
    }
    const dest = hubPoint(geo, index, state.hubs.length);
    const currentIndex = Math.max(0, state.history.findIndex((row) => row.current));
    const from = index > 0 ? hubPoint(geo, index - 1, state.hubs.length) : (state.history[0] ? historyPoint(geo, currentIndex, Math.max(state.history.length, 1)) : dest);
    packets.push({
      x0: from.x,
      y0: from.y,
      x1: dest.x,
      y1: dest.y,
      cx: (from.x + dest.x) / 2,
      cy: (from.y + dest.y) / 2 - 16,
      start: now,
    });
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

function drawPackets(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }>,
  now: number,
): void {
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const pkt of packets) {
    const u = (now - pkt.start) / 1200;
    if (u < 0 || u > 1) {
      continue;
    }
    const inv = 1 - u;
    const x = inv * inv * pkt.x0 + 2 * inv * u * pkt.cx + u * u * pkt.x1;
    const y = inv * inv * pkt.y0 + 2 * inv * u * pkt.cy + u * u * pkt.y1;
    const z = 0.12 + 0.25 * u;
    ctx.fillStyle = P.hot;
    ctx.globalAlpha = depthAlpha(z, 0.35 * (1 - u));
    ctx.beginPath();
    ctx.arc(x, y, 10, 0, TAU);
    ctx.fill();
    ctx.globalAlpha = depthAlpha(z, 0.95 * (1 - u * 0.6));
    ctx.beginPath();
    ctx.arc(x, y, 5.2, 0, TAU);
    ctx.fill();
    ctx.fillStyle = P.hi;
    ctx.globalAlpha = depthAlpha(z, 0.9 * (1 - u));
    ctx.beginPath();
    ctx.arc(x, y, 2.2, 0, TAU);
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
  ctx.fillText("IDLE", geo.cx, geo.cy);
  ctx.restore();
}
