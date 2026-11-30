import { describe, expect, test } from "bun:test";
import { cubicPoint, historyPath, layoutGeometry, onVisibleArc, wrapPi } from "./layout.ts";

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
