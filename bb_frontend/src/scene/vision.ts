import type { Geo, Point } from "./layout.ts";

export type VisionParamValue = number | boolean | string;
export type VisionParams = Record<string, VisionParamValue>;

export type VisionParticle = {
  x: number;
  y: number;
  z: number;
  vx: number;
  vy: number;
  vz: number;
  bound: number;
  life: number;
  targetKey: string;
};

export type FieldSource = { x: number; y: number; strength: number };

export type VisionWorld = {
  particles: VisionParticle[];
  field: Float32Array;
  cols: number;
  rows: number;
  width: number;
  height: number;
};

export type LocatedTarget = FieldSource & { key: string };

export type VisionFrame = {
  dt: number;
  geo: Geo;
  sources: FieldSource[];
  world: VisionWorld;
  targets?: LocatedTarget[];
};

export type VisionAlgorithm = {
  name: string;
  description: string;
  params: VisionParams;
  enabled: boolean;
  execute: (frame: VisionFrame, params: VisionParams) => void;
};

const catalog: VisionAlgorithm[] = [];

export function resetVisionCatalog(): void {
  catalog.length = 0;
}

export function addAlgorithm(algorithm: VisionAlgorithm): void {
  if (algorithm.name === "" || algorithm.execute === undefined) {
    throw new Error("vision algorithm requires name and execute");
  }
  if (catalog.some((item) => item.name === algorithm.name)) {
    throw new Error(`duplicate vision algorithm: ${algorithm.name}`);
  }
  catalog.push(algorithm);
}

export function listAlgorithms(): readonly VisionAlgorithm[] {
  return catalog;
}

export function getAlgorithm(name: string): VisionAlgorithm | undefined {
  return catalog.find((item) => item.name === name);
}

export function setAlgorithmParams(name: string, patch: VisionParams): void {
  const item = getAlgorithm(name);
  if (item === undefined) {
    throw new Error(`unknown vision algorithm: ${name}`);
  }
  item.params = { ...item.params, ...patch };
}

export function setAlgorithmEnabled(name: string, enabled: boolean): void {
  const item = getAlgorithm(name);
  if (item === undefined) {
    throw new Error(`unknown vision algorithm: ${name}`);
  }
  item.enabled = enabled;
}

export function executeEnabled(frame: VisionFrame): void {
  for (const item of catalog) {
    if (item.enabled) {
      item.execute(frame, item.params);
    }
  }
}

export function num(params: VisionParams, key: string, fallback: number): number {
  const value = params[key];
  return typeof value === "number" && Number.isFinite(value) ? value : fallback;
}

export function flag(params: VisionParams, key: string, fallback: boolean): boolean {
  const value = params[key];
  return typeof value === "boolean" ? value : fallback;
}

export function createVisionWorld(width: number, height: number, count: number): VisionWorld {
  const cols = 32;
  const rows = 18;
  const world: VisionWorld = {
    particles: [],
    field: new Float32Array(cols * rows),
    cols,
    rows,
    width,
    height,
  };
  resizeVisionWorld(world, width, height, count);
  return world;
}

export function resizeVisionWorld(world: VisionWorld, width: number, height: number, count: number): void {
  world.width = Math.max(1, width);
  world.height = Math.max(1, height);
  if (world.field.length !== world.cols * world.rows) {
    world.field = new Float32Array(world.cols * world.rows);
  }
  while (world.particles.length < count) {
    world.particles.push(seedParticle(world.width, world.height, world.particles.length));
  }
  if (world.particles.length > count) {
    world.particles.length = count;
  }
}

export function placeParticlesNearOrigins(world: VisionWorld, origins: FieldSource[], targetKey = "well"): void {
  if (origins.length === 0) {
    return;
  }
  for (let i = 0; i < world.particles.length; i += 1) {
    const origin = origins[i % origins.length];
    const u = hash01(`sx:${i}:${origin.x.toFixed(1)}`);
    const v = hash01(`sy:${i}:${origin.y.toFixed(1)}`);
    const particle = world.particles[i];
    particle.x = origin.x + (u - 0.5) * 28;
    particle.y = origin.y + (v - 0.5) * 16;
    particle.vx = 0;
    particle.vy = 0;
    particle.bound = 0;
    particle.targetKey = targetKey;
  }
}

export function projectPoint(x: number, y: number, z: number, origin: Point, focal: number): { x: number; y: number; scale: number; z: number } {
  const depth = Math.max(-0.85, z);
  const scale = focal / (focal + depth);
  return {
    x: origin.x + (x - origin.x) * scale,
    y: origin.y + (y - origin.y) * scale,
    scale,
    z: depth,
  };
}

export function sampleField(world: VisionWorld, x: number, y: number): number {
  const fx = (x / world.width) * (world.cols - 1);
  const fy = (y / world.height) * (world.rows - 1);
  const x0 = Math.max(0, Math.min(world.cols - 2, Math.floor(fx)));
  const y0 = Math.max(0, Math.min(world.rows - 2, Math.floor(fy)));
  const tx = fx - x0;
  const ty = fy - y0;
  const i = y0 * world.cols + x0;
  const a = world.field[i];
  const b = world.field[i + 1];
  const c = world.field[i + world.cols];
  const d = world.field[i + world.cols + 1];
  return a * (1 - tx) * (1 - ty) + b * tx * (1 - ty) + c * (1 - tx) * ty + d * tx * ty;
}

export function addField(world: VisionWorld, x: number, y: number, amount: number): void {
  const cx = Math.round((x / world.width) * (world.cols - 1));
  const cy = Math.round((y / world.height) * (world.rows - 1));
  if (cx < 0 || cy < 0 || cx >= world.cols || cy >= world.rows) {
    return;
  }
  const i = cy * world.cols + cx;
  world.field[i] = Math.min(4, world.field[i] + amount);
}

function seedParticle(width: number, height: number, index: number): VisionParticle {
  const u = hash01(`p:${index}`);
  const v = hash01(`q:${index}`);
  return {
    x: u * width,
    y: v * height,
    z: 0.15 + hash01(`z:${index}`) * 0.7,
    vx: 0,
    vy: 0,
    vz: 0,
    bound: 0,
    life: 0.4 + hash01(`l:${index}`) * 0.6,
    targetKey: "well",
  };
}

function hash01(text: string): number {
  let n = 2166136261;
  for (let i = 0; i < text.length; i += 1) {
    n ^= text.charCodeAt(i);
    n = Math.imul(n, 16777619);
  }
  return ((n >>> 0) % 1000) / 1000;
}

function gauss(seed: number): number {
  const u = Math.max(1e-6, hash01(`u:${seed.toFixed(6)}`));
  const v = hash01(`v:${seed.toFixed(6)}`);
  return Math.sqrt(-2 * Math.log(u)) * Math.cos(Math.PI * 2 * v);
}

function placeholder(_frame: VisionFrame, _params: VisionParams): void {
  // Named slot only; flip enabled and fill execute later.
}

export function loadVisionAlgorithms(): void {
  resetVisionCatalog();
  addAlgorithm({
    name: "concentration_field",
    description: "coarse concentration field with decay and neighbor mixing",
    enabled: true,
    params: { decay: 0.35, inject: 0.9, mix: 0.18 },
    execute: stepConcentration,
  });
  addAlgorithm({
    name: "langevin_brown",
    description: "phase-less Langevin/Brown diffusion with continuous adsorption",
    enabled: true,
    params: { D: 420, T: 1, k_on: 0.55, k_off: 0.22, gamma: 3.2 },
    execute: stepLangevin,
  });
  addAlgorithm({
    name: "depth_project",
    description: "2.5D projection matrix used when drawing, not a post-process stack",
    enabled: true,
    params: { focal: 1.15, nearScale: 1.25, farScale: 0.55 },
    execute: placeholder,
  });
  addAlgorithm({
    name: "gray_scott",
    description: "reaction-diffusion placeholder",
    enabled: false,
    params: { F: 0.037, k: 0.06, Du: 0.16, Dv: 0.08 },
    execute: placeholder,
  });
  addAlgorithm({
    name: "chemotaxis",
    description: "extra concentration-taxis placeholder; mild drift already lives in langevin_brown",
    enabled: false,
    params: { chi: 0.4 },
    execute: placeholder,
  });
  addAlgorithm({
    name: "phase_field",
    description: "phase-field placeholder, kept off to avoid hard interfaces",
    enabled: false,
    params: { epsilon: 0.02, mobility: 0.1 },
    execute: placeholder,
  });
  addAlgorithm({
    name: "curl_noise",
    description: "curl-noise flow placeholder",
    enabled: false,
    params: { scale: 0.002, strength: 40 },
    execute: placeholder,
  });
  addAlgorithm({
    name: "billboard_cloud",
    description: "billboard point-cloud placeholder",
    enabled: false,
    params: { size: 2, count: 0 },
    execute: placeholder,
  });
}

function stepConcentration(frame: VisionFrame, params: VisionParams): void {
  const world = frame.world;
  const decay = num(params, "decay", 0.35);
  const inject = num(params, "inject", 0.9);
  const mix = num(params, "mix", 0.18);
  const dt = Math.max(0, Math.min(0.05, frame.dt));
  for (const source of frame.sources) {
    addField(world, source.x, source.y, inject * source.strength * dt * 8);
  }
  const next = new Float32Array(world.field.length);
  const cols = world.cols;
  const rows = world.rows;
  for (let y = 0; y < rows; y += 1) {
    for (let x = 0; x < cols; x += 1) {
      const i = y * cols + x;
      const left = world.field[y * cols + Math.max(0, x - 1)];
      const right = world.field[y * cols + Math.min(cols - 1, x + 1)];
      const up = world.field[Math.max(0, y - 1) * cols + x];
      const down = world.field[Math.min(rows - 1, y + 1) * cols + x];
      const blended = world.field[i] * (1 - mix) + ((left + right + up + down) * 0.25) * mix;
      next[i] = blended * Math.max(0, 1 - decay * dt);
    }
  }
  world.field.set(next);
}

function stepLangevin(frame: VisionFrame, params: VisionParams): void {
  const world = frame.world;
  const D = Math.max(0, num(params, "D", 420));
  const T = Math.max(0.05, num(params, "T", 1));
  const kOn = Math.max(0, num(params, "k_on", 0.55));
  const kOff = Math.max(0, num(params, "k_off", 0.22));
  const gamma = Math.max(0.2, num(params, "gamma", 3.2));
  const dt = Math.max(0, Math.min(0.05, frame.dt));
  const noise = Math.sqrt(Math.max(0, 2 * D * T * dt));
  const targets = frame.targets ?? [];
  const well = { key: "well", x: frame.geo.nucleusX, y: frame.geo.cy, strength: 0.8 };
  if (targets.length > 0) {
    for (let i = 0; i < world.particles.length; i += 1) {
      const assigned = targets[i % targets.length];
      world.particles[i].targetKey = assigned.key;
    }
  }
  for (let i = 0; i < world.particles.length; i += 1) {
    const p = world.particles[i];
    const target = targets.find((item) => item.key === p.targetKey) ?? targets[0] ?? well;
    const c = sampleField(world, p.x, p.y);
    const bind = kOn * (c + target.strength) * (1 - p.bound) * dt - kOff * p.bound * dt;
    p.bound = Math.max(0, Math.min(1, p.bound + bind));
    const free = 1 - p.bound;
    const fx = (target.x - p.x) * (0.9 + target.strength);
    const fy = (target.y - p.y) * (0.9 + target.strength);
    p.vx += (fx / gamma - p.vx) * dt * 4;
    p.vy += (fy / gamma - p.vy) * dt * 4;
    const tick = i * 17 + target.strength * 10;
    p.x += p.vx * dt + noise * free * gauss(tick + p.x * 0.01);
    p.y += p.vy * dt + noise * free * gauss(tick + p.y * 0.01 + 17);
    p.z += p.vz * dt + noise * 0.0008 * gauss(tick + 31);
    p.z = Math.max(0.05, Math.min(1, p.z));
    p.life = 0.35 + 0.65 * (0.4 + 0.6 * free);
  }
}

export function collectSources(geo: Geo, hubs: Array<{ x: number; y: number; strength: number }>): FieldSource[] {
  const sources: FieldSource[] = [{ x: geo.nucleusX, y: geo.cy, strength: 0.8 }, { x: geo.cx + geo.r1, y: geo.cy, strength: 0.7 }];
  for (const hub of hubs) {
    sources.push({ x: hub.x, y: hub.y, strength: hub.strength });
  }
  return sources;
}

loadVisionAlgorithms();
