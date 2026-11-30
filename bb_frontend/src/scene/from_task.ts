import { artifactsFromPayload } from "../tasks.ts";
import { asRecord, isTaskDone, taskFromPayload } from "../task_view.ts";
import { bandLinesFromTask, sourcesFromTask } from "./sources.ts";
import { hubsFromTask } from "./hubs.ts";
import { spectrumFromArtifacts } from "./scores.ts";
import type { SceneSpectrumItem, SceneState, SceneTaskSummary, SceneThemeName } from "./types.ts";
import { emptySceneState } from "./types.ts";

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
    errorMessage: typeof task.error_message === "string" ? task.error_message : "",
    errorCode: typeof task.error_code === "number" ? task.error_code : 0,
  };
}

export function metricsFromTasks(tasks: SceneTaskSummary[]): SceneState["metrics"] {
  const metrics = { tasks: tasks.length, running: 0, queued: 0, done: 0, failed: 0 };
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
    }
  }
  return metrics;
}

export function captionForState(idle: boolean, current: SceneTaskSummary | null, structureLabel: string): string {
  if (idle || current === null) {
    return "IDLE · 场景氛围不是任务进度。状态只来自服务端返回。结构坐标只来自产物。";
  }
  if (structureLabel !== "") {
    return `核位展示 ${structureLabel} 的真实坐标。旋转/缩放只改变视角，不是折叠过程。`;
  }
  if (current.runStatus === "queued") {
    return `task ${current.taskId} · queued · 排队中。光点只在真实步骤点亮时移动。`;
  }
  if (current.runStatus === "running") {
    const msg = current.progressMessage !== "" ? ` · ${current.progressMessage}` : "";
    return `task ${current.taskId} · running${msg}。不把氛围动效当作推理百分比。`;
  }
  if (current.runStatus === "done") {
    return `task ${current.taskId} · ${current.processStatus || "done"}。`;
  }
  return `task ${current.taskId} · ${current.runStatus}。`;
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
}): SceneState {
  const base = emptySceneState(input.theme);
  const summaries = input.tasks.map((row) => taskSummaryFromPayload(row)).filter((row): row is SceneTaskSummary => row !== null);
  const current = taskSummaryFromPayload(input.currentValue);
  const idle = current === null;
  const sources = sourcesFromTask(input.currentValue);
  const sequence = sources[0]?.detail ?? "";
  const artifacts = input.artifacts !== undefined ? artifactsFromPayload(input.artifacts) : [];
  const spectrum: SceneSpectrumItem[] = spectrumFromArtifacts(artifacts, input.scoresByPath ?? {});
  const structureLabel = input.structureLabel ?? "";
  return {
    ...base,
    theme: input.theme,
    idle,
    metrics: metricsFromTasks(summaries),
    sources,
    hubs: hubsFromTask(input.currentValue),
    bandLines: idle ? ["IDLE"] : bandLinesFromTask(input.currentValue, { logTail: input.logTail, sequence, useMsa: readUseMsa(input.currentValue) }),
    logLines: input.logTail ?? [],
    spectrum,
    selectedSpectrumId: input.selectedSpectrumId ?? spectrum[0]?.id ?? "",
    structure: structureLabel !== "" && (input.structureAtomCount ?? 0) > 0
      ? { label: structureLabel, atomCount: input.structureAtomCount ?? 0, text: structureLabel, secondaryText: "" }
      : null,
    current,
    tasks: summaries,
    resourceNote: input.resourceNote ?? "未查询",
    caption: captionForState(idle, current, structureLabel),
  };
}

function readUseMsa(value: unknown): boolean | null {
  const task = taskFromPayload(value);
  const root = task === null ? null : (asRecord(task.input_payload) ?? asRecord(task.input) ?? task);
  if (root !== null && typeof root.use_msa === "boolean") {
    return root.use_msa;
  }
  return null;
}
