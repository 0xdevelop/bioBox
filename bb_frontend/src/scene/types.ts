export type SceneThemeName = "dark" | "light";
export type SceneMode = "idle" | "queued" | "running" | "done";

export type SceneHubKind = "ok" | "wait" | "err" | "";

export type SceneSource = {
  id: string;
  label: string;
  kind: "protein" | "ligand" | "dna" | "rna" | "other";
  detail: string;
  units: number;
};

export type SceneHistoryLine = {
  taskId: string;
  method: string;
  label: string;
  runStatus: string;
  processStatus: string;
  hubId: string;
  kind: SceneHubKind;
  current: boolean;
};

export type SceneHub = {
  id: string;
  title: string;
  lit: boolean;
  kind: SceneHubKind;
  detail: string;
  hint: string;
};

export type SceneSpectrumItem = {
  id: string;
  taskId: string;
  path: string;
  label: string;
  kind: string;
  scoreText: string;
  scores: Record<string, number>;
  size: number;
  weight: number;
  current: boolean;
};

export type SceneTaskSummary = {
  taskId: string;
  method: string;
  runStatus: string;
  processStatus: string;
  progress: number | null;
  progressMessage: string;
  createdAt: string;
  startedAt: string;
  completedAt: string;
  errorMessage: string;
  errorCode: number;
};

export type SceneStructure = {
  label: string;
  atomCount: number;
  text: string;
  secondaryText: string;
};

export type SceneMetrics = {
  tasks: number;
  running: number;
  queued: number;
  done: number;
  failed: number;
  currentId: string;
  currentMethod: string;
  currentStatus: string;
  elapsed: string;
  lastCompletedAt: string;
};

export type SceneState = {
  theme: SceneThemeName;
  idle: boolean;
  mode: SceneMode;
  title: string;
  subtitle: string;
  caption: string;
  metrics: SceneMetrics;
  sources: SceneSource[];
  history: SceneHistoryLine[];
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

export const emptyMetrics = (): SceneMetrics => ({
  tasks: 0, running: 0, queued: 0, done: 0, failed: 0,
  currentId: "", currentMethod: "", currentStatus: "", elapsed: "", lastCompletedAt: "",
});

export const emptySceneState = (theme: SceneThemeName = "dark"): SceneState => ({
  theme,
  idle: true,
  mode: "idle",
  title: "bioBox / FOLD DISPATCH",
  subtitle: "折叠调度中心",
  caption: "",
  metrics: emptyMetrics(),
  sources: [],
  history: [],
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
