import { asRecord, taskFromPayload } from "../task_view.ts";
import type { SceneSource } from "./types.ts";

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
  });
}

export function sourcesFromTask(value: unknown): SceneSource[] {
  const task = taskFromPayload(value);
  const root = asInputRoot(task);
  if (root === null) {
    return [];
  }
  const inputData = root.input_data ?? root.input;
  const blocks = Array.isArray(inputData) ? inputData : [];
  const out: SceneSource[] = [];
  let index = 0;
  for (const block of blocks) {
    const row = asRecord(block);
    const jobName = typeof row?.name === "string" ? row.name : "";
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
      const ligand = asRecord(rec.ligand);
      if (ligand !== null) {
        const smi = typeof ligand.smiles === "string" ? ligand.smiles : typeof ligand.ccd === "string" ? `CCD ${ligand.ccd}` : "ligand";
        out.push({ id: `ligand-${index}`, label: jobName || "ligand", kind: "ligand", detail: smi });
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
    out.push({ id: "input-path", label: "input", kind: "other", detail: root.input });
  }
  return out;
}

export function bandLinesFromTask(value: unknown, extras: { logTail?: string[]; sequence?: string; useMsa?: boolean | null }): string[] {
  const task = taskFromPayload(value);
  const lines: string[] = [];
  if (task === null) {
    return ["IDLE"];
  }
  const method = typeof task.method === "string" ? task.method : "";
  const taskId = typeof task.task_id === "string" ? task.task_id : "";
  const run = typeof task.run_status === "string" ? task.run_status : "";
  const proc = typeof task.process_status === "string" ? task.process_status : "";
  if (method !== "") {
    lines.push(method.toUpperCase());
  }
  if (taskId !== "") {
    lines.push(`task ${taskId}`);
  }
  if (run !== "") {
    lines.push(`run_status ${run}${proc !== "" ? ` / ${proc}` : ""}`);
  }
  if (typeof task.progress === "number") {
    lines.push(`progress ${task.progress}`);
  }
  if (typeof extras.useMsa === "boolean") {
    lines.push(`use_msa ${extras.useMsa}`);
  }
  if (extras.sequence) {
    lines.push(extras.sequence);
  }
  for (const line of extras.logTail ?? []) {
    const text = line.trim();
    if (text !== "") {
      lines.push(text.slice(0, 140));
    }
  }
  return lines.length > 0 ? lines : ["IDLE"];
}
