import { describe, expect, test } from "bun:test";
import { buildPXDesignArgs, pdl1Example } from "../job_forms";
import { buildSceneState } from "./from_task";
import { failedStepPrefix, hubIdFromFailedStep, hubsFromTask, unlitHubs } from "./hubs.ts";
import { sourcesFromTask } from "./sources.ts";
import { cubicPoint, layoutGeometry } from "./layout.ts";
import {
  flowDestinationHubId,
  materialDrive,
  sourceConduitFor,
  sourceFieldOrigins,
  sourceMotion,
  sourcePoint,
  visionParticleBudget,
  wiringActive,
} from "./source_link.ts";
import { emptySceneState, type SceneSource, type SceneState, type SceneTaskSummary } from "./types.ts";

function protein(units: number, id = "protein-0"): SceneSource {
  return { id, label: "deca_alanine", kind: "protein", detail: "AAAAAAAAAA  (10 aa)", units };
}

function task(overrides: Partial<SceneTaskSummary>): SceneTaskSummary {
  return {
    taskId: "t-1",
    method: "protenix",
    runStatus: "queued",
    processStatus: "",
    progress: 0,
    progressMessage: "",
    createdAt: "",
    startedAt: "",
    completedAt: "",
    errorMessage: "",
    errorCode: 0,
    ...overrides,
  };
}

function scene(mode: SceneState["mode"], current: SceneTaskSummary | null, sources: SceneSource[], hubId = ""): SceneState {
  const state = emptySceneState("dark");
  state.mode = mode;
  state.idle = current === null;
  state.current = current;
  state.sources = sources;
  state.hubs = unlitHubs();
  if (hubId !== "") {
    for (const hub of state.hubs) {
      if (hub.id === hubId) {
        hub.lit = true;
        hub.kind = mode === "running" ? "wait" : mode === "done" ? "ok" : "wait";
      } else if (mode !== "queued") {
        const order = ["accepted", "arguments_validated", "input_staged", "cli_execution", "artifact_collection", "finished"];
        if (order.indexOf(hub.id) >= 0 && order.indexOf(hub.id) < order.indexOf(hubId)) {
          hub.lit = true;
          hub.kind = "ok";
        }
      }
    }
  }
  return state;
}

describe("failed_step prefix maps onto the flow rail", () => {
  test("parses identifier prefixes and rejects free-text errors", () => {
    expect(failedStepPrefix("protenix.input.validate: invalid residue 'B' at 7")).toBe("protenix.input.validate");
    expect(failedStepPrefix("file.get: not found")).toBe("file.get");
    expect(failedStepPrefix("runtime resource branch unsupported; Python was not started: missing")).toBe("");
    expect(hubIdFromFailedStep("protenix.input.validate")).toBe("arguments_validated");
    expect(hubIdFromFailedStep("pxdesign.input.validate")).toBe("arguments_validated");
    expect(hubIdFromFailedStep("file.get")).toBe("input_staged");
    expect(hubIdFromFailedStep("protenix")).toBe("cli_execution");
    expect(hubIdFromFailedStep("pxdesign")).toBe("cli_execution");
    expect(hubIdFromFailedStep("task.artifacts")).toBe("artifact_collection");
  });

  test("hubsFromTask highlights the prefix node", () => {
    const hubs = hubsFromTask({
      task_id: "x",
      method: "flow.protenix.predict",
      run_status: "done",
      process_status: "failed",
      error_code: 10003,
      error_message: "protenix.input.validate: input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7",
    });
    const node = hubs.find((hub) => hub.id === "arguments_validated");
    expect(node?.kind).toBe("err");
    expect(node?.lit).toBe(true);
  });
});

describe("source-to-stream wiring contract", () => {
  test("source points sit on the bottom rail, closer to the parameter dock than to the well", () => {
    const geo = layoutGeometry(1920, 841, { top: 140, left: 18, right: 80 });
    const point = sourcePoint(geo, 0, 1);
    expect(point.y).toBeGreaterThan(geo.h - 30);
    expect(point.y).toBeLessThan(geo.h);
    expect(point.y).toBeGreaterThan(geo.cy + geo.nucleusR * 0.5);
    expect(point.x).toBeGreaterThan(20);
    expect(point.x).toBeLessThan(geo.nucleusX + geo.nucleusR);
  });

  test("idle has no wiring; queued/running/done conduits start at the source and end at the destination hub", () => {
    const geo = layoutGeometry(1920, 841, { top: 140, left: 18, right: 80 });
    const sources = [protein(10)];
    const idle = scene("idle", null, []);
    expect(wiringActive(idle)).toBe(false);
    expect(flowDestinationHubId(idle)).toBe("");
    expect(sourceConduitFor(geo, idle, 0)).toBeNull();

    const queued = scene("queued", task({ runStatus: "queued" }), sources, "accepted");
    expect(wiringActive(queued)).toBe(true);
    expect(flowDestinationHubId(queued)).toBe("accepted");
    const queuedPath = sourceConduitFor(geo, queued, 0);
    expect(queuedPath).not.toBeNull();
    const q0 = cubicPoint(queuedPath!, 0);
    const q1 = cubicPoint(queuedPath!, 1);
    expect(q0.y).toBeGreaterThan(geo.h - 30);
    expect(q1.y).toBeLessThan(geo.cy);

    const running = scene("running", task({ runStatus: "running", progress: 60 }), sources, "cli_execution");
    expect(flowDestinationHubId(running)).toBe("cli_execution");
    const runningPath = sourceConduitFor(geo, running, 0);
    expect(runningPath).not.toBeNull();
    expect(cubicPoint(runningPath!, 1).y).not.toBeCloseTo(cubicPoint(queuedPath!, 1).y, 0);

    const done = scene("done", task({ runStatus: "done", processStatus: "success", progress: 100 }), sources, "finished");
    expect(flowDestinationHubId(done)).toBe("finished");

    const failed = scene("done", task({
      runStatus: "done",
      processStatus: "failed",
      errorCode: 10003,
      errorMessage: "protenix.input.validate: bad residue",
    }), sources, "finished");
    expect(flowDestinationHubId(failed)).toBe("arguments_validated");
  });

  test("floater speed, count and field strength come from units and task phase, not a shared wander", () => {
    const short = protein(4, "short");
    const long = protein(64, "long");
    const queued = scene("queued", task({ runStatus: "queued" }), [short], "accepted");
    const running = scene("running", task({ runStatus: "running", progress: 80 }), [long], "cli_execution");
    const done = scene("done", task({ runStatus: "done", processStatus: "success", progress: 100 }), [long], "finished");
    const failed = scene("done", task({
      runStatus: "done",
      processStatus: "failed",
      errorCode: 1,
      errorMessage: "protenix: launch failed",
    }), [long], "cli_execution");
    const q = sourceMotion(short, queued);
    const r = sourceMotion(long, running);
    const d = sourceMotion(long, done);
    const f = sourceMotion(long, failed);
    expect(materialDrive(64)).toBeGreaterThan(materialDrive(4));
    expect(r.speed).toBeGreaterThan(q.speed);
    expect(r.speed).toBeGreaterThan(d.speed);
    expect(r.count).toBeGreaterThan(q.count);
    expect(r.fieldStrength).toBeGreaterThan(q.fieldStrength);
    expect(f.reach).toBeLessThan(d.reach);
    expect(f.speed).toBeLessThan(d.speed);
    expect(q.loop).toBe(true);
    expect(r.loop).toBe(true);
    expect(d.loop).toBe(false);
    const origins = sourceFieldOrigins(layoutGeometry(1920, 841, { top: 140, left: 18, right: 80 }), running);
    expect(origins).toHaveLength(1);
    expect(origins[0].key).toBe("source:long");
    expect(origins[0].y).toBeGreaterThan(800);
    const idle = scene("idle", null, [short], "accepted");
    expect(wiringActive(idle)).toBe(false);
    expect(visionParticleBudget(idle)).toBe(0);
    expect(visionParticleBudget(queued)).toBeGreaterThan(0);
    expect(visionParticleBudget(running)).toBeGreaterThan(visionParticleBudget(queued));
    expect(visionParticleBudget(running)).toBeLessThanOrEqual(24);
    expect(sourceMotion(short, idle).count).toBe(0);
  });
});

describe("sourcesFromTask reads official and form-shaped payloads", () => {
  test("a selected target connects to the current task without exposing its file reference", () => {
    const form = buildPXDesignArgs({ ...pdl1Example, targetRef: "bbfile:test-file" });
    if (!form.ok) throw new Error(form.reason);
    const task = { task_id: "test", method: "pxdesign", run_status: "queued", input_payload: form.args };
    const state = buildSceneState({ theme: "dark", tasks: [], currentValue: { task } });
    expect(state.sources).toHaveLength(1);
    expect(state.sources[0].label).toBe(pdl1Example.taskName);
    expect(state.sources[0].units).toBe(pdl1Example.chains.length);
    expect(JSON.stringify(state.sources)).not.toContain("bbfile:");
    expect(wiringActive(state)).toBe(true);
    expect(flowDestinationHubId(state)).toBe("accepted");
  });

  test("a single ion entry activates the connection and keeps its count", () => {
    const sequences = [{ ion: { ion: "MG", count: 2 } }];
    const task = { task_id: "ion", method: "protenix", run_status: "queued", input_payload: JSON.stringify({ input_data: { sequences } }) };
    const state = buildSceneState({ theme: "dark", tasks: [], currentValue: { task } });
    expect(state.sources).toHaveLength(1);
    expect(state.sources[0].units).toBe(2);
    expect(state.sources[0].detail).toContain("MG");
    expect(wiringActive(state)).toBe(true);
  });

  test("incomplete inputs leave the current task disconnected", () => {
    const input_data = { target: { file: "bbfile:test-file" }, sequences: [{ ion: { ion: " " } }] };
    const task = { task_id: "empty", run_status: "queued", input_payload: { input_data } };
    const state = buildSceneState({ theme: "dark", tasks: [], currentValue: { task } });
    expect(state.sources).toEqual([]);
    expect(wiringActive(state)).toBe(false);
  });

  test("accepts input_data as an object (form submit) as well as an array", () => {
    const fromForm = sourcesFromTask({
      task_id: "t",
      method: "protenix",
      run_status: "queued",
      input_payload: { input_data: { name: "deca_alanine", sequences: [{ proteinChain: { count: 1, sequence: "AAAAAAAAAA" } }] }, sample: 1, use_msa: false },
    });
    expect(fromForm).toHaveLength(1);
    expect(fromForm[0].label).toBe("deca_alanine");
    expect(fromForm[0].units).toBe(10);
    expect(fromForm[0].detail).toContain("AAAAAAAAAA");
    const fromArray = sourcesFromTask({
      task: {
        task_id: "t2",
        run_status: "done",
        input_payload: JSON.stringify({ input_data: [{ name: "ten_alanine_ui", sequences: [{ proteinChain: { count: 1, sequence: "AAAAAAAAAA" } }] }] }),
      },
    });
    expect(fromArray).toHaveLength(1);
    expect(fromArray[0].label).toBe("ten_alanine_ui");
    expect(fromArray[0].units).toBe(10);
  });
});
