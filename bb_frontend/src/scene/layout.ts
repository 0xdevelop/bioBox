export type Point = { x: number; y: number };

export type Rect = { x: number; y: number; w: number; h: number };

export type StageInsets = {
  top: number;
  left: number;
  right: number;
};

export type Geo = {
  cx: number;
  cy: number;
  hole: number;
  r1: number;
  r2: number;
  w: number;
  h: number;
  insets: StageInsets;
  visInner: number;
  visOuter: number;
  nucleusX: number;
  nucleusY: number;
  nucleusR: number;
  historySlot: number;
};

export type CubicPath = { a: Point; c1: Point; c2: Point; b: Point };

const TAU = Math.PI * 2;
export const HUD_SAFE_PAD = 12;

export function clamp(value: number, lo: number, hi: number): number {
  return Math.max(lo, Math.min(hi, value));
}

export function expandRect(rect: Rect, pad: number): Rect {
  return { x: rect.x - pad, y: rect.y - pad, w: rect.w + pad * 2, h: rect.h + pad * 2 };
}

export function unionRect(a: Rect, b: Rect): Rect {
  const left = Math.min(a.x, b.x);
  const top = Math.min(a.y, b.y);
  const right = Math.max(a.x + a.w, b.x + b.w);
  const bottom = Math.max(a.y + a.h, b.y + b.h);
  return { x: left, y: top, w: right - left, h: bottom - top };
}

export function intersectionArea(a: Rect, b: Rect): number {
  const w = Math.max(0, Math.min(a.x + a.w, b.x + b.w) - Math.max(a.x, b.x));
  const h = Math.max(0, Math.min(a.y + a.h, b.y + b.h) - Math.max(a.y, b.y));
  return w * h;
}

export function rectsOverlap(a: Rect, b: Rect): boolean {
  return intersectionArea(a, b) > 0;
}

export function clientRectInHost(el: Element, host: DOMRect): Rect {
  const box = el.getBoundingClientRect();
  return { x: box.left - host.left, y: box.top - host.top, w: box.width, h: box.height };
}

export function readHudSafeRect(host: HTMLElement): Rect | null {
  const root = host.getBoundingClientRect();
  const brand = host.querySelector(".scene-brand");
  const tools = host.querySelector(".scene-tools");
  const parts: Rect[] = [];
  if (brand !== null) {
    parts.push(clientRectInHost(brand, root));
  }
  if (tools !== null) {
    parts.push(clientRectInHost(tools, root));
  }
  if (parts.length === 0) {
    return null;
  }
  let union = parts[0];
  for (let i = 1; i < parts.length; i += 1) {
    union = unionRect(union, parts[i]);
  }
  return expandRect(union, HUD_SAFE_PAD);
}

export function textBlockRect(cx: number, midY: number, lines: Array<{ width: number }>, fontSize: number, lineHeight = 1.15): Rect {
  const lh = fontSize * lineHeight;
  const width = Math.max(0, ...lines.map((line) => line.width));
  const height = lines.length === 0 ? 0 : (lines.length - 1) * lh + fontSize;
  const top = midY - ((lines.length - 1) * lh) / 2 - fontSize / 2;
  return { x: cx - width / 2, y: top, w: width, h: height };
}

export function wrapPi(angle: number): number {
  let x = angle;
  while (x > Math.PI) {
    x -= TAU;
  }
  while (x < -Math.PI) {
    x += TAU;
  }
  return x;
}

export function visibleHalfAngle(radius: number, pad: number, cy: number, h: number): number {
  if (radius <= 1) {
    return Math.PI / 2;
  }
  const reach = Math.max(cy, h - cy) + pad;
  return Math.asin(Math.min(1, reach / radius));
}

export function layoutGeometry(w: number, h: number, insets: StageInsets = { top: 120, left: 18, right: 12 }): Geo {
  const width = Math.max(1, w);
  const height = Math.max(1, h);
  const top = clamp(insets.top, 24, height * 0.48);
  const left = Math.max(8, insets.left);
  const right = Math.max(8, insets.right);
  const historySlot = clamp(Math.min(width * 0.14, 120), 72, 120);
  const cy = clamp(height * 0.5, Math.min(height * 0.42, top * 0.25 + height * 0.18), height * 0.62);
  const vertical = Math.max(cy, height - cy);
  // Keep a circular half-arc that fills the stage height. Oversizing r2 past the
  // vertical reach shrinks the visible angle into a tight crescent and leaves the
  // band looking empty; stretching r2 with width would turn the wheel into an oval.
  const r2 = vertical + 16;
  const band = clamp(vertical * 0.26, 72, Math.min(200, r2 * 0.34));
  const r1 = Math.max(64, r2 - band);
  const hole = Math.max(64, r1 - 12);
  const cx = clamp(Math.min(hole * 0.28, width * 0.12), -hole * 0.25, hole * 0.4);
  const visInner = visibleHalfAngle(r1, 16, cy, height);
  const visOuter = visibleHalfAngle(r2, 24, cy, height);
  const visLeft = Math.max(historySlot, 0, cx - hole);
  const visRight = Math.min(width, cx + hole);
  const nucleusX = (visLeft + visRight) / 2;
  const nucleusR = Math.max(48, Math.min(hole, visRight - nucleusX, nucleusX - visLeft, cy - 8, height - cy - 8) * 0.92);
  return {
    cx,
    cy,
    hole,
    r1,
    r2,
    w: width,
    h: height,
    insets: { top, left, right },
    visInner,
    visOuter,
    nucleusX,
    nucleusY: cy,
    nucleusR,
    historySlot,
  };
}

export function onVisibleArc(geo: Geo, angle: number, radius: number, pad = 12): boolean {
  const a = wrapPi(angle);
  const vis = visibleHalfAngle(radius, pad, geo.cy, geo.h);
  if (a > vis || a < -vis) {
    return false;
  }
  const x = geo.cx + Math.cos(a) * radius;
  const y = geo.cy + Math.sin(a) * radius;
  return x > -pad && x < geo.w + pad && y > -pad && y < geo.h + pad;
}

export function lipX(geo: Geo, y: number, radius: number): number {
  const dy = y - geo.cy;
  return geo.cx + Math.sqrt(Math.max(0, radius * radius - dy * dy));
}

export function hubPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const vis = geo.visInner;
  const yMin = Math.max(geo.insets.top + 10, geo.cy - Math.sin(vis) * geo.r1 + 10);
  const yMax = Math.min(geo.h - 12, geo.cy + Math.sin(vis) * geo.r1 - 10);
  const t = n === 1 ? 0.5 : index / (n - 1);
  const y = yMin + (yMax - yMin) * t;
  return { x: lipX(geo, y, geo.r1), y };
}

export function historyPoint(geo: Geo, index: number, total: number): Point {
  const n = Math.max(total, 1);
  const top = geo.insets.top;
  const bot = geo.h - 12;
  const t = n === 1 ? 0.5 : index / (n - 1);
  return { x: geo.insets.left, y: top + (bot - top) * t };
}

export function historyLabelMaxX(geo: Geo): number {
  const wellLeft = geo.nucleusX - geo.nucleusR;
  return Math.min(geo.historySlot, wellLeft - 4);
}

export function hubPointById(geo: Geo, hubs: { id: string }[], id: string): Point | null {
  const index = hubs.findIndex((hub) => hub.id === id);
  if (index < 0) {
    return null;
  }
  return hubPoint(geo, index, Math.max(hubs.length, 1));
}

export function historyPath(geo: Geo, dest: Point, start: Point, index: number): CubicPath {
  const dx = dest.x - start.x;
  const fan = ((index % 5) - 2) * 10;
  return {
    a: { x: start.x + 6, y: start.y },
    c1: { x: start.x + Math.max(36, dx * 0.38), y: start.y + fan * 0.2 },
    c2: { x: dest.x - Math.min(90, Math.max(28, dx * 0.28)), y: dest.y + (start.y - dest.y) * 0.18 + fan },
    b: dest,
  };
}

export function cubicPoint(path: CubicPath, u: number): Point {
  const t = clamp(u, 0, 1);
  const it = 1 - t;
  const it2 = it * it;
  const t2 = t * t;
  return {
    x: it2 * it * path.a.x + 3 * it2 * t * path.c1.x + 3 * it * t2 * path.c2.x + t2 * t * path.b.x,
    y: it2 * it * path.a.y + 3 * it2 * t * path.c1.y + 3 * it * t2 * path.c2.y + t2 * t * path.b.y,
  };
}

export function quadPoint(a: Point, c: Point, b: Point, u: number): Point {
  const t = clamp(u, 0, 1);
  const it = 1 - t;
  return {
    x: it * it * a.x + 2 * it * t * c.x + t * t * b.x,
    y: it * it * a.y + 2 * it * t * c.y + t * t * b.y,
  };
}

export function strokeCubic(ctx: CanvasRenderingContext2D, path: CubicPath): void {
  ctx.moveTo(path.a.x, path.a.y);
  ctx.bezierCurveTo(path.c1.x, path.c1.y, path.c2.x, path.c2.y, path.b.x, path.b.y);
}

export function sampleCubic(path: CubicPath, from: number, to: number, steps: number): Point[] {
  const n = Math.max(2, steps);
  const points: Point[] = [];
  for (let i = 0; i <= n; i += 1) {
    const u = from + (to - from) * (i / n);
    points.push(cubicPoint(path, u));
  }
  return points;
}

export function readStageInsets(host: HTMLElement): StageInsets {
  const root = host.getBoundingClientRect();
  const brand = host.querySelector(".scene-brand");
  const tools = host.querySelector(".scene-tools");
  let top = clamp(72000 / Math.max(root.width, 1), 96, 220);
  if (brand !== null) {
    top = Math.ceil(brand.getBoundingClientRect().bottom - root.top + HUD_SAFE_PAD);
  }
  const safe = readHudSafeRect(host);
  if (safe !== null) {
    top = Math.max(top, Math.ceil(safe.y + safe.h));
  }
  let right = 12;
  if (tools !== null) {
    right = Math.max(12, Math.ceil(root.right - tools.getBoundingClientRect().left + 6));
  }
  return { top: clamp(top, 24, Math.max(48, root.height * 0.48)), left: 18, right };
}
