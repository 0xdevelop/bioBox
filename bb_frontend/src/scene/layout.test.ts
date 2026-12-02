import { describe, expect, test } from "bun:test";
import { cubicPoint, historyLabelMaxX, historyPath, historyPoint, intersectionArea, layoutGeometry, onVisibleArc, textBlockRect, unionRect, wrapPi, type Rect } from "./layout.ts";

describe("layoutGeometry", () => {
  test("wide stage is a left-shifted half arc, not a centered full ring", () => {
    const geo = layoutGeometry(1920, 820, { top: 140, left: 18, right: 80 });
    expect(geo.cx).toBeLessThan(geo.w * 0.25);
    expect(geo.cx + geo.r2).toBeLessThan(geo.w * 0.7);
    expect(geo.r2).toBeGreaterThan(Math.max(geo.cy, geo.h - geo.cy) * 0.95);
    expect(geo.cx - geo.hole).toBeLessThan(40);
    expect(geo.nucleusX).toBeGreaterThan(0);
    expect(geo.nucleusX).toBeLessThan(geo.cx + geo.hole);
    expect(geo.visOuter).toBeGreaterThan(1.0);
    expect(geo.visOuter).toBeLessThanOrEqual(Math.PI / 2 + 1e-6);
    expect(geo.r2 - geo.r1).toBeGreaterThan(80);
  });

  test("narrow and ultrawide stages keep a visible well and a right-opening arc", () => {
    const narrow = layoutGeometry(1000, 464, { top: 200, left: 18, right: 70 });
    const wide = layoutGeometry(2400, 564, { top: 120, left: 18, right: 90 });
    const mid = layoutGeometry(1920, 820, { top: 140, left: 18, right: 80 });
    for (const geo of [narrow, wide]) {
      expect(geo.nucleusR).toBeGreaterThan(40);
      expect(geo.nucleusX + geo.nucleusR).toBeLessThan(geo.w);
      expect(geo.cx).toBeLessThan(geo.w * 0.3);
      expect(onVisibleArc(geo, 0, geo.r2)).toBe(true);
      expect(onVisibleArc(geo, Math.PI, geo.r2)).toBe(false);
      expect(geo.visOuter).toBeGreaterThan(1.0);
      expect(geo.visOuter).toBeLessThanOrEqual(Math.PI / 2 + 1e-6);
      // Circular half-arc: visible angle stays comparable when the window is stretched.
      expect(Math.abs(geo.visOuter - mid.visOuter)).toBeLessThan(0.2);
    }
  });
});

describe("curves", () => {
  test("history conduit is a cubic that leaves the chord", () => {
    const geo = layoutGeometry(1920, 820, { top: 140, left: 18, right: 80 });
    const start = { x: 18, y: 300 };
    const dest = { x: 480, y: 500 };
    const path = historyPath(geo, dest, start, 2);
    const mid = cubicPoint(path, 0.5);
    const chordY = (start.y + dest.y) / 2;
    expect(Math.abs(mid.y - chordY)).toBeGreaterThan(4);
    expect(cubicPoint(path, 0).x).toBeCloseTo(path.a.x);
    expect(cubicPoint(path, 1).x).toBeCloseTo(dest.x);
  });

  test("wrapPi keeps angles in the signed half-turn", () => {
    expect(Math.abs(wrapPi(Math.PI * 3))).toBeCloseTo(Math.PI, 6);
    expect(wrapPi(-Math.PI * 2)).toBeCloseTo(0, 6);
  });
});


describe("hud and history slot", () => {
  test("intersectionArea is zero when boxes only touch or miss", () => {
    const a: Rect = { x: 0, y: 0, w: 10, h: 10 };
    const b: Rect = { x: 10, y: 0, w: 10, h: 10 };
    const c: Rect = { x: 4, y: 4, w: 4, h: 4 };
    expect(intersectionArea(a, b)).toBe(0);
    expect(intersectionArea(a, c)).toBe(16);
    const u = unionRect(a, b);
    expect(u).toEqual({ x: 0, y: 0, w: 20, h: 10 });
  });

  test("textBlockRect is a horizontal box centered on the cabin", () => {
    const box = textBlockRect(100, 50, [{ width: 40 }, { width: 20 }], 10, 1.15);
    expect(box.x).toBe(80);
    expect(box.w).toBe(40);
    expect(box.h).toBeCloseTo(10 + 11.5, 6);
    expect(box.y + box.h / 2).toBeCloseTo(50, 5);
  });

  test("history labels stay left of the well on acceptance widths", () => {
    for (const [w, h, top] of [[1000, 461, 200], [1280, 561, 160], [1920, 841, 140], [2400, 561, 120]] as const) {
      const geo = layoutGeometry(w, h, { top, left: 18, right: 80 });
      const maxX = historyLabelMaxX(geo);
      const wellLeft = geo.nucleusX - geo.nucleusR;
      expect(maxX).toBeLessThanOrEqual(wellLeft - 4 + 1e-6);
      expect(maxX).toBeGreaterThan(40);
      const start = historyPoint(geo, 0, 3);
      expect(start.x).toBeLessThan(maxX);
      expect(geo.nucleusR).toBeGreaterThan(40);
      expect(geo.r2).toBeGreaterThan(Math.max(geo.cy, geo.h - geo.cy) * 0.95);
      expect(onVisibleArc(geo, Math.PI, geo.r2)).toBe(false);
    }
  });
});
