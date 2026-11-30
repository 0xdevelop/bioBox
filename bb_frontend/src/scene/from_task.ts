import { artifactsFromPayload, type ArtifactInfo } from "../tasks.ts";
import { asRecord, taskFromPayload } from "../task_view.ts";
import { bandLinesFromTask, historyLinesFromTasks, sourcesFromTask } from "./sources.ts";
import { hubsFromTask, lastHubIdFromTask, shortId } from "./hubs.ts";
import { spectrumFromArtifacts } from "./scores.ts";
import { formatClock, formatElapsed } from "./clock.ts";
import type { SceneMetrics, SceneSpectrumItem, SceneState, SceneTaskSummary, SceneThemeName } from "./types.ts";
import { emptyMetrics, emptySceneState, type SceneMode } from "./types.ts";

export function taskSummaryFromPayload(value: unknown): SceneTaskSummary | null {
  const task = taskFromPayload(value);
  if (task === null || (typeof task.task_id !== "string" && typeof task.method !== "string")) {
    return null;
  }
  return {
    taskId: typeof task.task_id === "string" ? task.task_id : "",
    method: typeof task.method === "string" ? task.method : "",
    runStatus: typeof task.run_status === "string" ? task.run_status : "",
    processStatus: typeof task.process_status === "string" ? task.process_status : "",
    progress: typeof task.progress === "number" ? task.progress : null,
    progressMessage: typeof task.progress_message === "string" ? task.progress_message : "",
    createdAt: typeof task.created_at === "string" ? task.created_at : "",
    startedAt: typeof task.started_at === "string" ? task.started_at : "",
    completedAt: typeof task.completed_at === "string" ? task.completed_at : "",
    errorMessage: typeof task.error_message === "string" ? task.error_message : "",
    errorCode: typeof task.error_code === "number" ? task.error_code : 0,
  };
}

export function metricsFromTasks(tasks: SceneTaskSummary[], current: SceneTaskSummary | null = null, now = Date.now()): SceneMetrics {
  const metrics = emptyMetrics();
  metrics.tasks = tasks.length;
  let lastDone = "";
  for (const task of tasks) {
    if (task.runStatus === "running") {
      metrics.running += 1;
    } else if (task.runStatus === "queued") {
      metrics.queued += 1;
    } else if (task.runStatus === "done") {
      metrics.done += 1;
      if (task.processStatus === "failed" || task.processStatus === "system_error" || task.processStatus === "cancelled" || task.errorCode !== 0) {
        metrics.failed += 1;
      }
      if (task.completedAt !== "" && (lastDone === "" || Date.parse(task.completedAt) > Date.parse(lastDone))) {
        lastDone = task.completedAt;
      }
    }
  }
  if (current !== null) {
    metrics.currentId = shortId(current.taskId);
    metrics.currentMethod = current.method;
    metrics.currentStatus = current.processStatus !== "" ? `${current.runStatus}/${current.processStatus}` : current.runStatus;
    metrics.elapsed = formatElapsed(current.startedAt || current.createdAt, current.completedAt, now);
  }
  metrics.lastCompletedAt = formatClock(lastDone);
  return metrics;
}

export type HistoryBundle = {
  taskId: string;
  artifacts: ArtifactInfo[];
  scoresByPath: Record<string, Record<string, number>>;
};


function modeFromCurrent(current: SceneTaskSummary | null): SceneMode {
  if (current === null) {
    return "idle";
  }
  if (current.runStatus === "queued") {
    return "queued";
  }
  if (current.runStatus === "running") {
    return "running";
  }
  if (current.runStatus === "done") {
    return "done";
  }
  return "idle";
}

export function buildSceneState(input: {
  theme: SceneThemeName;
  tasks: Record<string, unknown>[];
  currentValue: unknown;
  artifacts?: unknown;
  scoresByPath?: Record<string, Record<string, number>>;
  logTail?: string[];
  structureLabel?: string;
  structureAtomCount?: number;
  selectedSpectrumId?: string;
  resourceNote?: string;
  historyBundles?: HistoryBundle[];
  lastHubByTaskId?: Record<string, string>;
}): SceneState {
  const base = emptySceneState(input.theme);
  const summaries = input.tasks.map((row) => taskSummaryFromPayload(row)).filter((row): row is SceneTaskSummary => row !== null);
  const current = taskSummaryFromPayload(input.currentValue);
  const idle = current === null;
  const sources = sourcesFromTask(input.currentValue);
  const sequence = sources[0]?.detail ?? "";
  const currentId = current?.taskId ?? "";
  const currentArtifacts = input.artifacts !== undefined ? artifactsFromPayload(input.artifacts) : [];
  const spectrum: SceneSpectrumItem[] = [];
  const seen = new Set<string>();
  const pushAll = (items: SceneSpectrumItem[]) => {
    for (const item of items) {
      if (seen.has(item.id)) {
        continue;
      }
      seen.add(item.id);
      spectrum.push(item);
    }
  };
  for (const bundle of input.historyBundles ?? []) {
    pushAll(spectrumFromArtifacts(bundle.artifacts, bundle.scoresByPath, bundle.taskId, bundle.taskId === currentId && currentId !== ""));
  }
  if (currentArtifacts.length > 0) {
    pushAll(spectrumFromArtifacts(currentArtifacts, input.scoresByPath ?? {}, currentId, currentId !== ""));
  }
  const structureLabel = input.structureLabel ?? "";
  const lastHubByTaskId = { ...(input.lastHubByTaskId ?? {}) };
  if (currentId !== "") {
    const fromCurrent = lastHubIdFromTask(input.currentValue);
    if (fromCurrent !== "") {
      lastHubByTaskId[currentId] = fromCurrent;
    }
  }
  const logLines = input.logTail ?? [];
  const history = historyLinesFromTasks(summaries, currentId, lastHubByTaskId);
  return {
    ...base,
    theme: input.theme,
    idle,
    mode: modeFromCurrent(current),
    metrics: metricsFromTasks(summaries, current),
    sources,
    history,
    hubs: hubsFromTask(input.currentValue),
    bandLines: idle
      ? history.map((row) => row.label).filter((line) => line !== "")
      : bandLinesFromTask(input.currentValue, { logTail: logLines, sequence, useMsa: readUseMsa(input.currentValue) }),
    logLines,
    spectrum,
    selectedSpectrumId: input.selectedSpectrumId ?? spectrum.find((item) => item.current)?.id ?? spectrum[0]?.id ?? "",
    structure: structureLabel !== "" && (input.structureAtomCount ?? 0) > 0
      ? { label: structureLabel, atomCount: input.structureAtomCount ?? 0, text: structureLabel, secondaryText: "" }
      : null,
    current,
    tasks: summaries,
    resourceNote: input.resourceNote ?? "未查询",
    caption: "",
  };
}

function readUseMsa(value: unknown): boolean | null {
  const task = taskFromPayload(value);
  const root = task === null ? null : (asRecord(task.input_payload) ?? asRecord(task.input) ?? task);
  if (root !== null && typeof root.use_msa === "boolean") {
    return root.use_msa;
  }
  if (typeof value === "object" && value !== null) {
    const parsed = asRecord((task as { input_payload?: unknown } | null)?.input_payload);
    if (parsed !== null && typeof parsed.use_msa === "boolean") {
      return parsed.use_msa;
    }
  }
  return null;
}
