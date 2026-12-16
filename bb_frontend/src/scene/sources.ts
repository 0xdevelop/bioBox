import { asRecord, taskFromPayload } from "../task_view.ts";
import type { SceneHistoryLine, SceneHubKind, SceneSource, SceneTaskSummary } from "./types.ts";
import { lastHubIdFromSummary, shortId } from "./hubs.ts";
import { bandToken } from "./clock.ts";

function parseRecord(value: unknown): Record<string, unknown> | null {
  const rec = asRecord(value);
  if (rec !== null) {
    return rec;
  }
  if (typeof value === "string" && value.trim() !== "") {
    try {
      return asRecord(JSON.parse(value));
    } catch {
      return null;
    }
  }
  return null;
}

function asInputRoot(task: Record<string, unknown> | null): Record<string, unknown> | null {
  if (task === null) {
    return null;
  }
  const direct = parseRecord(task.input_payload) ?? parseRecord(task.input);
  if (direct !== null) {
    return direct;
  }
  return task;
}

function pushChain(list: SceneSource[], kind: SceneSource["kind"], name: string, sequence: string, count: number, index: number): void {
  const seq = sequence.replace(/\s+/g, "");
  const preview = seq.length <= 24 ? seq : `${seq.slice(0, 14)}…${seq.slice(-6)}`;
  const label = name !== "" ? name : `${kind} ${index + 1}`;
  list.push({
    id: `${kind}-${index}`,
    label: count > 1 ? `${label} ×${count}` : label,
    kind,
    detail: seq === "" ? "" : `${preview}  (${seq.length} aa)`,
    units: Math.max(1, seq.length) * Math.max(1, count),
  });
}

export function sourcesFromTask(value: unknown): SceneSource[] {
  const task = taskFromPayload(value);
  const root = asInputRoot(task);
  if (root === null) {
    return [];
  }
  const inputData = root.input_data ?? root.input;
  const blocks = Array.isArray(inputData) ? inputData : asRecord(inputData) !== null ? [inputData] : [];
  const out: SceneSource[] = [];
  let index = 0;
  for (const block of blocks) {
    const row = asRecord(block);
    const jobName = typeof row?.name === "string" ? row.name : "";
    const target = asRecord(row?.target);
    const chainCount = Object.keys(asRecord(target?.chains) ?? {}).filter((id) => id.trim() !== "").length;
    if (typeof target?.file === "string" && /^bbfile:\S+$/.test(target.file) && chainCount > 0) {
      const label = typeof row?.task_name === "string" && row.task_name.trim() !== "" ? row.task_name : "目标结构";
      out.push({ id: `target-${index}`, label, kind: "other", detail: `目标结构 · ${chainCount} 条链`, units: chainCount });
      index += 1;
    }
    const sequences = Array.isArray(row?.sequences) ? row.sequences : [];
    for (const item of sequences) {
      const rec = asRecord(item);
      if (rec === null) {
        continue;
      }
      const protein = asRecord(rec.proteinChain);
      if (protein !== null) {
        const sequence = typeof protein.sequence === "string" ? protein.sequence : "";
        const count = typeof protein.count === "number" ? protein.count : 1;
        pushChain(out, "protein", jobName, sequence, count, index);
        index += 1;
        continue;
      }
      const ion = asRecord(rec.ion);
      if (typeof ion?.ion === "string" && ion.ion.trim() !== "") {
        const count = typeof ion.count === "number" && ion.count > 0 ? ion.count : 1;
        out.push({ id: `ion-${index}`, label: jobName || "离子", kind: "other", detail: `${ion.ion} ×${count}`, units: count });
        index += 1;
        continue;
      }
      const ligand = asRecord(rec.ligand);
      if (ligand !== null) {
        const smi = typeof ligand.smiles === "string" ? ligand.smiles : typeof ligand.ccd === "string" ? `CCD ${ligand.ccd}` : "ligand";
        out.push({ id: `ligand-${index}`, label: jobName || "ligand", kind: "ligand", detail: smi, units: 1 });
        index += 1;
        continue;
      }
      const dna = asRecord(rec.dnaSequence) ?? asRecord(rec.rnaSequence);
      if (dna !== null) {
        const sequence = typeof dna.sequence === "string" ? dna.sequence : "";
        const kind = rec.dnaSequence ? "dna" : "rna";
        pushChain(out, kind, jobName, sequence, 1, index);
        index += 1;
      }
    }
  }
  if (out.length === 0 && typeof root.input === "string" && root.input !== "") {
    out.push({ id: "input-path", label: "input", kind: "other", detail: root.input, units: 1 });
  }
  return out;
}

export function bandLinesFromTask(value: unknown, extras: { logTail?: string[]; sequence?: string; useMsa?: boolean | null }): string[] {
  const task = taskFromPayload(value);
  if (task === null) {
    return ["IDLE"];
  }
  const run = typeof task.run_status === "string" ? task.run_status : "";
  const keys: string[] = [];
  const method = typeof task.method === "string" ? task.method : "";
  const taskId = typeof task.task_id === "string" ? task.task_id : "";
  const proc = typeof task.process_status === "string" ? task.process_status : "";
  if (method !== "") {
    keys.push(method.toUpperCase());
  }
  if (taskId !== "") {
    keys.push(shortId(taskId));
  }
  if (run !== "") {
    keys.push(proc !== "" ? `${run}/${proc}` : run);
  }
  if (typeof extras.useMsa === "boolean") {
    keys.push(`use_msa ${extras.useMsa}`);
  }
  if (extras.sequence) {
    keys.push(bandToken(extras.sequence, 24));
  }
  const logs = (extras.logTail ?? []).map((line) => bandToken(line, 32)).filter((line) => line !== "");
  // Running: fill the band with live log tail. Done: keep short keys plus a few log/file names, no full paths.
  const lines = run === "running" || run === "queued" ? [...keys, ...logs] : [...keys, ...logs.slice(-8)];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const line of lines) {
    const token = bandToken(line, 32);
    if (token === "" || seen.has(token)) {
      continue;
    }
    seen.add(token);
    out.push(token);
  }
  return out.length > 0 ? out : ["IDLE"];
}

export function historyLinesFromTasks(
  tasks: SceneTaskSummary[],
  currentId: string,
  lastHubByTaskId: Record<string, string> = {},
): SceneHistoryLine[] {
  return tasks.map((task) => {
    const fromGet = lastHubByTaskId[task.taskId];
    const inferred = lastHubIdFromSummary(task.runStatus, task.processStatus);
    const hubId = fromGet && fromGet !== "" ? fromGet : inferred.hubId;
    let kind: SceneHubKind = inferred.kind;
    if (fromGet && fromGet !== "" && task.runStatus === "running") {
      kind = "wait";
    }
    const label = [task.method !== "" ? task.method : "task", shortId(task.taskId)].filter(Boolean).join(" ");
    return {
      taskId: task.taskId,
      method: task.method,
      label,
      runStatus: task.runStatus,
      processStatus: task.processStatus,
      hubId,
      kind,
      current: currentId !== "" && task.taskId === currentId,
    };
  });
}
