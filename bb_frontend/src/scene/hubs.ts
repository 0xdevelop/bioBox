import { asRecord, isTaskDone, taskFromPayload } from "../task_view.ts";
import type { SceneHub, SceneHubKind } from "./types.ts";

const stepTitle: Record<string, string> = {
  accepted: "排队",
  claimed: "领取",
  input_preparation: "输入准备",
  cli_execution: "推理",
  artifact_collection: "产物整理",
  finished: "完成",
};

const statusTitle: Record<string, string> = {
  arguments_validated: "参数校验",
  input_staged: "输入落盘",
  preparation_failed: "输入失败",
  process_exited: "推理返回",
  process_failed: "推理失败",
  process_cancelled: "推理取消",
  launch_failed: "启动失败",
  inspected: "产物检查",
  cif_files_found: "CIF 已找到",
  no_cif_files: "无 CIF",
  err_artifacts_found: "ERR 产物",
  inspection_failed: "检查失败",
};

export function titleForStep(step: string): string {
  return stepTitle[step] ?? step;
}

export function titleForStatus(status: string): string {
  return statusTitle[status] ?? status;
}

type RawStep = {
  step: string;
  kind: string;
  runStatus: string;
  statuses: string[];
  message: string;
};

function readSteps(task: Record<string, unknown> | null): RawStep[] {
  if (task === null) {
    return [];
  }
  const steps = Array.isArray(task.steps) ? task.steps : [];
  const rows: RawStep[] = [];
  for (const step of steps) {
    const row = asRecord(step);
    if (row === null) {
      continue;
    }
    const name = typeof row.step === "string" ? row.step : "";
    if (name === "") {
      continue;
    }
    const statuses = Array.isArray(row.business_statuses)
      ? row.business_statuses.filter((item): item is string => typeof item === "string")
      : [];
    rows.push({
      step: name,
      kind: typeof row.step_kind === "string" ? row.step_kind : "",
      runStatus: typeof row.run_status === "string" ? row.run_status : "",
      statuses,
      message: typeof row.message === "string" ? row.message : "",
    });
  }
  return rows;
}

function hasStep(rows: RawStep[], name: string): RawStep | undefined {
  return rows.find((row) => row.step === name);
}

function hasStatus(rows: RawStep[], status: string): boolean {
  return rows.some((row) => row.statuses.includes(status));
}

function kindFor(lit: boolean, wait: boolean, err: boolean): SceneHubKind {
  if (!lit) {
    return "";
  }
  if (err) {
    return "err";
  }
  if (wait) {
    return "wait";
  }
  return "ok";
}

// Hubs follow the real protenix/pxdesign business+engine steps. "资源核对" is
// not a registered step on these methods, so it is not invented here.
export function hubsFromTask(value: unknown): SceneHub[] {
  const task = taskFromPayload(value);
  const rows = readSteps(task);
  const runStatus = typeof task?.run_status === "string" ? task.run_status : "";
  const processStatus = typeof task?.process_status === "string" ? task.process_status : "";
  const taskId = typeof task?.task_id === "string" ? task.task_id : "";
  if (task === null || (taskId === "" && runStatus === "" && rows.length === 0)) {
    return [];
  }
  const done = isTaskDone(value);
  const failed = done && (processStatus === "failed" || processStatus === "system_error" || processStatus === "cancelled" || (typeof task.error_code === "number" && task.error_code !== 0));
  const accepted = hasStep(rows, "accepted") !== undefined || runStatus !== "";
  const queuedNow = runStatus === "queued";
  const claimed = hasStep(rows, "claimed") !== undefined || runStatus === "running" || done;
  const validated = hasStatus(rows, "arguments_validated") || done;
  const staged = hasStatus(rows, "input_staged") || done;
  const prepFailed = hasStatus(rows, "preparation_failed");
  const inferRow = hasStep(rows, "cli_execution");
  const inferStarted = inferRow !== undefined || runStatus === "running" || done;
  const inferWait = runStatus === "running" && inferRow !== undefined && !inferRow.statuses.includes("process_exited") && !inferRow.statuses.includes("process_failed") && !inferRow.statuses.includes("process_cancelled") && !inferRow.statuses.includes("launch_failed");
  const inferErr = hasStatus(rows, "process_failed") || hasStatus(rows, "launch_failed") || hasStatus(rows, "process_cancelled");
  const collect = hasStep(rows, "artifact_collection");
  const collectLit = collect !== undefined || (done && !prepFailed && !inferErr);
  const finished = hasStep(rows, "finished") !== undefined || done;

  const hubs: SceneHub[] = [
    {
      id: "accepted",
      title: "排队",
      lit: accepted,
      kind: kindFor(accepted, queuedNow, false),
      detail: queuedNow ? "run_status queued" : (taskId !== "" ? `task_id ${taskId}` : ""),
    },
    {
      id: "arguments_validated",
      title: "参数校验",
      lit: validated || prepFailed,
      kind: kindFor(validated || prepFailed, false, prepFailed && !validated),
      detail: hasStatus(rows, "arguments_validated") ? "arguments_validated" : "",
    },
    {
      id: "input_staged",
      title: "输入落盘",
      lit: staged || prepFailed,
      kind: kindFor(staged || prepFailed, false, prepFailed && !staged),
      detail: hasStatus(rows, "input_staged") ? "input_staged" : (prepFailed ? "preparation_failed" : ""),
    },
    {
      id: "cli_execution",
      title: "推理",
      lit: inferStarted || inferErr,
      kind: kindFor(inferStarted || inferErr, inferWait || (runStatus === "running" && !done && inferStarted), inferErr),
      detail: inferRow?.message || (runStatus === "running" ? "run_status running" : ""),
    },
    {
      id: "artifact_collection",
      title: "产物整理",
      lit: collectLit,
      kind: kindFor(collectLit, false, hasStatus(rows, "inspection_failed") || hasStatus(rows, "err_artifacts_found") || hasStatus(rows, "no_cif_files")),
      detail: collect?.message || collect?.statuses.map(titleForStatus).join(" · ") || "",
    },
    {
      id: "finished",
      title: "完成",
      lit: finished,
      kind: kindFor(finished, false, failed),
      detail: finished ? `${runStatus} ${processStatus}`.trim() : "",
    },
  ];
  if (claimed && runStatus === "running" && !inferStarted) {
    hubs[0].kind = hubs[0].lit ? "ok" : "";
  }
  return hubs;
}
