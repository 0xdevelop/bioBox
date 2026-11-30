export type SceneThemeName = "dark" | "light";

export type SceneHubKind = "ok" | "wait" | "err" | "";

export type SceneSource = {
  id: string;
  label: string;
  kind: "protein" | "ligand" | "dna" | "rna" | "other";
  detail: string;
};

export type SceneHub = {
  id: string;
  title: string;
  lit: boolean;
  kind: SceneHubKind;
  detail: string;
};

export type SceneSpectrumItem = {
  id: string;
  path: string;
  label: string;
  kind: string;
  scoreText: string;
  scores: Record<string, number>;
};

export type SceneTaskSummary = {
  taskId: string;
  method: string;
  runStatus: string;
  processStatus: string;
  progress: number | null;
  progressMessage: string;
  createdAt: string;
  errorMessage: string;
  errorCode: number;
};

export type SceneStructure = {
  label: string;
  atomCount: number;
  text: string;
  secondaryText: string;
};

export type SceneState = {
  theme: SceneThemeName;
  idle: boolean;
  title: string;
  subtitle: string;
  caption: string;
  metrics: { tasks: number; running: number; queued: number; done: number; failed: number };
  sources: SceneSource[];
  hubs: SceneHub[];
  bandLines: string[];
  logLines: string[];
  spectrum: SceneSpectrumItem[];
  selectedSpectrumId: string;
  structure: SceneStructure | null;
  current: SceneTaskSummary | null;
  tasks: SceneTaskSummary[];
  resourceNote: string;
};

export const emptySceneState = (theme: SceneThemeName = "dark"): SceneState => ({
  theme,
  idle: true,
  title: "bioBox / FOLD DISPATCH",
  subtitle: "折叠调度中心",
  caption: "IDLE · 场景氛围不是任务进度。状态只来自服务端返回。",
  metrics: { tasks: 0, running: 0, queued: 0, done: 0, failed: 0 },
  sources: [],
  hubs: [],
  bandLines: ["IDLE"],
  logLines: [],
  spectrum: [],
  selectedSpectrumId: "",
  structure: null,
  current: null,
  tasks: [],
  resourceNote: "未查询",
});
