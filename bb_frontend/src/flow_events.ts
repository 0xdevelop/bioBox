import { asRecord, isTaskDone, taskFromPayload } from "./task_view.ts";

export type FlowHubId = "submit" | "queue" | "run" | "done" | "pickup" | "stage";

export type FlowHubKind = "ok" | "wait" | "err" | "";

export type FlowHub = {
  id: FlowHubId;
  title: string;
  lit: boolean;
  kind: FlowHubKind;
  detail: string;
};

export type FlowExtras = {
  artifactsListed?: boolean;
  structureShown?: boolean;
  structureNote?: string;
};

const titles: Record<FlowHubId, string> = {
  submit: "提交",
  queue: "排队",
  run: "运行",
  done: "完成",
  pickup: "取件",
  stage: "结构展示",
};

export function flowHubsFromTask(value: unknown, extras: FlowExtras = {}): FlowHub[] {
  const task = taskFromPayload(value);
  const runStatus = typeof task?.run_status === "string" ? task.run_status : "";
  const processStatus = typeof task?.process_status === "string" ? task.process_status : "";
  const taskId = typeof task?.task_id === "string" ? task.task_id : "";
  const started = typeof task?.started_at === "string" && task.started_at !== "";
  const steps = Array.isArray(task?.steps) ? task.steps : [];
  const stepNames = steps.map((step) => {
    const row = asRecord(step);
    return typeof row?.step === "string" ? row.step : "";
  });
  const submitted = taskId !== "" || runStatus !== "";
  const queued = submitted && (runStatus === "queued" || stepNames.includes("accepted") || started || runStatus === "running" || isTaskDone(value));
  const running = started || runStatus === "running" || stepNames.includes("cli_execution") || isTaskDone(value);
  const done = isTaskDone(value);
  const failed = done && (processStatus === "failed" || processStatus === "system_error" || processStatus === "cancelled" || (typeof task?.error_code === "number" && task.error_code !== 0));
  const hubs: FlowHub[] = [
    hub("submit", submitted, submitted ? "ok" : "", taskId === "" ? "" : `task_id ${taskId}`),
    hub("queue", queued, queued ? (runStatus === "queued" ? "wait" : "ok") : "", runStatus === "queued" ? "queued" : ""),
    hub("run", running, running ? (runStatus === "running" ? "wait" : "ok") : "", runStatus === "running" ? "running" : ""),
    hub("done", done, done ? (failed ? "err" : "ok") : "", done ? `${runStatus} ${processStatus}`.trim() : ""),
    hub("pickup", extras.artifactsListed === true, extras.artifactsListed ? "ok" : "", extras.artifactsListed ? "task.artifacts" : ""),
    hub("stage", extras.structureShown === true, extras.structureShown ? "ok" : "", extras.structureNote ?? ""),
  ];
  return hubs;
}

function hub(id: FlowHubId, lit: boolean, kind: FlowHubKind, detail: string): FlowHub {
  return { id, title: titles[id], lit, kind: lit ? kind : "", detail };
}
