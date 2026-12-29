import "./styles.css";
import { callTool, clearSession, hasSession, restoreSession, saveSession } from "./api.ts";
import { canManage, clearVerifiedRole, rememberVerifiedRole } from "./access.ts";
import { pathForPage, routeFromPath, type AppPage } from "./routes.ts";
import {
  buildProtenixArgs,
  buildPXDesignArgs,
  bytesToBase64,
  decaAlanineExample,
  entityKinds,
  ligandFileAllowed,
  pdl1Example,
  structureFileAllowed,
  type BuildResult,
  type ChainRow,
  type EntityKind,
  type EntityRow,
  type ProtenixForm,
  type PXDesignForm,
} from "./job_forms.ts";
import { buildSceneState, type HistoryBundle } from "./scene/from_task.ts";
import { lastHubIdFromTask } from "./scene/hubs.ts";
import { mountDispatchScene } from "./scene/mount.ts";
import { confidencePathForSample, logTailFromText, scoresFromConfidence } from "./scene/scores.ts";
import type { SceneThemeName } from "./scene/types.ts";
import {
  artifactFileFromPayload,
  artifactsFromPayload,
  canCancelTask,
  canListArtifacts,
  decodeBase64Content,
  tasksFromListPayload,
} from "./tasks.ts";
import { asRecord, isTaskDone, taskFromPayload } from "./task_view.ts";
import {
  emptyView,
  errorView,
  resourceAvailabilityFor,
  resourceAdminView,
  resourcePollDelay,
  resourceTransferActive,
  loadingView,
  readyView,
  renderResourcePanel,
  setsFromPayload,
  snapshotFromPayload,
  type ResourceSnapshotView,
} from "./resource_panel.ts";

type JobName = "protenix" | "pxdesign";
type JobView = {
  resource: string;
  method: string;
  lines: string[];
  taskId: string;
  abort: AbortController | null;
  ticket: number;
};

const jobs: Record<JobName, JobView> = {
  protenix: { resource: "protenix.v1", method: "flow.protenix.predict", lines: ["idle"], taskId: "", abort: null, ticket: 0 },
  pxdesign: { resource: "pxdesign.preview", method: "flow.pxdesign.design", lines: ["idle"], taskId: "", abort: null, ticket: 0 },
};

function bbFrontendRequireElement<T extends HTMLElement>(selector: string, elementType: new () => T): T {
  const element = document.querySelector(selector);
  if (!(element instanceof elementType)) {
    throw new Error(`前端控件缺失或类型不匹配（${selector}，需要 ${elementType.name}）`);
  }
  return element;
}

const loginScreen = bbFrontendRequireElement("#login-screen", HTMLElement);
const appShell = bbFrontendRequireElement("#app-shell", HTMLElement);
const pageBusiness = bbFrontendRequireElement("#page-business", HTMLElement);
const pageManage = bbFrontendRequireElement("#page-manage", HTMLElement);
const navBusiness = bbFrontendRequireElement("#nav-business", HTMLAnchorElement);
const navManage = bbFrontendRequireElement("#nav-manage", HTMLAnchorElement);
const manageAccess = bbFrontendRequireElement("#manage-access", HTMLElement);
const manageInstanceDl = bbFrontendRequireElement("#manage-instance-dl", HTMLElement);
const manageBack = bbFrontendRequireElement("#manage-back", HTMLAnchorElement);
const loginForm = bbFrontendRequireElement("#login-form", HTMLFormElement);
const loginState = bbFrontendRequireElement("#login-state", HTMLElement);
const logoutButton = bbFrontendRequireElement("#logout-submit", HTMLButtonElement);
const protenixForm = bbFrontendRequireElement("#protenix-form", HTMLFormElement);
const pxdesignForm = bbFrontendRequireElement("#pxdesign-form", HTMLFormElement);
const protenixEntities = bbFrontendRequireElement("#protenix-entities", HTMLElement);
const protenixAddEntity = bbFrontendRequireElement("#protenix-add-entity", HTMLButtonElement);
const protenixExample = bbFrontendRequireElement("#protenix-example", HTMLButtonElement);
const pxdesignChains = bbFrontendRequireElement("#pxdesign-chains", HTMLElement);
const pxdesignAddChain = bbFrontendRequireElement("#pxdesign-add-chain", HTMLButtonElement);
const pxdesignExample = bbFrontendRequireElement("#pxdesign-example", HTMLButtonElement);
const bbFrontendTargetInput = bbFrontendRequireElement('#pxdesign-form input[name="target"]', HTMLInputElement);
const pxdesignFileName = bbFrontendRequireElement("#pxdesign-file-name", HTMLElement);
const protenixOutput = bbFrontendRequireElement("#protenix-output", HTMLElement);
const pxdesignOutput = bbFrontendRequireElement("#pxdesign-output", HTMLElement);
const protenixValidate = bbFrontendRequireElement("#protenix-validate", HTMLElement);
const pxdesignValidate = bbFrontendRequireElement("#pxdesign-validate", HTMLElement);
const protenixPreview = bbFrontendRequireElement("#protenix-preview", HTMLElement);
const pxdesignPreview = bbFrontendRequireElement("#pxdesign-preview", HTMLElement);
const sceneRoot = bbFrontendRequireElement("#scene-root", HTMLElement);
const sceneCanvas = bbFrontendRequireElement("#scene-canvas", HTMLCanvasElement);
const sceneNucleus = bbFrontendRequireElement("#scene-nucleus", HTMLElement);
const sceneMetrics = bbFrontendRequireElement("#scene-metrics", HTMLElement);
const sceneCaption = bbFrontendRequireElement("#scene-caption", HTMLElement);
const sceneFps = bbFrontendRequireElement("#scene-fps", HTMLElement);
const themeToggle = bbFrontendRequireElement("#theme-toggle", HTMLButtonElement);
const sceneReset = bbFrontendRequireElement("#scene-reset", HTMLButtonElement);
const structureSelect = bbFrontendRequireElement("#structure-select", HTMLSelectElement);
const instrumentLog = bbFrontendRequireElement("#instrument-log", HTMLElement);
const instrumentResource = bbFrontendRequireElement("#instrument-resource", HTMLElement);
const resourceAvailability = bbFrontendRequireElement("#resource-availability", HTMLElement);
let resourceRequest = 0;
let availabilityRequest = 0;
const refreshBusinessResource = bbFrontendRequireElement("#refresh-business-resource", HTMLButtonElement);
const dockTabs = bbFrontendRequireElement("#dock-tabs", HTMLElement);
const instrumentDock = bbFrontendRequireElement("#instrument-dock", HTMLElement);
const taskList = bbFrontendRequireElement("#task-list", HTMLElement);
const taskDetail = bbFrontendRequireElement("#task-detail", HTMLElement);
const refreshTasks = bbFrontendRequireElement("#refresh-tasks", HTMLButtonElement);
const manageTools = bbFrontendRequireElement("#manage-tools", HTMLElement);
const userList = bbFrontendRequireElement("#user-list", HTMLElement);
const refreshUsers = bbFrontendRequireElement("#refresh-users", HTMLButtonElement);
const adminTaskList = bbFrontendRequireElement("#admin-task-list", HTMLElement);
const adminTaskDetail = bbFrontendRequireElement("#admin-task-detail", HTMLElement);
const refreshAdminTasks = bbFrontendRequireElement("#refresh-admin-tasks", HTMLButtonElement);
const resourceSet = bbFrontendRequireElement("#resource-set", HTMLSelectElement);
const resourceStatus = bbFrontendRequireElement("#resource-status", HTMLButtonElement);
const resourcePrepare = bbFrontendRequireElement("#resource-prepare", HTMLButtonElement);
const resourceDetail = bbFrontendRequireElement("#resource-detail", HTMLElement);
let resourceAdminRequest = 0;
let resourcePollTimer: number | undefined;
const resourceAcceptedTasks = new Map<string, string>();
let resourceConfirmation: { set: string; token: string } | null = null;
const sessionList = bbFrontendRequireElement("#session-list", HTMLElement);
const refreshSessions = bbFrontendRequireElement("#refresh-sessions", HTMLButtonElement);

// 同一次选择的校验、预览和提交共用上传结果，换文件即失效。
let bbFrontendTargetUpload: Promise<string | null> | null = null;
const bbFrontendResetTarget = () => {
  bbFrontendTargetUpload = null;
  pxdesignFileName.textContent = "";
  pxdesignPreview.textContent = "";
  pxdesignValidate.textContent = "";
  delete pxdesignValidate.dataset.state;
};

fillProtenixForm(decaAlanineExample);
fillPXDesignForm(pdl1Example);

type StageBinding = {
  taskId: string;
  taskValue: unknown;
  artifacts: ReturnType<typeof artifactsFromPayload>;
  scoresByPath: Record<string, Record<string, number>>;
  logTail: string[];
  structureLabel: string;
  structureAtomCount: number;
  selectedSpectrumId: string;
  listedTasks: Record<string, unknown>[];
  resourceNote: string;
  inputHint: unknown;
  historyByTask: Record<string, ReturnType<typeof artifactsFromPayload>>;
  lastHubByTaskId: Record<string, string>;
};

const stageBinding: StageBinding = {
  taskId: "",
  taskValue: null,
  artifacts: [],
  scoresByPath: {},
  logTail: [],
  structureLabel: "",
  structureAtomCount: 0,
  selectedSpectrumId: "",
  listedTasks: [],
  resourceNote: "未查询",
  inputHint: null,
  historyByTask: {},
  lastHubByTaskId: {},
};

let sceneTheme: SceneThemeName = "dark";
const dispatchScene = mountDispatchScene(sceneRoot, sceneNucleus, sceneCanvas, {
  onSelectSpectrum(path, taskId) {
    void selectSpectrum(path, taskId);
  },
  onError(message) {
    sceneCaption.textContent = message;
  },
});


function mergeInputHint(value: unknown, hint: unknown): unknown {
  if (hint === null || hint === undefined) {
    return value;
  }
  const task = asRecord(value);
  if (task === null) {
    return value;
  }
  const inner = asRecord(task.task) ?? task;
  if (inner.input_payload !== undefined || inner.input_data !== undefined || inner.input !== undefined) {
    return value;
  }
  if (asRecord(task.task) !== null) {
    return { ...task, task: { ...inner, input_payload: hint } };
  }
  return { ...inner, input_payload: hint };
}


function historyBundlesFromCache(): HistoryBundle[] {
  const bundles: HistoryBundle[] = [];
  for (const [taskId, artifacts] of Object.entries(stageBinding.historyByTask)) {
    bundles.push({ taskId, artifacts, scoresByPath: stageBinding.scoresByPath });
  }
  return bundles;
}

function publishScene(): void {
  const state = buildSceneState({
    theme: sceneTheme,
    tasks: stageBinding.listedTasks,
    currentValue: mergeInputHint(stageBinding.taskValue, stageBinding.inputHint),
    artifacts: { artifacts: stageBinding.artifacts },
    scoresByPath: stageBinding.scoresByPath,
    logTail: stageBinding.logTail,
    structureLabel: stageBinding.structureLabel,
    structureAtomCount: stageBinding.structureAtomCount,
    selectedSpectrumId: stageBinding.selectedSpectrumId,
    resourceNote: stageBinding.resourceNote,
    historyBundles: historyBundlesFromCache(),
    lastHubByTaskId: stageBinding.lastHubByTaskId,
  });
  dispatchScene.setState(state);
  sceneCaption.textContent = "";
  sceneReset.hidden = state.structure === null;
  instrumentLog.textContent = state.logLines.length > 0 ? state.logLines.join("\n") : "";
  renderSceneMetrics(state.metrics);
}

function renderSceneMetrics(metrics: { tasks: number; running: number; queued: number; done: number; failed: number; currentId: string; currentMethod: string; currentStatus: string; elapsed: string; lastCompletedAt: string }): void {
  const rows: Array<[string, string, boolean]> = [
    ["TASKS", String(metrics.tasks), false],
    ["RUNNING", String(metrics.running), false],
    ["QUEUED", String(metrics.queued), false],
    ["DONE", String(metrics.done), false],
    ["FAILED", String(metrics.failed), false],
  ];
  const currentBits = [metrics.currentId, metrics.currentMethod, metrics.currentStatus, metrics.elapsed !== "" ? metrics.elapsed : ""].filter((bit) => bit !== "");
  if (currentBits.length > 0) {
    rows.push(["CURRENT", currentBits.join("  ·  "), true]);
  }
  if (metrics.lastCompletedAt !== "") {
    rows.push(["LAST DONE", metrics.lastCompletedAt, true]);
  }
  sceneMetrics.replaceChildren();
  for (const [title, value, wide] of rows) {
    const item = document.createElement("div");
    const dt = document.createElement("dt");
    dt.textContent = title;
    const dd = document.createElement("dd");
    dd.textContent = value;
    if (wide) {
      dd.className = "metric-wide";
    }
    item.append(dt, dd);
    sceneMetrics.append(item);
  }
}

function bindTaskToStage(taskId: string, value: unknown): void {
  if (taskId !== stageBinding.taskId) {
    clearStructure();
    stageBinding.taskId = taskId;
    stageBinding.artifacts = [];
    stageBinding.scoresByPath = {};
    stageBinding.logTail = [];
    stageBinding.selectedSpectrumId = "";
  }
  stageBinding.taskValue = value;
  const last = lastHubIdFromTask(value);
  if (last !== "" && taskId !== "") {
    stageBinding.lastHubByTaskId[taskId] = last;
  }
  publishScene();
  if (taskId !== "") {
    void refreshTaskLog(taskId);
  }
}

function clearStructure(): void {
  dispatchScene.clearStructure();
  structureSelect.replaceChildren();
  structureSelect.disabled = true;
  stageBinding.structureLabel = "";
  stageBinding.structureAtomCount = 0;
  sceneReset.hidden = true;
}

function structurePaths(artifacts: ReturnType<typeof artifactsFromPayload>): string[] {
  return artifacts
    .filter((item) => item.kind === "cif" || item.kind === "pdb" || item.path.endsWith(".cif") || item.path.endsWith(".pdb"))
    .map((item) => item.path);
}

function decodeArtifactText(value: unknown): string | null {
  const file = artifactFileFromPayload(value);
  if (file === null) {
    return null;
  }
  return new TextDecoder().decode(decodeBase64Content(file.content));
}

function sampleIdForPath(path: string): string {
  return path;
}

async function showStructure(taskId: string, path: string): Promise<void> {
  const outcome = await callTool("task.artifact", { task_id: taskId, path });
  if (outcome.isError) {
    sceneCaption.textContent = "结构产物读取失败";
    return;
  }
  const text = decodeArtifactText(outcome.value);
  if (text === null) {
    sceneCaption.textContent = "产物内容无法解码，未绘制结构。";
    return;
  }
  const shown = dispatchScene.showStructure(text, `TASK ${taskId} / ${path}`);
  if (shown.atomCount === 0) {
    clearStructure();
    stageBinding.structureLabel = "";
    sceneCaption.textContent = `${path} 没有原子记录，未用随机点冒充。`;
    publishScene();
    return;
  }
  stageBinding.structureLabel = path;
  stageBinding.structureAtomCount = shown.atomCount;
  stageBinding.selectedSpectrumId = sampleIdForPath(path);
  structureSelect.value = path;
  sceneReset.hidden = false;
  publishScene();
}

async function loadConfidenceScores(taskId: string, artifacts: ReturnType<typeof artifactsFromPayload>): Promise<void> {
  for (const path of structurePaths(artifacts)) {
    const conf = confidencePathForSample(artifacts, path);
    if (conf === null || stageBinding.scoresByPath[path] !== undefined) {
      continue;
    }
    const outcome = await callTool("task.artifact", { task_id: taskId, path: conf });
    if (outcome.isError) {
      continue;
    }
    const text = decodeArtifactText(outcome.value);
    if (text === null) {
      continue;
    }
    try {
      stageBinding.scoresByPath[path] = scoresFromConfidence(JSON.parse(text));
    } catch {
      // 只使用能解析的真实 confidence JSON。
    }
  }
}

async function loadRunLog(taskId: string, artifacts: ReturnType<typeof artifactsFromPayload>): Promise<void> {
  const logPath = artifacts.find((item) => item.path === "run.log" || item.path.endsWith("/run.log") || item.path.endsWith("run.log"))?.path;
  if (logPath === undefined) {
    return;
  }
  const outcome = await callTool("task.artifact", { task_id: taskId, path: logPath });
  if (outcome.isError) {
    return;
  }
  const text = decodeArtifactText(outcome.value);
  if (text === null) {
    return;
  }
  stageBinding.logTail = logTailFromText(text, 24);
}

// 已完成任务经只读组合 flow.task.result 一次取回 task、产物清单与首选结构；未成功结束或组合失败时返回 null，由调用方退回 task.artifacts。
async function completedTaskResult(taskId: string): Promise<{ artifacts: ReturnType<typeof artifactsFromPayload>; topPath: string; topText: string | null } | null> {
  const outcome = await callTool("flow.task.result", { task_id: taskId });
  if (outcome.isError) {
    return null;
  }
  const body = asRecord(outcome.value);
  const task = asRecord(body?.task);
  if (body === null || task?.run_status !== "done" || task.process_status !== "success" || !Array.isArray(body.artifacts)) {
    return null;
  }
  const top = asRecord(body.top_structure);
  return {
    artifacts: artifactsFromPayload({ artifacts: body.artifacts }),
    topPath: typeof top?.path === "string" ? top.path : "",
    topText: top === null ? null : decodeArtifactText(body.top_structure),
  };
}

async function loadStageArtifacts(taskId: string, autoShow: boolean): Promise<void> {
  const completed = taskId === "" ? null : await completedTaskResult(taskId);
  let outcome: { isError: boolean; value: unknown } | null = null;
  if (completed === null) {
    outcome = await callTool("task.artifacts", { task_id: taskId });
    if (outcome.isError) {
      return;
    }
  }
  const artifacts = completed === null ? artifactsFromPayload(outcome?.value) : completed.artifacts;
  stageBinding.artifacts = artifacts;
  if (taskId !== "") {
    stageBinding.historyByTask[taskId] = artifacts;
  }
  const paths = structurePaths(artifacts);
  structureSelect.replaceChildren();
  if (paths.length === 0) {
    const option = document.createElement("option");
    option.value = "";
    option.textContent = "没有 CIF/PDB 产物";
    structureSelect.append(option);
    structureSelect.disabled = true;
  } else {
    for (const path of paths) {
      const option = document.createElement("option");
      option.value = path;
      option.textContent = path;
      structureSelect.append(option);
    }
    structureSelect.disabled = false;
  }
  await loadConfidenceScores(taskId, artifacts);
  await loadRunLog(taskId, artifacts);
  publishScene();
  if (autoShow && paths.length > 0) {
    const top = completed !== null && completed.topText !== null && paths.includes(completed.topPath) ? completed.topPath : paths[0];
    structureSelect.value = top;
    if (completed !== null && top === completed.topPath && completed.topText !== null) {
      showStructureText(taskId, top, completed.topText);
    } else {
      await showStructure(taskId, top);
    }
  }
}

function showStructureText(taskId: string, path: string, text: string): void {
  const shown = dispatchScene.showStructure(text, `TASK ${taskId} / ${path}`);
  if (shown.atomCount === 0) {
    clearStructure();
    stageBinding.structureLabel = "";
    sceneCaption.textContent = `${path} 没有原子记录，未用随机点冒充。`;
    publishScene();
    return;
  }
  stageBinding.structureLabel = path;
  stageBinding.structureAtomCount = shown.atomCount;
  stageBinding.selectedSpectrumId = sampleIdForPath(path);
  structureSelect.value = path;
  sceneReset.hidden = false;
  publishScene();
}

async function selectSpectrum(path: string, taskId = ""): Promise<void> {
  const id = taskId !== "" ? taskId : stageBinding.taskId;
  if (id === "" || path === "") {
    return;
  }
  stageBinding.selectedSpectrumId = `${id}::${path}`;
  publishScene();
  if (path.endsWith(".cif") || path.endsWith(".pdb")) {
    if (id !== stageBinding.taskId) {
      // Keep the current binding; only swap the nucleus sample.
    }
    await showStructure(id, path);
  }
}

publishScene();
structureSelect.addEventListener("change", () => {
  if (stageBinding.taskId !== "" && structureSelect.value !== "") {
    void showStructure(stageBinding.taskId, structureSelect.value);
  }
});
sceneReset.addEventListener("click", () => {
  dispatchScene.resetView();
});
themeToggle.addEventListener("click", () => {
  sceneTheme = sceneTheme === "dark" ? "light" : "dark";
  themeToggle.textContent = sceneTheme === "dark" ? "纸面" : "磷光";
  publishScene();
});
sceneFps.hidden = false;
window.setInterval(() => {
  const fps = dispatchScene.fps();
  sceneFps.textContent = `FPS ${fps || "—"}`;
  sceneRoot.dataset.fps = String(fps);
}, 500);

void hydrateSession();
window.addEventListener("popstate", () => {
  applyRoute();
});

function currentPage(): AppPage {
  return routeFromPath(window.location.pathname).page;
}

function goTo(page: AppPage): void {
  const next = page === "business" && (window.location.pathname === "/" || window.location.pathname === "")
    ? "/"
    : pathForPage(page);
  if (window.location.pathname !== next) {
    history.pushState({ page }, "", next);
  }
  applyRoute();
}

function applyRoute(): void {
  ++resourceRequest;
  ++availabilityRequest;
  ++resourceAdminRequest;
  window.clearTimeout(resourcePollTimer);
  if (!canManage() || !hasSession()) resourceAcceptedTasks.clear();
  resourceResetAdmin("");
  resourceSet.replaceChildren();
  instrumentResource.replaceChildren();
  instrumentResource.hidden = true;
  const page = currentPage();
  if (!hasSession()) {
    bbFrontendTargetInput.value = "";
    bbFrontendResetTarget();
    loginScreen.hidden = false;
    appShell.hidden = true;
    document.title = "bioBox · 登录";
    return;
  }
  loginScreen.hidden = true;
  appShell.hidden = false;
  const allowed = canManage();
  navManage.hidden = !allowed;
  pageBusiness.hidden = page !== "business";
  pageManage.hidden = page !== "manage";
  navBusiness.setAttribute("aria-current", page === "business" ? "page" : "false");
  navManage.setAttribute("aria-current", page === "manage" ? "page" : "false");
  document.title = page === "manage" ? "bioBox · 管理" : "bioBox · 业务";
  if (page === "manage") {
    renderManagePage(allowed);
  } else {
    void loadTaskList();
    void syncBusinessResource();
  }
  syncDockLayout();
}

async function hydrateSession(): Promise<void> {
  restoreSession();
  if (!hasSession()) {
    clearVerifiedRole();
    applyRoute();
    return;
  }
  try {
    const outcome = await callTool("auth.jwt_token.check", {});
    if (outcome.isError) {
      clearSession();
      clearVerifiedRole();
      applyRoute();
      return;
    }
    rememberVerifiedRole(outcome.value);
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    clearVerifiedRole();
  }
  applyRoute();
}


let dockTab = "forms";

function syncDockLayout(): void {
  const narrow = window.innerWidth <= 1280;
  document.documentElement.dataset.dockMode = narrow ? "tabs" : "columns";
  const panels = instrumentDock.querySelectorAll<HTMLElement>("[data-dock-panel]");
  const tabs = dockTabs.querySelectorAll<HTMLButtonElement>("[data-dock]");
  if (!narrow) {
    dockTab = "forms";
  }
  for (const tab of tabs) {
    const on = narrow && tab.dataset.dock === dockTab;
    tab.setAttribute("aria-selected", on ? "true" : "false");
  }
  for (const panel of panels) {
    const active = !narrow || panel.dataset.dockPanel === dockTab;
    panel.classList.toggle("is-active", active);
  }
}

function selectDockTab(name: string): void {
  dockTab = name;
  syncDockLayout();
}

function renderBusinessAvailability(payload: unknown, checking = false): void {
  const summary: HTMLElement[] = [];
  for (const [name, job] of Object.entries(jobs)) {
    const state = checking
      ? { available: false, message: "正在检查可用性…" }
      : resourceAvailabilityFor(payload, job.resource);
    const button = bbFrontendRequireElement(`#submit-${name}`, HTMLButtonElement);
    const note = bbFrontendRequireElement(`#availability-${name}`, HTMLElement);
    button.disabled = !state.available;
    note.dataset.ready = String(state.available);
    note.textContent = state.available ? "环境与资源检查通过，可以提交" : state.message;
    const row = document.createElement("p");
    row.className = "availability-note";
    row.dataset.ready = String(state.available);
    row.textContent = state.message.startsWith(job.resource) ? state.message : `${job.resource}  ${state.message}`;
    summary.push(row);
  }
  resourceAvailability.replaceChildren(...summary);
  if (!checking && !canManage() && summary.some((row) => row.dataset.ready === "false")) {
    const hint = document.createElement("p");
    hint.className = "resource-msg";
    hint.textContent = "请联系管理员处理，待服务端变更生效后点“刷新”。仍可校验输入和查看历史任务。";
    resourceAvailability.append(hint);
  }
  stageBinding.resourceNote = summary.map((row) => row.textContent).join(" · ");
}

async function syncBusinessAvailability(): Promise<unknown> {
  const ticket = ++availabilityRequest;
  renderBusinessAvailability(null, true);
  try {
    const outcome = await callTool("resource.availability", {});
    if (ticket !== availabilityRequest) {
      return;
    }
    if (outcome.isError && String(asRecord(outcome.value)?.error_code) === "10004") {
      handleAuthFailure(new Error("未登录"));
      return;
    }
    const payload = outcome.isError ? null : outcome.value;
    renderBusinessAvailability(payload);
    return payload;
  } catch (error: unknown) {
    if (ticket !== availabilityRequest || handleAuthFailure(error)) {
      return;
    }
    renderBusinessAvailability(null);
    return null;
  }
}

async function syncBusinessResource(): Promise<void> {
  const ticket = ++resourceRequest;
  await syncBusinessAvailability();
  if (ticket !== resourceRequest || !hasSession() || !canManage()) {
    return;
  }
  instrumentResource.hidden = false;
  renderResourcePanel(instrumentResource, loadingView());
  try {
    const setsOutcome = await callTool("resource.sets", {});
    if (ticket !== resourceRequest) {
      return;
    }
    if (setsOutcome.isError) {
      renderResourcePanel(instrumentResource, errorView(errorText(setsOutcome.value, "无法列出资源集合")));
      return;
    }
    const sets = setsFromPayload(setsOutcome.value);
    if (sets.length === 0) {
      renderResourcePanel(instrumentResource, emptyView());
      return;
    }
    const rows: ResourceSnapshotView[] = [];
    for (const id of sets) {
      const status = await callTool("resource.status", { set: id });
      if (ticket !== resourceRequest) {
        return;
      }
      if (status.isError) {
        rows.push({
          set: id,
          state: "error",
          file: "—",
          bytes: "—",
          updatedAt: "—",
          needsPrepare: false,
        });
        continue;
      }
      rows.push(snapshotFromPayload(status.value, id));
    }
    renderResourcePanel(instrumentResource, readyView(rows));
  } catch (error: unknown) {
    if (ticket !== resourceRequest || handleAuthFailure(error)) {
      return;
    }
    renderResourcePanel(instrumentResource, errorView(error instanceof Error ? error.message : "无法查询资源状态"));
  }
}

function errorText(value: unknown, fallback: string): string {
  const body = asRecord(value);
  const message = body?.message ?? body?.error ?? body?.error_msg;
  return typeof message === "string" && message.trim() !== "" ? message : fallback;
}

function renderManagePage(allowed: boolean): void {
  if (allowed) {
    manageAccess.textContent = "当前账号具有管理权限。角色以服务端数据库为准。";
    manageTools.hidden = false;
    void loadAdminUsers();
    void loadAdminTasks();
    void loadResourceSets();
    void loadAdminSessions();
  } else {
    manageAccess.textContent =
      "当前账号没有管理权限。管理入口仅对服务端确认的 admin 可见；直接访问本页不会开放操作。";
    manageTools.hidden = true;
  }
  manageInstanceDl.replaceChildren();
  addDefinition(manageInstanceDl, "页面地址", window.location.origin);
  const port = document.querySelector<HTMLMetaElement>('meta[name="biobox-mcp-port"]')?.content.trim() ?? "";
  addDefinition(manageInstanceDl, "MCP 端口", port === "" ? "未注入" : port);
}

function addDefinition(list: HTMLElement, title: string, value: string): void {
  const dt = document.createElement("dt");
  dt.textContent = title;
  const dd = document.createElement("dd");
  dd.textContent = value;
  list.append(dt, dd);
}

// ---- 参数表单（只管表单值与提交参数；结构舞台、流程轨道不在此处） ----

function rowInput(name: string, value: string, placeholder: string, label: string): HTMLInputElement {
  const input = document.createElement("input");
  input.name = name;
  input.value = value;
  input.placeholder = placeholder;
  input.setAttribute("aria-label", label);
  return input;
}

function removeButton(row: HTMLElement): HTMLButtonElement {
  const button = document.createElement("button");
  button.type = "button";
  button.textContent = "删除";
  button.addEventListener("click", () => row.remove());
  return button;
}

function addEntityRow(entity: EntityRow): void {
  const row = document.createElement("div");
  row.className = "form-row entity-row";
  const kind = document.createElement("select");
  kind.name = "kind";
  kind.setAttribute("aria-label", "实体类型");
  for (const option of entityKinds) {
    kind.append(new Option(option.label, option.kind, false, option.kind === entity.kind));
  }
  const value = rowInput("value", entity.value, "", "序列或代码");
  const syncPlaceholder = () => {
    value.placeholder = entityKinds.find((option) => option.kind === kind.value)?.placeholder ?? "";
  };
  const upload = document.createElement("input");
  upload.type = "file";
  upload.name = "ligand_file";
  upload.accept = ".pdb,.sdf,.mol,.mol2";
  upload.setAttribute("aria-label", "上传配体文件（PDB/SDF/MOL/MOL2）");
  upload.title = "上传配体文件（PDB/SDF/MOL/MOL2），经 file.upload 后填入 FILE_bbfile:<file_id>";
  const syncKind = () => {
    syncPlaceholder();
    upload.hidden = kind.value !== "ligand";
  };
  kind.addEventListener("change", syncKind);
  syncKind();
  upload.addEventListener("change", () => {
    void uploadLigand(row, upload, value);
  });
  const count = rowInput("count", String(entity.count), "1", "数量");
  count.type = "number";
  count.min = "1";
  count.step = "1";
  const del = removeButton(row);
  del.classList.add("row-remove");
  row.append(kind, value, count, del, upload);
  protenixEntities.append(row);
}

async function uploadLigand(row: HTMLElement, upload: HTMLInputElement, value: HTMLInputElement): Promise<void> {
  const file = upload.files?.[0] ?? null;
  if (file === null) {
    return;
  }
  if (!ligandFileAllowed(file.name)) {
    protenixValidate.textContent = "配体文件只接受 .pdb、.sdf、.mol 或 .mol2";
    upload.value = "";
    return;
  }
  try {
    const content = bytesToBase64(new Uint8Array(await file.arrayBuffer()));
    const outcome = await callTool("file.upload", { name: file.name, content });
    if (outcome.isError) {
      const text = typeof outcome.value === "string" ? outcome.value : JSON.stringify(redact(outcome.value));
      throw new Error(`file.upload: ${text}`);
    }
    const ref = asRecord(outcome.value)?.ref;
    if (typeof ref !== "string" || ref === "") {
      throw new Error("file.upload 没有返回 ref");
    }
    value.value = `FILE_${ref}`;
    row.dataset.ligandFile = `${file.name} → FILE_${ref}`;
    value.dispatchEvent(new Event("input", { bubbles: true }));
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    protenixValidate.textContent = error instanceof Error ? error.message : "配体文件上传失败";
  }
}

function fillProtenixForm(form: ProtenixForm): void {
  setField(protenixForm, "name", form.name);
  setField(protenixForm, "seeds", form.seeds);
  setField(protenixForm, "sample", String(form.sample));
  setChecked(protenixForm, "use_msa", form.useMSA);
  protenixEntities.replaceChildren();
  for (const entity of form.entities) {
    addEntityRow(entity);
  }
}

function fillPXDesignForm(form: PXDesignForm): void {
  setField(pxdesignForm, "task_name", form.taskName);
  setField(pxdesignForm, "binder_length", String(form.binderLength));
  setChecked(pxdesignForm, "use_msa", form.useMSA);
  pxdesignChains.replaceChildren();
  for (const chain of form.chains) {
    addChainRow(chain);
  }
}

function addChainRow(chain: ChainRow): void {
  const row = document.createElement("div");
  row.className = "form-row chain-row";
  row.append(
    rowInput("id", chain.id, "A", "链 ID"),
    rowInput("crop", chain.crop, "crop，如 1-116", "crop 残基范围"),
    rowInput("hotspots", chain.hotspots, "hotspots，如 40,99,107", "hotspots 残基号"),
    removeButton(row),
  );
  pxdesignChains.append(row);
}

function setField(form: HTMLFormElement, name: string, value: string): void {
  const field = form.elements.namedItem(name);
  if (field instanceof HTMLInputElement) {
    field.value = value;
  }
}

function setChecked(form: HTMLFormElement, name: string, checked: boolean): void {
  const field = form.elements.namedItem(name);
  if (field instanceof HTMLInputElement) {
    field.checked = checked;
  }
}

function checkedValue(form: HTMLFormElement, name: string): boolean {
  const field = form.elements.namedItem(name);
  return field instanceof HTMLInputElement && field.checked;
}

function rowValue(row: Element, name: string): string {
  const field = row.querySelector<HTMLInputElement | HTMLSelectElement>(`[name="${name}"]`);
  return field?.value.trim() ?? "";
}

function readProtenixForm(): BuildResult {
  const entities = Array.from(protenixEntities.querySelectorAll(".entity-row")).map((row) => ({
    kind: rowValue(row, "kind") as EntityKind,
    value: rowValue(row, "value"),
    count: Number(rowValue(row, "count") || "1"),
  }));
  return buildProtenixArgs({
    name: textValue(protenixForm, "name"),
    entities,
    seeds: textValue(protenixForm, "seeds"),
    sample: Number(textValue(protenixForm, "sample") || "1"),
    useMSA: checkedValue(protenixForm, "use_msa"),
  });
}

async function uploadTarget(file: File): Promise<string> {
  const content = bytesToBase64(new Uint8Array(await file.arrayBuffer()));
  const outcome = await callTool("file.upload", { name: file.name, content });
  if (outcome.isError) {
    const text = typeof outcome.value === "string" ? outcome.value : JSON.stringify(redact(outcome.value));
    throw new Error(`file.upload: ${text}`);
  }
  const ref = asRecord(outcome.value)?.ref;
  if (typeof ref !== "string" || ref === "") {
    throw new Error("file.upload 没有返回 ref");
  }
  return ref;
}

const bbFrontendStartTargetUpload = (file: File) => {
  pxdesignFileName.textContent = `${file.name}（上传中）`;
  const pending = uploadTarget(file).then(
    (ref) => {
      if (bbFrontendTargetUpload === pending) {
        pxdesignFileName.textContent = `${file.name} → ${ref}`;
      }
      return ref;
    },
    (error: unknown) => {
      if (bbFrontendTargetUpload === pending) {
        bbFrontendTargetUpload = null;
        if (!handleAuthFailure(error)) {
          pxdesignFileName.textContent = error instanceof Error ? error.message : "目标结构上传失败";
        }
      }
      return null;
    },
  );
  bbFrontendTargetUpload = pending;
};

async function readPXDesignForm(retryUpload = false): Promise<BuildResult> {
  const file = bbFrontendTargetInput.files?.[0];
  if (!file) {
    return { ok: false, reason: "请选择目标结构文件（PDB/CIF）" };
  }
  if (!structureFileAllowed(file.name)) {
    return { ok: false, reason: "目标结构只接受 .pdb 或 .cif" };
  }
  const chains = Array.from(pxdesignChains.querySelectorAll(".chain-row")).map((row) => ({
    id: rowValue(row, "id"),
    crop: rowValue(row, "crop"),
    hotspots: rowValue(row, "hotspots"),
  }));
  const draft = {
    taskName: textValue(pxdesignForm, "task_name"),
    binderLength: Number(textValue(pxdesignForm, "binder_length")),
    targetRef: "pending",
    chains,
    useMSA: checkedValue(pxdesignForm, "use_msa"),
  };
  const precheck = buildPXDesignArgs(draft);
  if (!precheck.ok) {
    return precheck;
  }
  if (retryUpload && bbFrontendTargetUpload === null) {
    bbFrontendStartTargetUpload(file);
    bbFrontendSchedulePXDesignValidation();
  }
  const pending = bbFrontendTargetUpload;
  const targetRef = await pending;
  if (file !== bbFrontendTargetInput.files?.[0]) {
    return { ok: false, reason: "目标文件已更换，请重新提交" };
  }
  if (!targetRef || pending !== bbFrontendTargetUpload) {
    return { ok: false, reason: "目标结构上传失败，请重新提交" };
  }
  return buildPXDesignArgs({ ...draft, targetRef });
}

function textValue(form: HTMLFormElement, name: string): string {
  const field = form.elements.namedItem(name);
  if (!(field instanceof HTMLInputElement)) {
    return "";
  }
  return field.value.trim();
}

const hiddenResultKeys = new Set(["jwt_token", "refresh_token", "password", "api_key", "confirmation_token"]);

function redact(value: unknown): unknown {
  if (Array.isArray(value)) {
    return value.map((item) => redact(item));
  }
  const body = asRecord(value);
  if (body === null) {
    return value;
  }
  const copy: Record<string, unknown> = {};
  for (const [key, item] of Object.entries(body)) {
    if (hiddenResultKeys.has(key)) {
      continue;
    }
    copy[key] = redact(item);
  }
  return copy;
}

function formatTask(value: unknown): string {
  const task = taskFromPayload(redact(value));
  if (task === null) {
    return JSON.stringify(value, null, 2);
  }
  const lines = [
    `task_id ${String(task.task_id ?? "")}`,
    `run_status ${String(task.run_status ?? "")}`,
    `process_status ${String(task.process_status ?? "")}`,
    `progress ${String(task.progress ?? "")} ${String(task.progress_message ?? "")}`.trim(),
  ];
  if (task.error_message) {
    lines.push(`error ${String(task.error_code ?? "")} ${String(task.error_message)}`);
  }
  const steps = Array.isArray(task.steps) ? task.steps : [];
  for (const step of steps) {
    const row = asRecord(step);
    if (row === null || row.step_kind !== "business") {
      continue;
    }
    const statuses = Array.isArray(row.business_statuses) ? row.business_statuses.join(",") : "";
    lines.push(`${String(row.step)} ${statuses} ${String(row.message ?? "")}`.trim());
  }
  if (task.result !== undefined) {
    lines.push(JSON.stringify(task.result));
  }
  return lines.filter((line) => line !== "").join("\n");
}

function permissionDenied(error: unknown): boolean {
  return error instanceof Error && error.message === "未登录";
}

function handleAuthFailure(error: unknown): boolean {
  if (!permissionDenied(error)) {
    return false;
  }
  clearSession();
  clearVerifiedRole();
  applyRoute();
  loginState.textContent = "请重新登录";
  return true;
}

async function watchTask(job: JobView, output: HTMLElement, taskId: string, ticket: number): Promise<void> {
  const controller = new AbortController();
  job.abort = controller;
  job.taskId = taskId;
  while (job.ticket === ticket && !controller.signal.aborted) {
    const outcome = await callTool("task.get", { task_id: taskId }, controller.signal);
    if (job.ticket !== ticket) {
      return;
    }
    const text = outcome.isError ? JSON.stringify(redact(outcome.value), null, 2) : formatTask(outcome.value);
    output.textContent = text;
    job.lines = text.split("\n").slice(0, 8);
    if (!outcome.isError) {
      bindTaskToStage(taskId, outcome.value);
      void refreshSceneMetrics();
    }
    if (outcome.isError || isTaskDone(outcome.value)) {
      void loadTaskList();
      if (!outcome.isError && isTaskDone(outcome.value)) {
        void loadStageArtifacts(taskId, true);
      }
      return;
    }
    await new Promise((resolve) => {
      const timer = setTimeout(resolve, 2000);
      controller.signal.addEventListener("abort", () => {
        clearTimeout(timer);
        resolve(undefined);
      }, { once: true });
    });
  }
}

async function submitJob(job: JobView, output: HTMLElement, read: () => BuildResult | Promise<BuildResult>): Promise<void> {
  const payload = await syncBusinessAvailability();
  if (payload === undefined || !hasSession()) {
    return;
  }
  const state = resourceAvailabilityFor(payload, job.resource);
  if (!state.available) {
    output.textContent = state.message;
    return;
  }
  job.abort?.abort();
  const ticket = job.ticket + 1;
  job.ticket = ticket;
  try {
    output.textContent = "读取表单";
    job.lines = ["reading form"];
    const plan = await read();
    if (job.ticket !== ticket) {
      return;
    }
    if (!plan.ok) {
      output.textContent = plan.reason;
      job.lines = [plan.reason];
      return;
    }
    output.textContent = `提交 ${job.method}`;
    job.lines = ["submitting", job.method];
    clearStructure();
    stageBinding.inputHint = plan.args;
    const outcome = await callTool(job.method, plan.args);
    if (job.ticket !== ticket) {
      return;
    }
    if (outcome.isError) {
      if (String(asRecord(outcome.value)?.error_code) === "10002") {
        output.textContent = errorText(outcome.value, "当前套件暂不可用");
        job.lines = [output.textContent];
        void syncBusinessResource();
        return;
      }
      const text = typeof outcome.value === "string" ? outcome.value : JSON.stringify(redact(outcome.value), null, 2);
      output.textContent = text;
      job.lines = text.split("\n").slice(0, 8);
      return;
    }
    const accepted = asRecord(outcome.value);
    const taskId = typeof accepted?.task_id === "string" ? accepted.task_id : "";
    output.textContent = formatTask(outcome.value);
    job.lines = [String(accepted?.run_status ?? "accepted"), taskId];
    void loadTaskList();
    if (taskId !== "") {
      await watchTask(job, output, taskId, ticket);
    }
  } catch (error: unknown) {
    if (job.ticket !== ticket) {
      return;
    }
    if (handleAuthFailure(error)) {
      return;
    }
    const message = error instanceof Error ? error.message : String(error);
    output.textContent = message;
    job.lines = [message];
  }
}


async function hydrateHistory(tasks: Record<string, unknown>[]): Promise<void> {
  for (const row of tasks) {
    const taskId = typeof row.task_id === "string" ? row.task_id : "";
    const status = typeof row.run_status === "string" ? row.run_status : "";
    if (taskId === "") {
      continue;
    }
    if (status === "done" && stageBinding.historyByTask[taskId] === undefined) {
      const outcome = await callTool("task.artifacts", { task_id: taskId });
      stageBinding.historyByTask[taskId] = outcome.isError ? [] : artifactsFromPayload(outcome.value);
    }
    if (status === "running" && stageBinding.lastHubByTaskId[taskId] === undefined) {
      const outcome = await callTool("task.get", { task_id: taskId });
      if (!outcome.isError) {
        const last = lastHubIdFromTask(outcome.value);
        if (last !== "") {
          stageBinding.lastHubByTaskId[taskId] = last;
        }
      }
    }
  }
  publishScene();
}

async function refreshTaskLog(taskId: string): Promise<void> {
  const outcome = await callTool("task.artifacts", { task_id: taskId });
  const cached = stageBinding.historyByTask[taskId] ?? stageBinding.artifacts;
  const artifacts = outcome.isError ? cached : artifactsFromPayload(outcome.value);
  if (!outcome.isError) {
    stageBinding.historyByTask[taskId] = artifacts;
    if (taskId === stageBinding.taskId) {
      stageBinding.artifacts = artifacts;
    }
  }
  if (artifacts.length === 0) {
    return;
  }
  await loadRunLog(taskId, artifacts);
  publishScene();
}

async function refreshSceneMetrics(): Promise<void> {
  if (!hasSession()) {
    return;
  }
  try {
    const outcome = await callTool("task.list", {});
    if (outcome.isError) {
      return;
    }
    stageBinding.listedTasks = tasksFromListPayload(outcome.value);
    publishScene();
  } catch (error: unknown) {
    handleAuthFailure(error);
  }
}

async function loadTaskList(): Promise<void> {
  if (!hasSession() || currentPage() !== "business") {
    return;
  }
  try {
    const outcome = await callTool("task.list", {});
    if (outcome.isError) {
      taskList.textContent = typeof outcome.value === "string" ? outcome.value : "无法加载任务列表";
      return;
    }
    const listed = tasksFromListPayload(outcome.value);
    stageBinding.listedTasks = listed;
    publishScene();
    renderTaskList(listed);
    void hydrateHistory(listed);
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    taskList.textContent = error instanceof Error ? error.message : "无法加载任务列表";
  }
}

function renderTaskList(tasks: Record<string, unknown>[]): void {
  taskList.replaceChildren();
  if (tasks.length === 0) {
    const empty = document.createElement("p");
    empty.className = "hint";
    empty.textContent = "暂无任务";
    taskList.append(empty);
    return;
  }
  for (const task of tasks) {
    taskList.append(renderTaskRow(task));
  }
}

function renderTaskRow(task: Record<string, unknown>): HTMLElement {
  const row = document.createElement("article");
  row.className = "task-row";
  const taskId = typeof task.task_id === "string" ? task.task_id : "";
  const meta = document.createElement("p");
  meta.className = "task-meta";
  meta.textContent = [
    String(task.method ?? ""),
    String(task.run_status ?? ""),
    String(task.process_status ?? ""),
    typeof task.created_at === "string" ? task.created_at : "",
    taskId,
  ].filter((part) => part !== "").join("  ·  ");
  const actions = document.createElement("div");
  actions.className = "task-actions";
  const view = document.createElement("button");
  view.type = "button";
  view.textContent = "查看";
  view.addEventListener("click", () => {
    void inspectTask(taskId);
  });
  actions.append(view);
  if (canCancelTask(task) && taskId !== "") {
    const cancel = document.createElement("button");
    cancel.type = "button";
    cancel.textContent = "取消";
    cancel.addEventListener("click", () => {
      void cancelTask(taskId);
    });
    actions.append(cancel);
  }
  if (canListArtifacts(task) && taskId !== "") {
    const artifacts = document.createElement("button");
    artifacts.type = "button";
    artifacts.textContent = "产物";
    artifacts.addEventListener("click", () => {
      void loadArtifacts(taskId, row);
    });
    actions.append(artifacts);
  }
  row.append(meta, actions);
  return row;
}

async function inspectTask(taskId: string): Promise<void> {
  if (taskId === "") {
    return;
  }
  stageBinding.inputHint = null;
  try {
    const outcome = await callTool("task.get", { task_id: taskId });
    taskDetail.textContent = outcome.isError
      ? JSON.stringify(redact(outcome.value), null, 2)
      : formatTask(outcome.value);
    if (!outcome.isError) {
      bindTaskToStage(taskId, outcome.value);
      if (isTaskDone(outcome.value)) {
        void loadStageArtifacts(taskId, true);
      }
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    taskDetail.textContent = error instanceof Error ? error.message : "无法读取任务";
  }
}

async function cancelTask(taskId: string): Promise<void> {
  if (!window.confirm("取消该任务？")) {
    return;
  }
  try {
    const outcome = await callTool("task.cancel", { task_id: taskId });
    taskDetail.textContent = outcome.isError
      ? JSON.stringify(redact(outcome.value), null, 2)
      : JSON.stringify(redact(outcome.value), null, 2);
    await loadTaskList();
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    taskDetail.textContent = error instanceof Error ? error.message : "无法取消任务";
  }
}

async function loadArtifacts(taskId: string, row: HTMLElement): Promise<void> {
  try {
    const outcome = await callTool("task.artifacts", { task_id: taskId });
    if (outcome.isError) {
      taskDetail.textContent = JSON.stringify(redact(outcome.value), null, 2);
      return;
    }
    const artifacts = artifactsFromPayload(outcome.value);
    let list = row.querySelector<HTMLElement>(".artifact-list");
    if (list === null) {
      list = document.createElement("ul");
      list.className = "artifact-list";
      row.append(list);
    }
    list.replaceChildren();
    if (artifacts.length === 0) {
      const empty = document.createElement("li");
      empty.className = "hint";
      empty.textContent = "没有可下载产物";
      list.append(empty);
      return;
    }
    stageBinding.artifacts = artifacts;
    if (stageBinding.taskId === taskId || stageBinding.taskId === "") {
      stageBinding.taskId = taskId;
      publishScene();
    }
    for (const artifact of artifacts) {
      const item = document.createElement("li");
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = `下载 ${artifact.path}`;
      button.addEventListener("click", () => {
        void downloadArtifact(taskId, artifact.path);
      });
      item.append(button);
      if (artifact.kind === "cif" || artifact.kind === "pdb" || artifact.path.endsWith(".cif") || artifact.path.endsWith(".pdb")) {
        const show = document.createElement("button");
        show.type = "button";
        show.textContent = "上舞台";
        show.addEventListener("click", () => {
          stageBinding.taskId = taskId;
          void (async () => {
            await loadStageArtifacts(taskId, false);
            structureSelect.value = artifact.path;
            await showStructure(taskId, artifact.path);
          })();
        });
        item.append(show);
      }
      list.append(item);
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    taskDetail.textContent = error instanceof Error ? error.message : "无法列出产物";
  }
}

async function downloadArtifact(taskId: string, path: string): Promise<void> {
  try {
    const outcome = await callTool("task.artifact", { task_id: taskId, path });
    if (outcome.isError) {
      taskDetail.textContent = JSON.stringify(redact(outcome.value), null, 2);
      return;
    }
    const file = artifactFileFromPayload(outcome.value);
    if (file === null) {
      taskDetail.textContent = "产物内容无法解码";
      return;
    }
    const blob = new Blob([decodeBase64Content(file.content)], { type: file.content_type });
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = file.name;
    link.click();
    URL.revokeObjectURL(url);
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    taskDetail.textContent = error instanceof Error ? error.message : "无法下载产物";
  }
}

loginForm.addEventListener("submit", (event) => {
  event.preventDefault();
  const email = textValue(loginForm, "email");
  const password = textValue(loginForm, "password");
  const passwordField = loginForm.elements.namedItem("password");
  if (passwordField instanceof HTMLInputElement) {
    passwordField.value = "";
  }
  void (async () => {
    if (email === "" || password === "") {
      loginState.textContent = "需要邮箱和密码";
      return;
    }
    try {
      const outcome = await callTool("auth.login.email", {
        login_method: "password",
        email,
        password,
      });
      if (outcome.isError) {
        loginState.textContent = typeof outcome.value === "string" ? outcome.value : "登录失败";
        return;
      }
      const token = asRecord(outcome.value)?.jwt_token;
      if (typeof token !== "string" || token === "") {
        loginState.textContent = "登录失败";
        return;
      }
      saveSession(token);
      rememberVerifiedRole(outcome.value);
      loginState.textContent = "";
      applyRoute();
    } catch (error: unknown) {
      loginState.textContent = error instanceof Error ? error.message : "登录失败";
    }
  })();
});

logoutButton.addEventListener("click", () => {
  void (async () => {
    try {
      if (hasSession()) {
        await callTool("auth.logout", {});
      }
    } catch {
      // 本地会话照常清掉。
    }
    clearSession();
    clearVerifiedRole();
    applyRoute();
  })();
});

navBusiness.addEventListener("click", (event) => {
  event.preventDefault();
  goTo("business");
});
navManage.addEventListener("click", (event) => {
  event.preventDefault();
  goTo("manage");
});
manageBack.addEventListener("click", (event) => {
  event.preventDefault();
  goTo("business");
});
refreshTasks.addEventListener("click", () => {
  void loadTaskList();
});

// 输入防抖校验：停止输入 600ms 后调 *.input.validate，结果写到表单下方；请求预览同步刷新将发送的 arguments。
const VALIDATE_DEBOUNCE_MS = 600;

function outcomeText(value: unknown): string {
  if (typeof value === "string") {
    return value;
  }
  const body = asRecord(value);
  const message = body?.error_msg ?? body?.error_message ?? body?.message;
  return typeof message === "string" && message !== "" ? message : JSON.stringify(redact(value));
}

function markInvalidRows(rows: HTMLElement[], message: string): void {
  for (const row of rows) {
    row.classList.remove("invalid");
  }
  const match = /(?:sequences|chains)\[(\d+)\]|\.chains\.([^:.\s]+)/.exec(message);
  if (match === null) {
    return;
  }
  if (match[1] !== undefined) {
    rows[Number(match[1])]?.classList.add("invalid");
    return;
  }
  rows.find((row) => rowValue(row, "id") === match[2])?.classList.add("invalid");
}

function bindDebouncedValidation(
  form: HTMLFormElement,
  method: string,
  note: HTMLElement,
  preview: HTMLElement,
  read: () => BuildResult | Promise<BuildResult>,
  rows: () => HTMLElement[],
): () => void {
  let timer: number | undefined;
  let ticket = 0;
  const run = async (mine: number) => {
    const plan = await read();
    if (mine !== ticket) {
      return;
    }
    if (!plan.ok) {
      preview.textContent = plan.reason;
      note.textContent = plan.reason;
      note.dataset.state = "invalid";
      return;
    }
    preview.textContent = JSON.stringify({ method: form === protenixForm ? "flow.protenix.predict" : "flow.pxdesign.design", arguments: plan.args }, null, 2);
    try {
      const outcome = await callTool(method, plan.args);
      if (mine !== ticket) {
        return;
      }
      markInvalidRows(rows(), "");
      if (outcome.isError) {
        const text = outcomeText(outcome.value);
        note.textContent = `校验未通过：${text}`;
        note.dataset.state = "invalid";
        markInvalidRows(rows(), text);
        return;
      }
      const summary = asRecord(asRecord(outcome.value)?.summary);
      note.textContent = summary === null ? "校验通过" : `校验通过 ${JSON.stringify(summary)}`;
      note.dataset.state = "valid";
    } catch (error: unknown) {
      if (mine !== ticket || handleAuthFailure(error)) {
        return;
      }
      note.textContent = error instanceof Error ? error.message : "校验请求失败";
      note.dataset.state = "invalid";
    }
  };
  const schedule = () => {
    const mine = ++ticket;
    window.clearTimeout(timer);
    timer = window.setTimeout(() => {
      void run(mine);
    }, VALIDATE_DEBOUNCE_MS);
  };
  form.addEventListener("input", schedule);
  form.addEventListener("change", schedule);
  form.addEventListener("click", (event) => {
    if (event.target instanceof HTMLButtonElement && event.target.type === "button") {
      schedule();
    }
  });
  return schedule;
}

bindDebouncedValidation(protenixForm, "protenix.input.validate", protenixValidate, protenixPreview, readProtenixForm, () =>
  Array.from(protenixEntities.querySelectorAll<HTMLElement>(".entity-row")),
);
const bbFrontendSchedulePXDesignValidation = bindDebouncedValidation(pxdesignForm, "pxdesign.input.validate", pxdesignValidate, pxdesignPreview, readPXDesignForm, () =>
  Array.from(pxdesignChains.querySelectorAll<HTMLElement>(".chain-row")),
);

protenixForm.addEventListener("submit", (event) => {
  event.preventDefault();
  void submitJob(jobs.protenix, protenixOutput, readProtenixForm);
});

protenixAddEntity.addEventListener("click", () => addEntityRow({ kind: "proteinChain", value: "", count: 1 }));
protenixExample.addEventListener("click", () => fillProtenixForm(decaAlanineExample));
pxdesignAddChain.addEventListener("click", () => addChainRow({ id: "", crop: "", hotspots: "" }));
pxdesignExample.addEventListener("click", () => fillPXDesignForm(pdl1Example));
bbFrontendTargetInput.addEventListener("change", () => {
  bbFrontendResetTarget();
  const file = bbFrontendTargetInput.files?.[0];
  if (file && structureFileAllowed(file.name)) {
    bbFrontendStartTargetUpload(file);
  }
});

pxdesignForm.addEventListener("submit", (event) => {
  event.preventDefault();
  void submitJob(jobs.pxdesign, pxdesignOutput, () => readPXDesignForm(true));
});


function showAdminError(target: HTMLElement, value: unknown, fallback: string): void {
  if (typeof value === "string" && value !== "") {
    target.textContent = value;
    return;
  }
  const body = asRecord(value);
  const message = body?.error_msg ?? body?.error_message ?? fallback;
  target.textContent = String(message);
}

async function loadAdminUsers(): Promise<void> {
  if (!canManage()) {
    return;
  }
  try {
    const outcome = await callTool("admin.user.list", {});
    if (outcome.isError) {
      showAdminError(userList, outcome.value, "无法加载用户列表");
      return;
    }
    const body = asRecord(outcome.value);
    const rows = Array.isArray(body?.users) ? body.users : [];
    userList.replaceChildren();
    if (rows.length === 0) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = "暂无用户";
      userList.append(empty);
      return;
    }
    for (const raw of rows) {
      const user = asRecord(raw);
      if (user === null) {
        continue;
      }
      const row = document.createElement("article");
      row.className = "task-row";
      const meta = document.createElement("p");
      meta.className = "task-meta";
      meta.textContent = [
        String(user.user_name ?? ""),
        String(user.role ?? ""),
        typeof user.bind_email === "string" ? user.bind_email : "",
        String(user.user_id ?? ""),
      ].filter((part) => part !== "").join("  ·  ");
      const actions = document.createElement("div");
      actions.className = "task-actions";
      const userId = typeof user.user_id === "string" ? user.user_id : "";
      const currentRole = user.role === "admin" ? "admin" : "user";
      const nextRole = currentRole === "admin" ? "user" : "admin";
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = nextRole === "admin" ? "提升为 admin" : "降为 user";
      button.addEventListener("click", () => {
        void setUserRole(userId, nextRole);
      });
      actions.append(button);
      row.append(meta, actions);
      userList.append(row);
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    userList.textContent = error instanceof Error ? error.message : "无法加载用户列表";
  }
}

async function setUserRole(userId: string, role: string): Promise<void> {
  if (userId === "") {
    return;
  }
  try {
    const outcome = await callTool("admin.user.set_role", { user_id: userId, role });
    if (outcome.isError) {
      showAdminError(userList, outcome.value, "无法更改角色");
      return;
    }
    await loadAdminUsers();
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    userList.textContent = error instanceof Error ? error.message : "无法更改角色";
  }
}

async function loadAdminTasks(): Promise<void> {
  if (!canManage()) {
    return;
  }
  try {
    const outcome = await callTool("admin.task.list", {});
    if (outcome.isError) {
      showAdminError(adminTaskList, outcome.value, "无法加载全站任务");
      return;
    }
    const body = asRecord(outcome.value);
    const rows = Array.isArray(body?.tasks) ? body.tasks : [];
    adminTaskList.replaceChildren();
    if (rows.length === 0) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = "暂无任务";
      adminTaskList.append(empty);
      return;
    }
    for (const raw of rows) {
      const task = asRecord(raw);
      if (task === null) {
        continue;
      }
      const row = document.createElement("article");
      row.className = "task-row";
      const taskId = typeof task.task_id === "string" ? task.task_id : "";
      const meta = document.createElement("p");
      meta.className = "task-meta";
      meta.textContent = [
        String(task.method ?? ""),
        String(task.run_status ?? ""),
        String(task.process_status ?? ""),
        String(task.user_id ?? ""),
        taskId,
      ].filter((part) => part !== "").join("  ·  ");
      const actions = document.createElement("div");
      actions.className = "task-actions";
      const view = document.createElement("button");
      view.type = "button";
      view.textContent = "查看";
      view.addEventListener("click", () => {
        void inspectAdminTask(taskId);
      });
      actions.append(view);
      if (canCancelTask(task) && taskId !== "") {
        const cancel = document.createElement("button");
        cancel.type = "button";
        cancel.textContent = "取消";
        cancel.addEventListener("click", () => {
          void cancelAdminTask(taskId);
        });
        actions.append(cancel);
      }
      if (canListArtifacts(task) && taskId !== "") {
        const artifacts = document.createElement("button");
        artifacts.type = "button";
        artifacts.textContent = "产物";
        artifacts.addEventListener("click", () => {
          void loadAdminArtifacts(taskId, row);
        });
        actions.append(artifacts);
      }
      row.append(meta, actions);
      adminTaskList.append(row);
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    adminTaskList.textContent = error instanceof Error ? error.message : "无法加载全站任务";
  }
}

async function inspectAdminTask(taskId: string): Promise<void> {
  if (taskId === "") {
    return;
  }
  try {
    const outcome = await callTool("admin.task.get", { task_id: taskId });
    adminTaskDetail.textContent = outcome.isError
      ? JSON.stringify(redact(outcome.value), null, 2)
      : formatTask(outcome.value);
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    adminTaskDetail.textContent = error instanceof Error ? error.message : "无法读取任务";
  }
}

async function cancelAdminTask(taskId: string): Promise<void> {
  if (!window.confirm("取消该任务？")) {
    return;
  }
  try {
    const outcome = await callTool("admin.task.cancel", { task_id: taskId });
    adminTaskDetail.textContent = JSON.stringify(redact(outcome.value), null, 2);
    await loadAdminTasks();
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    adminTaskDetail.textContent = error instanceof Error ? error.message : "无法取消任务";
  }
}

async function loadAdminArtifacts(taskId: string, row: HTMLElement): Promise<void> {
  try {
    const outcome = await callTool("admin.task.artifacts", { task_id: taskId });
    if (outcome.isError) {
      adminTaskDetail.textContent = JSON.stringify(redact(outcome.value), null, 2);
      return;
    }
    const artifacts = artifactsFromPayload(outcome.value);
    let list = row.querySelector<HTMLElement>(".artifact-list");
    if (list === null) {
      list = document.createElement("ul");
      list.className = "artifact-list";
      row.append(list);
    }
    list.replaceChildren();
    if (artifacts.length === 0) {
      const empty = document.createElement("li");
      empty.className = "hint";
      empty.textContent = "没有可下载产物";
      list.append(empty);
      return;
    }
    for (const artifact of artifacts) {
      const item = document.createElement("li");
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = `下载 ${artifact.path}`;
      button.addEventListener("click", () => {
        void downloadAdminArtifact(taskId, artifact.path);
      });
      item.append(button);
      list.append(item);
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    adminTaskDetail.textContent = error instanceof Error ? error.message : "无法列出产物";
  }
}

async function downloadAdminArtifact(taskId: string, path: string): Promise<void> {
  try {
    const outcome = await callTool("admin.task.artifact", { task_id: taskId, path });
    if (outcome.isError) {
      adminTaskDetail.textContent = JSON.stringify(redact(outcome.value), null, 2);
      return;
    }
    const file = artifactFileFromPayload(outcome.value);
    if (file === null) {
      adminTaskDetail.textContent = "产物内容无法解码";
      return;
    }
    const blob = new Blob([decodeBase64Content(file.content)], { type: file.content_type });
    const url = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = file.name;
    link.click();
    URL.revokeObjectURL(url);
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    adminTaskDetail.textContent = error instanceof Error ? error.message : "无法下载产物";
  }
}

function resourceResetAdmin(message: string): void {
  resourceConfirmation = null;
  resourcePrepare.disabled = true;
  resourcePrepare.textContent = "准备缺失资源";
  resourceStatus.disabled = true;
  resourceDetail.textContent = message;
}

async function loadResourceSets(): Promise<void> {
  if (!canManage()) return;
  const ticket = ++resourceAdminRequest;
  resourceResetAdmin("正在读取资源集合…");
  try {
    const outcome = await callTool("resource.sets", {});
    if (ticket !== resourceAdminRequest) return;
    if (outcome.isError) {
      showAdminError(resourceDetail, outcome.value, "无法列出资源集合");
      return;
    }
    const sets = setsFromPayload(outcome.value);
    resourceSet.replaceChildren(...sets.map((id) => new Option(id, id)));
    if (!sets.length) {
      resourceDetail.textContent = "当前没有已启用的资源集合";
      return;
    }
    const selected = new URLSearchParams(window.location.search).get("set");
    if (selected && sets.includes(selected)) resourceSet.value = selected;
    await queryResourceStatus();
  } catch (error: unknown) {
    if (ticket !== resourceAdminRequest || handleAuthFailure(error)) return;
    resourceDetail.textContent = "无法读取资源集合，请重新打开管理页。";
  }
}

function scheduleResourceStatus(delay: number): void {
  window.clearTimeout(resourcePollTimer);
  if (delay > 0 && !document.hidden && currentPage() === "manage" && canManage()) {
    resourcePollTimer = window.setTimeout(() => { void queryResourceStatus(true); }, delay);
  }
}

async function queryResourceStatus(background = false): Promise<void> {
  if (!canManage() || currentPage() !== "manage") return;
  window.clearTimeout(resourcePollTimer);
  const ticket = ++resourceAdminRequest;
  const set = resourceSet.value.trim();
  if (!background) resourceResetAdmin(set ? "正在检查本机文件…" : "请选择资源集合");
  if (!set) return;
  try {
    const outcome = await callTool("resource.status", { set });
    if (ticket !== resourceAdminRequest) return;
    if (outcome.isError) {
      resourceResetAdmin("");
      showAdminError(resourceDetail, outcome.value, "无法查询资源状态");
      return;
    }
    const view = resourceAdminView(outcome.value, set);
    const body = asRecord(outcome.value);
    let delay = resourcePollDelay(body);
    let notice = "";
    const taskID = resourceAcceptedTasks.get(set);
    if (taskID && !resourceTransferActive(body)) {
      // Worker 尚未持有集合锁时，准入状态可能仍可确认。用已受理任务的真实状态防止重复提交。
      const task = await callTool("task.get", { task_id: taskID });
      if (ticket !== resourceAdminRequest) return;
      if (!task.isError && isTaskDone(task.value)) {
        resourceAcceptedTasks.delete(set);
      } else {
        notice = task.isError ? `请在全站任务核对 ${taskID}。` : `资源准备任务 ${taskID} 已受理。`;
        delay = task.isError ? 0 : 1000;
      }
    }
    resourceResetAdmin(notice ? `${notice}\n${view.text}` : view.text);
    const token = body?.confirmation_token;
    if (!resourceAcceptedTasks.has(set) && view.action && typeof token === "string") {
      resourceConfirmation = { set, token };
      resourcePrepare.textContent = view.action;
      resourcePrepare.disabled = false;
    }
    scheduleResourceStatus(delay);
  } catch (error: unknown) {
    if (ticket !== resourceAdminRequest || handleAuthFailure(error)) return;
    resourceResetAdmin("无法确认当前状态，请刷新后重试。");
    if (background) scheduleResourceStatus(5000);
  } finally {
    if (ticket === resourceAdminRequest) resourceStatus.disabled = false;
  }
}

async function prepareResource(): Promise<void> {
  const selected = resourceConfirmation;
  if (!canManage() || !selected || selected.set !== resourceSet.value || resourcePrepare.disabled) return;
  if (!window.confirm(`确认对 ${selected.set} 执行“${resourcePrepare.textContent}”？\n只准备缺失项。若来源已变化，相关文件可能需要重新下载。`)) return;
  const ticket = ++resourceAdminRequest;
  window.clearTimeout(resourcePollTimer);
  resourceResetAdmin("正在提交资源准备任务…");
  try {
    // 仅提交管理员刚查看并确认的清单。变更后由服务端拒绝，必须重新查看。
    const outcome = await callTool("resource.prepare", { set: selected.set, confirmation_token: selected.token });
    if (ticket !== resourceAdminRequest) return;
    if (outcome.isError) {
      showAdminError(resourceDetail, outcome.value, "准备请求未被受理，请刷新状态。");
      return;
    }
    const taskID = asRecord(outcome.value)?.task_id;
    if (typeof taskID === "string" && taskID) {
      resourceAcceptedTasks.set(selected.set, taskID);
      resourceDetail.textContent = `已受理资源准备任务 ${taskID}。`;
      scheduleResourceStatus(1000);
    } else {
      resourceDetail.textContent = "未取得任务编号，请先核对全站任务。";
    }
    void loadAdminTasks();
  } catch (error: unknown) {
    if (ticket !== resourceAdminRequest || handleAuthFailure(error)) return;
    resourceDetail.textContent = "未能确认受理结果，请先核对全站任务。";
  } finally {
    if (ticket === resourceAdminRequest) resourceStatus.disabled = false;
  }
}

async function loadAdminSessions(): Promise<void> {
  if (!canManage()) {
    return;
  }
  try {
    const outcome = await callTool("admin.session.list", {});
    if (outcome.isError) {
      showAdminError(sessionList, outcome.value, "无法加载会话");
      return;
    }
    const body = asRecord(outcome.value);
    const rows = Array.isArray(body?.sessions) ? body.sessions : [];
    sessionList.replaceChildren();
    if (rows.length === 0) {
      const empty = document.createElement("p");
      empty.className = "hint";
      empty.textContent = "暂无会话";
      sessionList.append(empty);
      return;
    }
    for (const raw of rows) {
      const session = asRecord(raw);
      if (session === null) {
        continue;
      }
      const row = document.createElement("article");
      row.className = "task-row";
      const sessionId = typeof session.session_id === "string" ? session.session_id : "";
      const meta = document.createElement("p");
      meta.className = "task-meta";
      const revoked = session.revoked_at ? `已吊销 ${String(session.revoked_at)}` : "有效";
      meta.textContent = [String(session.user_id ?? ""), revoked, String(session.expires_at ?? ""), sessionId]
        .filter((part) => part !== "")
        .join("  ·  ");
      const actions = document.createElement("div");
      actions.className = "task-actions";
      if (!session.revoked_at && sessionId !== "") {
        const revoke = document.createElement("button");
        revoke.type = "button";
        revoke.textContent = "吊销";
        revoke.addEventListener("click", () => {
          void revokeSession(sessionId);
        });
        actions.append(revoke);
      }
      row.append(meta, actions);
      sessionList.append(row);
    }
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    sessionList.textContent = error instanceof Error ? error.message : "无法加载会话";
  }
}

async function revokeSession(sessionId: string): Promise<void> {
  if (!window.confirm("吊销该会话？")) {
    return;
  }
  try {
    const outcome = await callTool("admin.session.revoke", { session_id: sessionId });
    if (outcome.isError) {
      showAdminError(sessionList, outcome.value, "无法吊销会话");
      return;
    }
    await loadAdminSessions();
  } catch (error: unknown) {
    if (handleAuthFailure(error)) {
      return;
    }
    sessionList.textContent = error instanceof Error ? error.message : "无法吊销会话";
  }
}

refreshUsers.addEventListener("click", () => {
  void loadAdminUsers();
});
refreshAdminTasks.addEventListener("click", () => {
  void loadAdminTasks();
});
refreshSessions.addEventListener("click", () => {
  void loadAdminSessions();
});
resourceStatus.addEventListener("click", () => {
  void queryResourceStatus();
});
resourceSet.addEventListener("change", () => {
  void queryResourceStatus();
});
document.addEventListener("visibilitychange", () => {
  if (document.hidden) window.clearTimeout(resourcePollTimer);
  else if (currentPage() === "manage" && resourceSet.value && !resourceStatus.disabled) void queryResourceStatus(true);
});
resourcePrepare.addEventListener("click", () => {
  void prepareResource();
});

refreshBusinessResource.addEventListener("click", () => {
  void syncBusinessResource();
});
dockTabs.addEventListener("click", (event) => {
  const btn = (event.target as HTMLElement | null)?.closest?.("button[data-dock]");
  if (btn instanceof HTMLButtonElement && btn.dataset.dock) {
    selectDockTab(btn.dataset.dock);
  }
});
window.addEventListener("resize", () => {
  syncDockLayout();
});
syncDockLayout();
