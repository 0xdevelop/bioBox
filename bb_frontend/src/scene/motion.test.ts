import { describe, expect, test } from "bun:test";
import { historyMotion, langevinMatrix, listBusinessTargets, spectrumMotion } from "./motion.ts";
import { emptySceneState, type SceneHistoryLine, type SceneSpectrumItem, type SceneTaskSummary } from "./types.ts";

const runningTask = (progress: number): SceneTaskSummary => ({
  taskId: "t-run",
  method: "protenix",
  runStatus: "running",
  processStatus: "cli_execution",
  progress,
  progressMessage: "",
  createdAt: "",
  startedAt: "",
  completedAt: "",
  errorMessage: "",
  errorCode: 0,
});

describe("business motion", () => {
  test("history floater speed follows run status and progress, not a hash jitter", () => {
    const queued: SceneHistoryLine = { taskId: "a", method: "protenix", label: "q", runStatus: "queued", processStatus: "", hubId: "accepted", kind: "wait", current: true };
    const mid: SceneHistoryLine = { taskId: "t-run", method: "protenix", label: "r", runStatus: "running", processStatus: "cli_execution", hubId: "cli_execution", kind: "wait", current: true };
    const done: SceneHistoryLine = { taskId: "b", method: "protenix", label: "d", runStatus: "done", processStatus: "success", hubId: "finished", kind: "ok", current: false };
    const failed: SceneHistoryLine = { taskId: "c", method: "protenix", label: "f", runStatus: "failed", processStatus: "failed", hubId: "cli_execution", kind: "err", current: false };
    const slow = historyMotion(queued, { ...runningTask(0), taskId: "a", runStatus: "queued", processStatus: "" });
    const later = historyMotion(mid, runningTask(80));
    const early = historyMotion(mid, runningTask(10));
    const settled = historyMotion(done, { ...runningTask(100), taskId: "b", runStatus: "done" });
    const err = historyMotion(failed, { ...runningTask(0), taskId: "c", runStatus: "failed", errorCode: 1, errorMessage: "x" });
    expect(later.speed).toBeGreaterThan(early.speed);
    expect(early.speed).toBeGreaterThan(slow.speed);
    expect(settled.loop).toBe(false);
    expect(err.loop).toBe(false);
    expect(err.speed).toBeLessThan(early.speed);
    expect(later.count).toBe(3);
    expect(settled.count).toBe(1);
  });

  test("spectrum dash speed and reach follow real weights and current selection", () => {
    const weak: SceneSpectrumItem = { id: "1", taskId: "t", path: "a.cif", label: "a", kind: "cif", scoreText: "pLDDT 40.0", scores: { plddt: 40 }, size: 10, weight: 0.4, current: false };
    const strong: SceneSpectrumItem = { id: "2", taskId: "t", path: "b.cif", label: "b", kind: "cif", scoreText: "pLDDT 90.0", scores: { plddt: 90 }, size: 10, weight: 0.9, current: true };
    const a = spectrumMotion(weak);
    const b = spectrumMotion(strong);
    expect(b.speed).toBeGreaterThan(a.speed);
    expect(b.reach).toBeGreaterThan(a.reach);
    expect(b.count).toBe(3);
    expect(a.count).toBe(1);
  });

  test("langevin params and targets come from task metrics, not a free wander default only", () => {
    const idle = emptySceneState("dark");
    const busy = emptySceneState("dark");
    busy.mode = "running";
    busy.metrics = { ...busy.metrics, running: 1, tasks: 2 };
    busy.current = runningTask(70);
    busy.hubs = [
      { id: "accepted", title: "排队", lit: true, kind: "ok", detail: "", hint: "" },
      { id: "cli_execution", title: "推理", lit: true, kind: "wait", detail: "running", hint: "" },
    ];
    busy.history = [{ taskId: "t-run", method: "protenix", label: "r", runStatus: "running", processStatus: "cli_execution", hubId: "cli_execution", kind: "wait", current: true }];
    const idleP = langevinMatrix(idle);
    const busyP = langevinMatrix(busy);
    expect(busyP.T).toBeGreaterThan(idleP.T);
    expect(busyP.D).toBeGreaterThan(idleP.D);
    expect(listBusinessTargets(idle).every((item) => item.kind === "well")).toBe(true);
    expect(listBusinessTargets(busy).some((item) => item.kind === "history" && item.id === "cli_execution")).toBe(true);
  });
});
