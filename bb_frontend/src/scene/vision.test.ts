import { describe, expect, test } from "bun:test";
import { layoutGeometry } from "./layout.ts";
import {
  createVisionWorld,
  executeEnabled,
  getAlgorithm,
  listAlgorithms,
  loadVisionAlgorithms,
  num,
  placeParticlesNearOrigins,
  setAlgorithmEnabled,
  setAlgorithmParams,
} from "./vision.ts";

describe("vision catalog", () => {
  test("registers named algorithms with params and execute, without a second platform", () => {
    loadVisionAlgorithms();
    const names = listAlgorithms().map((item) => item.name);
    expect(names).toContain("langevin_brown");
    expect(names).toContain("concentration_field");
    expect(names).toContain("depth_project");
    expect(names).toContain("gray_scott");
    const langevin = getAlgorithm("langevin_brown");
    expect(langevin?.enabled).toBe(true);
    expect(num(langevin?.params ?? {}, "D", 0)).toBeGreaterThan(0);
    expect(num(langevin?.params ?? {}, "T", 0)).toBeGreaterThan(0);
    expect(num(langevin?.params ?? {}, "k_on", 0)).toBeGreaterThan(0);
    expect(num(langevin?.params ?? {}, "k_off", 0)).toBeGreaterThan(0);
    expect(getAlgorithm("gray_scott")?.enabled).toBe(false);
  });

  test("param matrix changes take effect without swapping a skin by mode", () => {
    loadVisionAlgorithms();
    const geo = layoutGeometry(1920, 820, { top: 140, left: 18, right: 80 });
    const world = createVisionWorld(1920, 820, 40);
    const start = world.particles.map((p) => ({ x: p.x, y: p.y, bound: p.bound }));
    setAlgorithmParams("langevin_brown", { D: 800, T: 1.2, k_on: 0.4, k_off: 0.3 });
    executeEnabled({ dt: 0.05, geo, sources: [{ x: 400, y: 400, strength: 1 }], world });
    executeEnabled({ dt: 0.05, geo, sources: [{ x: 400, y: 400, strength: 1.4 }], world });
    const moved = world.particles.some((p, i) => Math.hypot(p.x - start[i].x, p.y - start[i].y) > 0.01);
    expect(moved).toBe(true);
    expect(world.particles.every((p) => p.bound >= 0 && p.bound <= 1)).toBe(true);
    setAlgorithmEnabled("gray_scott", false);
    const before = world.field[0];
    executeEnabled({ dt: 0.02, geo, sources: [], world });
    expect(Number.isFinite(world.field[0] ?? before)).toBe(true);
  });
});

describe("source-origin placement", () => {
  test("particles start at data-source origins, not scattered only by index hash", () => {
    const world = createVisionWorld(1920, 841, 24);
    const origin = { x: 240, y: 820, strength: 1 };
    placeParticlesNearOrigins(world, [origin]);
    const far = world.particles.filter((p) => Math.hypot(p.x - origin.x, p.y - origin.y) > 30).length;
    expect(far).toBe(0);
    expect(world.particles.every((p) => Math.abs(p.y - origin.y) < 16)).toBe(true);
    expect(world.particles.every((p) => p.targetKey === "well")).toBe(true);
    placeParticlesNearOrigins(world, [origin], "hub:accepted");
    expect(world.particles.every((p) => p.targetKey === "hub:accepted")).toBe(true);
  });
});
