import { describe, expect, test } from "bun:test";
import { hubsFromTask } from "./hubs.ts";
import { sourcesFromTask } from "./sources.ts";
import { scoresFromConfidence, formatScores, spectrumFromArtifacts, logTailFromText } from "./scores.ts";
import { weightFromScoresOrSize } from "./scores.ts";
import { bandToken } from "./clock.ts";
import { historyLinesFromTasks } from "./sources.ts";
import { lastHubIdFromSummary } from "./hubs.ts";

import { buildSceneState, metricsFromTasks, taskSummaryFromPayload } from "./from_task.ts";

const doneTask = {
  task_id: "ea361473-f13f-46a2-bdd1-6f745f7060aa",
  method: "protenix",
  run_status: "done",
  process_status: "success",
  progress: 100,
  input_payload: {
    use_msa: false,
    input_data: [{ name: "ten_alanine_ui", sequences: [{ proteinChain: { count: 1, sequence: "AAAAAAAAAA", modifications: [] } }] }],
  },
  steps: [
    { step: "accepted", step_kind: "engine", run_status: "queued", business_statuses: [] },
    { step: "claimed", step_kind: "engine", run_status: "running", business_statuses: [] },
    { step: "input_preparation", step_kind: "business", run_status: "running", business_statuses: ["arguments_validated", "input_staged"], message: "输入已暂存到隔离作业目录" },
    { step: "cli_execution", step_kind: "business", run_status: "running", business_statuses: ["process_exited"], message: "CLI 调用已返回" },
    { step: "artifact_collection", step_kind: "business", run_status: "running", business_statuses: ["inspected", "cif_files_found"], message: "仅检查产物存在性" },
    { step: "finished", step_kind: "engine", run_status: "done", business_statuses: [] },
  ],
};

describe("hubsFromTask", () => {
  test("empty input yields unlit pipeline anchors", () => {
    const hubs = hubsFromTask(null);
    expect(hubs).toHaveLength(6);
    expect(hubs.every((h) => !h.lit && h.kind === "")).toBe(true);
    expect(hubsFromTask({}).every((h) => !h.lit)).toBe(true);
  });

  test("queued task lights only queue, not inference", () => {
    const hubs = hubsFromTask({
      task_id: "t1",
      method: "protenix",
      run_status: "queued",
      process_status: "",
      steps: [{ step: "accepted", step_kind: "engine", run_status: "queued", business_statuses: [] }],
    });
    const byId = Object.fromEntries(hubs.map((h) => [h.id, h]));
    expect(byId.accepted.lit).toBe(true);
    expect(byId.accepted.kind).toBe("wait");
    expect(byId.arguments_validated.lit).toBe(false);
    expect(byId.cli_execution.lit).toBe(false);
    expect(byId.finished.lit).toBe(false);
    expect(hubs.some((h) => h.title === "资源核对")).toBe(false);
  });

  test("running inference lights up to 推理 as wait", () => {
    const hubs = hubsFromTask({
      task_id: "t2",
      method: "protenix",
      run_status: "running",
      steps: [
        { step: "accepted", step_kind: "engine", run_status: "queued", business_statuses: [] },
        { step: "claimed", step_kind: "engine", run_status: "running", business_statuses: [] },
        { step: "input_preparation", step_kind: "business", run_status: "running", business_statuses: ["arguments_validated", "input_staged"] },
        { step: "cli_execution", step_kind: "business", run_status: "running", business_statuses: [], message: "running" },
      ],
    });
    const byId = Object.fromEntries(hubs.map((h) => [h.id, h]));
    expect(byId.arguments_validated.lit).toBe(true);
    expect(byId.input_staged.lit).toBe(true);
    expect(byId.cli_execution.lit).toBe(true);
    expect(byId.cli_execution.kind).toBe("wait");
    expect(byId.artifact_collection.lit).toBe(false);
    expect(byId.finished.lit).toBe(false);
  });

  test("successful task lights the full real pipeline", () => {
    const hubs = hubsFromTask(doneTask);
    expect(hubs.map((h) => [h.title, h.kind])).toEqual([
      ["排队", "ok"],
      ["参数校验", "ok"],
      ["输入落盘", "ok"],
      ["推理", "ok"],
      ["产物整理", "ok"],
      ["完成", "ok"],
    ]);
    expect(hubs.every((h) => !h.detail.includes("仅检查") && !h.detail.includes("CLI 调用") && !h.detail.includes("清入") && !h.detail.includes("进入 CLI"))).toBe(true);
    expect(hubs.find((h) => h.id === "artifact_collection")?.hint).toBe("仅检查产物存在性");
  });
});

describe("sources and scores", () => {
  test("reads protein sequence from official input_data", () => {
    const sources = sourcesFromTask(doneTask);
    expect(sources).toHaveLength(1);
    expect(sources[0].kind).toBe("protein");
    expect(sources[0].detail).toContain("AAAAAAAAAA");
    expect(sources[0].label).toBe("ten_alanine_ui");
  });

  test("formats only real numeric confidence fields", () => {
    const scores = scoresFromConfidence({ plddt: 78.2709, ptm: 0.134, iptm: 0, ranking_score: 0.5, fake: "no" });
    expect(scores.plddt).toBeCloseTo(78.2709);
    expect(scores.ptm).toBeCloseTo(0.134);
    expect(formatScores(scores)).toContain("pLDDT 78.3");
    expect(formatScores(scores)).toContain("pTM 0.134");
    expect(formatScores(scores)).not.toContain("ipTM");
  });

  test("spectrum lists cif artifacts with matching scores", () => {
    const items = spectrumFromArtifacts(
      [{ path: "output/a/ten_sample_0.cif", name: "ten_sample_0.cif", kind: "cif", size: 1, content_type: "chemical/x-cif" }],
      { "output/a/ten_sample_0.cif": { plddt: 70, ptm: 0.2 } },
    );
    expect(items[0].label).toBe("sample_0");
    expect(items[0].scoreText).toContain("pLDDT 70.0");
  });

  test("log tail strips ansi and keeps the end", () => {
    expect(logTailFromText("a\n\u001b[31mb\u001b[0m\n", 10)).toEqual(["a", "b"]);
  });
});

describe("buildSceneState", () => {
  test("idle when no current task, even if history exists", () => {
    const state = buildSceneState({
      theme: "dark",
      tasks: [doneTask],
      currentValue: null,
    });
    expect(state.idle).toBe(true);
    expect(state.mode).toBe("idle");
    expect(state.bandLines.some((line) => line.includes("protenix"))).toBe(true);
    expect(state.caption).toBe("");
    expect(state.metrics.done).toBe(1);
    expect(state.history).toHaveLength(1);
    expect(state.history[0]?.hubId).toBe("finished");
  });

  test("done current task carries sources and metrics", () => {
    const state = buildSceneState({
      theme: "dark",
      tasks: [doneTask],
      currentValue: doneTask,
      structureLabel: "sample_0.cif",
      structureAtomCount: 51,
    });
    expect(state.idle).toBe(false);
    expect(state.mode).toBe("done");
    expect(state.hubs.every((h) => h.lit)).toBe(true);
    expect(state.structure?.atomCount).toBe(51);
    expect(state.bandLines.some((line) => line.includes("use_msa false"))).toBe(true);
    expect(metricsFromTasks([taskSummaryFromPayload(doneTask)!]).done).toBe(1);
  });
});

test("sources and scores > parses string input_payload from task.get", () => {
  const payload = {
    task_id: "t-src",
    method: "protenix",
    run_status: "running",
    input_payload: JSON.stringify({
      use_msa: false,
      input_data: [{ name: "ten_alanine_ui", sequences: [{ proteinChain: { sequence: "AAAAAAAAAA", count: 1 } }] }],
    }),
  };
  const sources = sourcesFromTask(payload);
  expect(sources.length).toBe(1);
  expect(sources[0]?.kind).toBe("protein");
  expect(sources[0]?.detail).toContain("AAAAAAAAAA");
  expect(sources[0]?.detail).toContain("10 aa");
});
test("band tokens keep filenames and drop paths", () => {
  expect(bandToken("output/ten_alanine_ui/seed_101/predictions/ten_alanine_ui_sample_0.cif")).toBe("ten_alanine_ui_sample_0.cif");
  expect(bandToken("task ea361473-f13f-46a2-bdd1-6f745f7060aa")).toBe("task ea361473");
});

test("history lines map list statuses to last known hub without inventing running steps", () => {
  expect(lastHubIdFromSummary("queued").hubId).toBe("accepted");
  expect(lastHubIdFromSummary("running").hubId).toBe("");
  expect(lastHubIdFromSummary("done", "success").hubId).toBe("finished");
  expect(lastHubIdFromSummary("done", "cancelled").kind).toBe("err");
  const lines = historyLinesFromTasks([
    { taskId: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", method: "protenix", runStatus: "done", processStatus: "success", progress: 100, progressMessage: "", createdAt: "", startedAt: "", completedAt: "", errorMessage: "", errorCode: 0 },
    { taskId: "bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee", method: "protenix", runStatus: "queued", processStatus: "", progress: 0, progressMessage: "", createdAt: "", startedAt: "", completedAt: "", errorMessage: "", errorCode: 0 },
  ], "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee");
  expect(lines[0]?.current).toBe(true);
  expect(lines[0]?.hubId).toBe("finished");
  expect(lines[1]?.hubId).toBe("accepted");
});

test("spectrum includes all artifact files and weights real scores", () => {
  const items = spectrumFromArtifacts([
    { path: "output/a/ten_sample_0.cif", name: "ten_sample_0.cif", kind: "cif", size: 100, content_type: "chemical/x-cif" },
    { path: "run.log", name: "run.log", kind: "log", size: 50, content_type: "text/plain" },
  ], { "output/a/ten_sample_0.cif": { plddt: 80 } }, "t1", true);
  expect(items).toHaveLength(2);
  expect(items[0]?.weight).toBeCloseTo(0.8);
  expect(items[0]?.current).toBe(true);
  expect(items[1]?.label).toBe("run.log");
  expect(weightFromScoresOrSize({}, 50, 100)).toBeCloseTo(0.16 + 0.84 * 0.5);
});
