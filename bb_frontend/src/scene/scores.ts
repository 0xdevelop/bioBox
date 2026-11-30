import { asRecord } from "../task_view.ts";
import type { ArtifactInfo } from "../tasks.ts";
import type { SceneSpectrumItem } from "./types.ts";

const scoreKeys = ["plddt", "ptm", "iptm", "ranking_score", "gpde"] as const;

function sampleLabel(path: string): string {
  const m = path.match(/sample[_\-]?(\d+)/i);
  if (m) {
    return `sample_${m[1]}`;
  }
  const name = path.split("/").pop() ?? path;
  return name;
}

export function scoresFromConfidence(value: unknown): Record<string, number> {
  const body = asRecord(value);
  if (body === null) {
    return {};
  }
  const out: Record<string, number> = {};
  for (const key of scoreKeys) {
    const raw = body[key];
    if (typeof raw === "number" && Number.isFinite(raw)) {
      out[key] = raw;
    }
  }
  return out;
}

export function formatScores(scores: Record<string, number>): string {
  const parts: string[] = [];
  if (typeof scores.plddt === "number") {
    parts.push(`pLDDT ${scores.plddt.toFixed(1)}`);
  }
  if (typeof scores.ptm === "number") {
    parts.push(`pTM ${scores.ptm.toFixed(3)}`);
  }
  if (typeof scores.iptm === "number" && scores.iptm !== 0) {
    parts.push(`ipTM ${scores.iptm.toFixed(3)}`);
  }
  if (typeof scores.ranking_score === "number") {
    parts.push(`rank ${scores.ranking_score.toFixed(3)}`);
  }
  return parts.join("  ");
}

export function confidencePathForSample(artifacts: ArtifactInfo[], cifPath: string): string | null {
  const sample = cifPath.match(/sample[_\-]?(\d+)/i)?.[1];
  if (sample === undefined) {
    return null;
  }
  const hit = artifacts.find((item) => {
    if (item.kind !== "json" && !item.path.endsWith(".json")) {
      return false;
    }
    return /confidence/i.test(item.path) && new RegExp(`sample[_-]?${sample}`, "i").test(item.path);
  });
  return hit?.path ?? null;
}

export function weightFromScoresOrSize(scores: Record<string, number>, size: number, maxSize: number): number {
  if (typeof scores.plddt === "number" && Number.isFinite(scores.plddt)) {
    return Math.min(1, Math.max(0.12, scores.plddt / 100));
  }
  if (typeof scores.ptm === "number" && Number.isFinite(scores.ptm)) {
    return Math.min(1, Math.max(0.12, scores.ptm));
  }
  if (typeof scores.ranking_score === "number" && Number.isFinite(scores.ranking_score)) {
    return Math.min(1, Math.max(0.12, scores.ranking_score));
  }
  if (maxSize > 0 && size > 0) {
    return 0.16 + 0.84 * (size / maxSize);
  }
  return 0.22;
}

export function spectrumFromArtifacts(
  artifacts: ArtifactInfo[],
  scoresByPath: Record<string, Record<string, number>> = {},
  taskId = "",
  current = false,
): SceneSpectrumItem[] {
  const maxSize = artifacts.reduce((max, item) => Math.max(max, item.size || 0), 0);
  return artifacts
    .filter((item) => item.path !== "")
    .map((item) => {
      const scores = scoresByPath[item.path] ?? scoresByPath[`${taskId}::${item.path}`] ?? {};
      const kind = item.kind || (item.path.endsWith(".pdb") ? "pdb" : item.path.endsWith(".cif") ? "cif" : item.path.endsWith(".json") ? "json" : item.path.endsWith(".log") ? "log" : "");
      return {
        id: taskId !== "" ? `${taskId}::${item.path}` : item.path,
        taskId,
        path: item.path,
        label: sampleLabel(item.path),
        kind,
        scoreText: formatScores(scores),
        scores,
        size: item.size || 0,
        weight: weightFromScoresOrSize(scores, item.size || 0, maxSize),
        current,
      };
    });
}

export function logTailFromText(text: string, limit = 24): string[] {
  const lines = text.replace(/\r/g, "").split("\n").map((line) => line.replace(/\x1b\[[0-9;]*m/g, "").trimEnd());
  return lines.filter((line) => line.trim() !== "").slice(-limit);
}

export function useMsaFromTask(value: unknown): boolean | null {
  const body = asRecord(value);
  const task = body === null ? null : (asRecord(body.task) ?? body);
  const input = task === null ? null : (asRecord(task.input_payload) ?? asRecord(task.input) ?? task);
  if (input !== null && typeof input.use_msa === "boolean") {
    return input.use_msa;
  }
  return null;
}
