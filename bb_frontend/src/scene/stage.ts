import { scenePalette, type ScenePalette } from "./theme.ts";
import type { SceneState } from "./types.ts";

export type NucleusLayout = { x: number; y: number; r: number; w: number; h: number };

type Point = { x: number; y: number };

const TAU = Math.PI * 2;

export type StageHandle = {
  dispose: () => void;
  fps: () => number;
  nucleus: () => NucleusLayout;
  setOnSelect: (fn: (path: string) => void) => void;
};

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
  const particles: Array<{ a: number; r: number; s: number; z: number }> = [];
  for (let i = 0; i < 80; i += 1) {
    particles.push({ a: Math.random() * TAU, r: 0.2 + Math.random() * 0.9, s: 0.04 + Math.random() * 0.08, z: Math.random() });
  }
  let layout: NucleusLayout = { x: 0, y: 0, r: 80, w: 1, h: 1 };
  let onSelect: ((path: string) => void) | null = null;
  const hits: Array<{ path: string; x: number; y: number; w: number; h: number }> = [];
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
        spawnPackets(geo, state, prevHubKey, packets, now);
      }
      prevHubKey = hubKey;
    }

    spin += dt * (state.idle ? 0.22 : 0.28);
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
    ctx.drawImage(layer, 0, 0);
    ctx.setTransform(dpr, 0, 0, dpr, 0, 0);

    drawParticles(ctx, P, geo, spin, state.idle, particles);
    drawSourcesAndHubs(ctx, P, geo, state);
    drawWheel(ctx, P, geo, state, spin);
    hits.length = 0;
    drawSpectrum(ctx, P, geo, state, spin, hits);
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
        onSelect?.(hit.path);
        return;
      }
    }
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
  ctx.globalAlpha = P.dark ? 0.45 : 0.7;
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
  ctx.globalAlpha = 0.7;
  ctx.beginPath();
  ctx.arc(geo.cx, geo.cy, geo.r2 + 18, 0, TAU);
  ctx.strokeStyle = P.hair;
  ctx.stroke();
  // Scale ticks around the outer ring
  ctx.beginPath();
  for (let i = 0; i < 72; i += 1) {
    const a = (i / 72) * TAU;
    const inner = geo.r2 + (i % 6 === 0 ? 8 : 3);
    const outer = geo.r2 + (i % 6 === 0 ? 16 : 8);
    ctx.moveTo(geo.cx + Math.cos(a) * inner, geo.cy + Math.sin(a) * inner);
    ctx.lineTo(geo.cx + Math.cos(a) * outer, geo.cy + Math.sin(a) * outer);
  }
  ctx.strokeStyle = P.dim;
  ctx.globalAlpha = 0.85;
  ctx.stroke();
  return cv;
}

function hubPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const a0 = Math.PI * 0.72;
  const a1 = Math.PI * 1.28;
  const t = n === 1 ? 0.5 : index / (n - 1);
  const a = a0 + (a1 - a0) * t;
  return { x: geo.cx + Math.cos(a) * geo.r2, y: geo.cy + Math.sin(a) * geo.r2 };
}

function sourcePoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const top = 72;
  const bot = geo.h - 16;
  const span = bot - top;
  const t = n === 1 ? 0.5 : index / (n - 1);
  return { x: 28, y: top + span * t };
}

function drawParticles(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  spin: number,
  idle: boolean,
  particles: Array<{ a: number; r: number; s: number; z: number }>,
): void {
  ctx.save();
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const p of particles) {
    const a = p.a + spin * p.s;
    const r = geo.r2 * 0.2 + p.r * Math.max(geo.w, geo.h) * 0.45;
    const x = geo.cx + Math.cos(a) * r;
    const y = geo.cy + Math.sin(a) * r * 0.72;
    ctx.globalAlpha = (idle ? 0.18 : 0.12) * (0.4 + p.z);
    ctx.fillStyle = P.hot;
    ctx.beginPath();
    ctx.arc(x, y, 0.8 + p.z, 0, TAU);
    ctx.fill();
  }
  ctx.restore();
}

function drawSourcesAndHubs(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, state: SceneState): void {
  const sources = state.sources;
  const hubs = state.hubs;
  ctx.lineWidth = 1;
  ctx.font = `500 11px ${P.font}`;
  ctx.textBaseline = "middle";
  for (let i = 0; i < sources.length; i += 1) {
    const s = sourcePoint(geo, i, sources.length);
    const target = hubs.length > 0 ? hubPoint(geo, Math.min(i, hubs.length - 1), hubs.length) : { x: geo.cx - geo.r2, y: geo.cy };
    ctx.strokeStyle = P.line;
    ctx.globalAlpha = 0.35;
    ctx.beginPath();
    ctx.moveTo(s.x + 8, s.y);
    ctx.quadraticCurveTo((s.x + target.x) / 2 - 20, s.y, target.x, target.y);
    ctx.stroke();
    ctx.globalAlpha = 1;
    ctx.fillStyle = P.bg;
    ctx.strokeStyle = P.line;
    ctx.beginPath();
    ctx.arc(s.x, s.y, 5, 0, TAU);
    ctx.fill();
    ctx.stroke();
    ctx.fillStyle = P.text;
    ctx.textAlign = "left";
    ctx.fillText(sources[i].label, s.x + 12, s.y - 7);
    if (sources[i].detail !== "") {
      ctx.fillStyle = P.mute;
      ctx.font = `400 10px ${P.font}`;
      ctx.fillText(sources[i].detail, s.x + 12, s.y + 7);
      ctx.font = `500 11px ${P.font}`;
    }
  }
  for (let i = 0; i < hubs.length; i += 1) {
    const p = hubPoint(geo, i, hubs.length);
    const hub = hubs[i];
    const color = hub.kind === "err" ? P.err : hub.kind === "wait" ? P.wait : hub.lit ? P.hot : P.dim;
    ctx.globalAlpha = 0.55;
    ctx.strokeStyle = color;
    ctx.beginPath();
    ctx.moveTo(p.x, p.y);
    ctx.lineTo(geo.cx + (p.x - geo.cx) * 0.55, geo.cy + (p.y - geo.cy) * 0.55);
    ctx.stroke();
    ctx.globalAlpha = 1;
    ctx.beginPath();
    ctx.arc(p.x, p.y, hub.lit ? 7 : 5, 0, TAU);
    ctx.fillStyle = P.bg;
    ctx.fill();
    ctx.lineWidth = hub.lit ? 2 : 1;
    ctx.strokeStyle = color;
    ctx.stroke();
    if (hub.kind === "wait") {
      ctx.beginPath();
      ctx.arc(p.x, p.y, 11, 0, TAU);
      ctx.globalAlpha = 0.35;
      ctx.stroke();
      ctx.globalAlpha = 1;
    }
    ctx.lineWidth = 1;
    ctx.fillStyle = color;
    ctx.font = `700 11px ${P.font}`;
    ctx.textAlign = p.x < geo.cx ? "right" : "left";
    const labelX = p.x < geo.cx ? p.x - 12 : p.x + 12;
    ctx.fillText(hub.title, labelX, p.y);
    if (hub.detail !== "" && hub.lit) {
      ctx.font = `400 9px ${P.font}`;
      ctx.fillStyle = P.mute;
      ctx.fillText(hub.detail.slice(0, 36), labelX, p.y + 12);
    }
  }
}

function drawWheel(ctx: CanvasRenderingContext2D, P: ScenePalette, geo: Geo, state: SceneState, spin: number): void {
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
  ctx.lineWidth = 1;
  ctx.globalAlpha = 1;
  // rotating ticks
  ctx.rotate(spin);
  ctx.beginPath();
  for (let i = 0; i < 96; i += 1) {
    const a = (i / 96) * TAU;
    const ri = geo.r1 + 2;
    const ro = geo.r1 + (i % 8 === 0 ? 14 : 7);
    ctx.moveTo(Math.cos(a) * ri, Math.sin(a) * ri);
    ctx.lineTo(Math.cos(a) * ro, Math.sin(a) * ro);
  }
  ctx.strokeStyle = P.line;
  ctx.globalAlpha = 0.7;
  ctx.stroke();
  const lines = state.bandLines.length > 0 ? state.bandLines : ["IDLE"];
  const mid = (geo.r1 + geo.r2) / 2;
  ctx.fillStyle = P.text;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  const count = Math.max(lines.length, 8);
  for (let i = 0; i < count; i += 1) {
    const line = lines[i % lines.length];
    const a = (i / count) * TAU + spin * 0.25;
    ctx.save();
    ctx.rotate(a);
    ctx.translate(mid, 0);
    ctx.rotate(Math.PI / 2);
    ctx.globalAlpha = 0.55 + (i % lines.length === 0 ? 0.25 : 0);
    ctx.font = `${i % lines.length === 0 ? 700 : 500} 10px ${P.font}`;
    const text = line.length > 42 ? `${line.slice(0, 40)}…` : line;
    ctx.fillText(text, 0, 0);
    ctx.restore();
  }
  ctx.restore();
  // nucleus well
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

function drawSpectrum(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  spin: number,
  hits: Array<{ path: string; x: number; y: number; w: number; h: number }>,
): void {
  const items = state.spectrum;
  const count = Math.max(items.length, 1);
  const spread = 1.15;
  ctx.lineCap = "butt";
  if (items.length === 0) {
    ctx.strokeStyle = P.line;
    for (let i = 0; i < 18; i += 1) {
      const t = (i / 17) * 2 - 1;
      const a = t * 0.55 + spin * 0.02;
      const x0 = geo.cx + Math.cos(a) * geo.r2;
      const y0 = geo.cy + Math.sin(a) * geo.r2;
      const reach = Math.max(40, (geo.w - 20 - x0) / Math.max(0.2, Math.cos(a)));
      ctx.globalAlpha = 0.08 + (i % 4 === 0 ? 0.06 : 0);
      ctx.beginPath();
      ctx.moveTo(x0, y0);
      ctx.lineTo(x0 + Math.cos(a) * reach * 0.85, y0 + Math.sin(a) * reach * 0.85);
      ctx.stroke();
    }
    ctx.globalAlpha = 1;
    return;
  }
  items.forEach((item, i) => {
    const t = count === 1 ? 0 : (i / (count - 1)) * 2 - 1;
    const a = t * (spread / 2);
    const x0 = geo.cx + Math.cos(a) * geo.r2;
    const y0 = geo.cy + Math.sin(a) * geo.r2;
    const reach = Math.max(80, (geo.w - 24 - x0) / Math.max(0.25, Math.cos(a)));
    const selected = item.id === state.selectedSpectrumId;
    ctx.strokeStyle = selected ? P.hot : P.line;
    if (P.dark) {
      ctx.globalCompositeOperation = "lighter";
      ctx.globalAlpha = selected ? 0.2 : 0.08;
      ctx.lineWidth = selected ? 5 : 3;
      ctx.beginPath();
      ctx.moveTo(x0, y0);
      ctx.lineTo(x0 + Math.cos(a) * reach, y0 + Math.sin(a) * reach);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = selected ? 1 : 0.7;
    ctx.lineWidth = selected ? 1.6 : 0.9;
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    ctx.lineTo(x0 + Math.cos(a) * reach, y0 + Math.sin(a) * reach);
    ctx.stroke();
    const lx = Math.min(geo.w - 16, x0 + Math.cos(a) * reach * 0.72);
    const ly = y0 + Math.sin(a) * reach * 0.72;
    ctx.font = `${selected ? 700 : 500} 11px ${P.font}`;
    ctx.textAlign = "left";
    ctx.textBaseline = "bottom";
    ctx.fillStyle = selected ? P.hi : P.text;
    const title = item.scoreText !== "" ? `${item.label}  ${item.scoreText}` : item.label;
    ctx.fillText(title, lx, ly - 2);
    const width = ctx.measureText(title).width;
    hits.push({ path: item.path, x: lx - 4, y: ly - 16, w: width + 12, h: 20 });
  });
  ctx.globalAlpha = 1;
  ctx.globalCompositeOperation = "source-over";
}

function spawnPackets(geo: Geo, state: SceneState, previous: string, packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }>, now: number): void {
  const prevLit = previous.split("|").map((part) => part.includes(":true:"));
  for (let i = 0; i < state.hubs.length; i += 1) {
    if (!state.hubs[i].lit) {
      continue;
    }
    if (prevLit[i]) {
      continue;
    }
    const dest = hubPoint(geo, i, state.hubs.length);
    const from = i === 0 && state.sources.length > 0
      ? sourcePoint(geo, 0, state.sources.length)
      : (i > 0 ? hubPoint(geo, i - 1, state.hubs.length) : dest);
    packets.push({
      x0: from.x,
      y0: from.y,
      x1: dest.x,
      y1: dest.y,
      cx: (from.x + dest.x) / 2,
      cy: (from.y + dest.y) / 2 - 18,
      start: now,
    });
  }
  while (packets.length > 24) {
    packets.shift();
  }
}

function drawPackets(ctx: CanvasRenderingContext2D, P: ScenePalette, packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }>, now: number): void {
  ctx.fillStyle = P.hot;
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const pkt of packets) {
    const u = (now - pkt.start) / 700;
    if (u < 0 || u > 1) {
      continue;
    }
    const inv = 1 - u;
    const x = inv * inv * pkt.x0 + 2 * inv * u * pkt.cx + u * u * pkt.x1;
    const y = inv * inv * pkt.y0 + 2 * inv * u * pkt.cy + u * u * pkt.y1;
    ctx.globalAlpha = 0.9 * (1 - u);
    ctx.beginPath();
    ctx.arc(x, y, 3.2, 0, TAU);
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
