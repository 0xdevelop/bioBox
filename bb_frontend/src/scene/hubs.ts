import { asRecord, isTaskDone, taskFromPayload } from "../task_view.ts";
import type { SceneHub, SceneHubKind } from "./types.ts";
import { formatClock } from "./clock.ts";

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
  startedAt: string;
  completedAt: string;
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
      startedAt: typeof row.started_at === "string" ? row.started_at : "",
      completedAt: typeof row.completed_at === "string" ? row.completed_at : "",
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


export function failedStepPrefix(message: string): string {
  const trimmed = message.trim();
  const cut = trimmed.indexOf(":");
  if (cut <= 0) {
    return "";
  }
  const prefix = trimmed.slice(0, cut).trim();
  if (!/^[A-Za-z][A-Za-z0-9._]*$/.test(prefix)) {
    return "";
  }
  return prefix;
}

export function hubIdFromFailedStep(prefix: string): string {
  const step = prefix.trim().toLowerCase();
  if (step === "") {
    return "";
  }
  if ((HUB_ORDER as readonly string[]).includes(step)) {
    return step;
  }
  if (step.endsWith(".input.validate") || step === "arguments_validated") {
    return "arguments_validated";
  }
  if (step === "file.get" || step === "input_preparation" || step.includes("input_staged") || step.includes("input.stage")) {
    return "input_staged";
  }
  if (step === "protenix" || step === "pxdesign" || step === "cli_execution") {
    return "cli_execution";
  }
  if (step.startsWith("task.") || step.includes("artifact")) {
    return "artifact_collection";
  }
  if (step === "accepted") {
    return "accepted";
  }
  if (step === "finished") {
    return "finished";
  }
  return "";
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
    return unlitHubs();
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
      detail: queuedNow ? "queued" : (statusTime(hasStep(rows, "accepted")) || (taskId !== "" ? shortId(taskId) : "")),
      hint: queuedNow ? "run_status queued" : "",
    },
    {
      id: "arguments_validated",
      title: "参数校验",
      lit: validated || prepFailed,
      kind: kindFor(validated || prepFailed, false, prepFailed && !validated),
      detail: hasStatus(rows, "arguments_validated") ? "arguments_validated" : (prepFailed ? "preparation_failed" : ""),
      hint: "",
    },
    {
      id: "input_staged",
      title: "输入落盘",
      lit: staged || prepFailed,
      kind: kindFor(staged || prepFailed, false, prepFailed && !staged),
      detail: hasStatus(rows, "input_staged") ? "input_staged" : (prepFailed ? "preparation_failed" : ""),
      hint: prepFailed ? messageOf(rows, "input_preparation") : "",
    },
    {
      id: "cli_execution",
      title: "推理",
      lit: inferStarted || inferErr,
      kind: kindFor(inferStarted || inferErr, inferWait || (runStatus === "running" && !done && inferStarted), inferErr),
      detail: inferCode(inferRow, runStatus),
      hint: inferRow?.message || "",
    },
    {
      id: "artifact_collection",
      title: "产物整理",
      lit: collectLit,
      kind: kindFor(collectLit, false, hasStatus(rows, "inspection_failed") || hasStatus(rows, "err_artifacts_found") || hasStatus(rows, "no_cif_files")),
      detail: collect?.statuses[collect.statuses.length - 1] || "",
      hint: collect?.message || "",
    },
    {
      id: "finished",
      title: "完成",
      lit: finished,
      kind: kindFor(finished, false, failed),
      detail: finished ? `${runStatus}${processStatus !== "" ? " " + processStatus : ""}`.trim() : "",
      hint: "",
    },
  ];
  if (claimed && runStatus === "running" && !inferStarted) {
    hubs[0].kind = hubs[0].lit ? "ok" : "";
  }
  const failMessage = typeof task.error_message === "string" ? task.error_message : "";
  const failHub = hubIdFromFailedStep(failedStepPrefix(failMessage));
  if (failHub !== "") {
    for (const hub of hubs) {
      if (hub.id === failHub) {
        hub.lit = true;
        hub.kind = "err";
        if (hub.hint === "") {
          hub.hint = failMessage;
        }
      }
    }
  }
  return hubs;
}

export const HUB_ORDER = ["accepted", "arguments_validated", "input_staged", "cli_execution", "artifact_collection", "finished"] as const;

export function unlitHubs(): SceneHub[] {
  const titles = ["排队", "参数校验", "输入落盘", "推理", "产物整理", "完成"];
  return HUB_ORDER.map((id, i) => ({ id, title: titles[i], lit: false, kind: "" as const, detail: "", hint: "" }));
}

export function shortId(taskId: string): string {
  return taskId.length > 8 ? taskId.slice(0, 8) : taskId;
}

export function lastHubIdFromTask(value: unknown): string {
  let last = "";
  for (const hub of hubsFromTask(value)) {
    if (hub.lit) {
      last = hub.id;
    }
  }
  return last;
}

export function lastHubIdFromSummary(runStatus: string, processStatus = ""): { hubId: string; kind: SceneHubKind } {
  if (runStatus === "queued") {
    return { hubId: "accepted", kind: "wait" };
  }
  if (runStatus === "done") {
    const failed = processStatus === "failed" || processStatus === "system_error" || processStatus === "cancelled";
    return { hubId: "finished", kind: failed ? "err" : "ok" };
  }
  if (runStatus === "running") {
    return { hubId: "", kind: "wait" };
  }
  return { hubId: "", kind: "" };
}

function statusTime(row: RawStep | undefined): string {
  if (row === undefined) {
    return "";
  }
  return formatClock(row.completedAt || row.startedAt);
}

function messageOf(rows: RawStep[], step: string): string {
  return hasStep(rows, step)?.message ?? "";
}

function inferCode(row: RawStep | undefined, runStatus: string): string {
  if (row && row.statuses.length > 0) {
    return row.statuses[row.statuses.length - 1];
  }
  if (runStatus === "running") {
    return "running";
  }
  return "";
}
