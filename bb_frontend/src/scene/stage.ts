import { scenePalette, type ScenePalette } from "./theme.ts";
import type { SceneState } from "./types.ts";

export type NucleusLayout = { x: number; y: number; r: number; w: number; h: number };

type Point = { x: number; y: number };

const TAU = Math.PI * 2;

export type StageHandle = {
  dispose: () => void;
  fps: () => number;
  nucleus: () => NucleusLayout;
  setOnSelect: (fn: (path: string, taskId: string) => void) => void;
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
    drawSourcesAndHubs(ctx, P, geo, state, now, hits);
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


function historyPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const top = 168;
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
    const dest = hubPointById(geo, hubs, row.hubId) ?? { x: geo.cx - geo.r2, y: geo.cy };
    const color = row.kind === "err" ? P.err : row.kind === "wait" ? P.wait : row.kind === "ok" ? P.hot : P.line;
    ctx.strokeStyle = color;
    ctx.globalAlpha = row.current ? 0.45 : 0.14;
    ctx.lineWidth = row.current ? 1.2 : 0.7;
    ctx.beginPath();
    ctx.moveTo(s.x + 6, s.y);
    ctx.quadraticCurveTo((s.x + dest.x) / 2 - 10, s.y, dest.x, dest.y);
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
  ctx.restore();

  const raw = state.bandLines.filter((line) => line !== "" && !(state.idle && line === "IDLE"));
  const unique: string[] = [];
  for (const line of raw) {
    if (!unique.includes(line)) {
      unique.push(line);
    }
  }
  const tracks = 3;
  ctx.save();
  ctx.translate(geo.cx, geo.cy);
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillStyle = P.text;
  for (let track = 0; track < tracks; track += 1) {
    const mid = geo.r1 + (geo.r2 - geo.r1) * (0.26 + track * 0.26);
    const tokens = unique.filter((_, i) => i % tracks === track);
    if (tokens.length === 0) {
      continue;
    }
    const speed = spin * (0.16 + track * 0.06);
    for (let i = 0; i < tokens.length; i += 1) {
      const text = tokens[i];
      const a = ((i + 0.5) / tokens.length) * TAU + speed + track * 0.21;
      ctx.save();
      ctx.rotate(a);
      ctx.translate(mid, 0);
      ctx.rotate(Math.PI / 2);
      ctx.globalAlpha = 0.7;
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

function drawSpectrum(
  ctx: CanvasRenderingContext2D,
  P: ScenePalette,
  geo: Geo,
  state: SceneState,
  spin: number,
  hits: Array<{ path: string; taskId: string; hint: string; x: number; y: number; w: number; h: number }>,
): void {
  const items = state.spectrum;
  const right = geo.w - 10;
  if (items.length === 0) {
    return;
  }
  const spread = 1.22;
  items.forEach((item, i) => {
    const t = items.length === 1 ? 0 : (i / (items.length - 1)) * 2 - 1;
    const a = t * (spread / 2);
    const x0 = geo.cx + Math.cos(a) * geo.r2;
    const y0 = geo.cy + Math.sin(a) * geo.r2;
    const reachBase = Math.max(50, (right - x0) / Math.max(0.35, Math.cos(a)));
    const reach = reachBase * (0.35 + 0.65 * Math.max(0.12, Math.min(1, item.weight)));
    const selected = item.id === state.selectedSpectrumId;
    const current = item.current;
    ctx.lineCap = "butt";
    if (P.dark) {
      ctx.globalCompositeOperation = "lighter";
      ctx.globalAlpha = selected ? 0.22 : current ? 0.1 : 0.05;
      ctx.lineWidth = selected ? 4 : current ? 2.2 : 1.1;
      ctx.strokeStyle = selected || current ? P.hot : P.line;
      ctx.beginPath();
      ctx.moveTo(x0, y0);
      ctx.lineTo(x0 + Math.cos(a) * reach, y0 + Math.sin(a) * reach);
      ctx.stroke();
    }
    ctx.globalCompositeOperation = "source-over";
    ctx.globalAlpha = selected ? 1 : current ? 0.75 : 0.28;
    ctx.lineWidth = selected ? 1.5 : current ? 0.9 : 0.55;
    ctx.strokeStyle = selected || current ? P.hot : P.line;
    ctx.beginPath();
    ctx.moveTo(x0, y0);
    const x1 = Math.min(right - 2, x0 + Math.cos(a) * reach);
    const y1 = y0 + Math.sin(a) * reach;
    ctx.lineTo(x1, y1);
    ctx.stroke();
    if (current || selected) {
      // ticks only; labels are drawn in a right-hand column so they stay on screen
      ctx.globalAlpha = selected ? 1 : 0.8;
      ctx.fillStyle = selected ? P.hi : P.hot;
      ctx.beginPath();
      ctx.arc(x1, y1, selected ? 2.4 : 1.6, 0, TAU);
      ctx.fill();
    }
  });
  const labeledItems = items.filter((item) => item.current || item.id === state.selectedSpectrumId).slice(0, 18);
  const colRight = geo.w - 12;
  const colWidth = Math.min(260, Math.max(90, colRight - (geo.cx + geo.r2) - 20));
  const colX = colRight - colWidth;
  ctx.textAlign = "left";
  ctx.textBaseline = "middle";
  ctx.font = `500 10px ${P.font}`;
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
    const from = index > 0 ? hubPoint(geo, index - 1, state.hubs.length) : (state.history[0] ? historyPoint(geo, Math.max(0, state.history.findIndex((row) => row.current)), Math.max(state.history.length, 1)) : dest);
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

function drawPackets(ctx: CanvasRenderingContext2D, P: ScenePalette, packets: Array<{ x0: number; y0: number; x1: number; y1: number; cx: number; cy: number; start: number }>, now: number): void {
  ctx.fillStyle = P.hot;
  ctx.globalCompositeOperation = P.dark ? "lighter" : "source-over";
  for (const pkt of packets) {
    const u = (now - pkt.start) / 1200;
    if (u < 0 || u > 1) {
      continue;
    }
    const inv = 1 - u;
    const x = inv * inv * pkt.x0 + 2 * inv * u * pkt.cx + u * u * pkt.x1;
    const y = inv * inv * pkt.y0 + 2 * inv * u * pkt.cy + u * u * pkt.y1;
    ctx.fillStyle = P.hot;
    ctx.globalAlpha = 0.35 * (1 - u);
    ctx.beginPath();
    ctx.arc(x, y, 10, 0, TAU);
    ctx.fill();
    ctx.globalAlpha = 0.95 * (1 - u * 0.6);
    ctx.beginPath();
    ctx.arc(x, y, 5.2, 0, TAU);
    ctx.fill();
    ctx.fillStyle = P.hi;
    ctx.globalAlpha = 0.9 * (1 - u);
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
