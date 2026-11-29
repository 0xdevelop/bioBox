import { expect, test } from "bun:test";
import { flowHubsFromTask } from "./flow_events.ts";

test("no task leaves every hub unlit", () => {
  const hubs = flowHubsFromTask(null);
  expect(hubs.every((hub) => !hub.lit)).toBe(true);
});

test("nested running task.get lights submit/queue/run only from server fields", () => {
  const hubs = flowHubsFromTask({
    task: {
      task_id: "3681d1fe-689a-41e9-8bcd-766eb227e592",
      run_status: "running",
      process_status: "",
      started_at: "2026-11-29T00:03:08Z",
      steps: [{ step: "accepted" }, { step: "cli_execution" }],
    },
  });
  expect(hubs.filter((hub) => hub.lit).map((hub) => hub.id)).toEqual(["submit", "queue", "run"]);
  expect(hubs.find((hub) => hub.id === "done")?.lit).toBe(false);
  expect(hubs.find((hub) => hub.id === "stage")?.lit).toBe(false);
});

test("done success plus real pickup/stage extras lights the rest", () => {
  const hubs = flowHubsFromTask({
    task: {
      task_id: "3681d1fe-689a-41e9-8bcd-766eb227e592",
      run_status: "done",
      process_status: "success",
      started_at: "2026-11-29T00:03:08Z",
    },
  }, { artifactsListed: true, structureShown: true, structureNote: "output/a.cif" });
  expect(hubs.every((hub) => hub.lit)).toBe(true);
  expect(hubs.find((hub) => hub.id === "done")?.kind).toBe("ok");
  expect(hubs.find((hub) => hub.id === "stage")?.detail).toBe("output/a.cif");
});

test("failed terminal state marks done as err and does not invent a structure", () => {
  const hubs = flowHubsFromTask({
    task: { task_id: "t", run_status: "done", process_status: "failed", error_code: 1 },
  });
  expect(hubs.find((hub) => hub.id === "done")).toMatchObject({ lit: true, kind: "err" });
  expect(hubs.find((hub) => hub.id === "stage")?.lit).toBe(false);
});
