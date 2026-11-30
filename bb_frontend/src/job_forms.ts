// 17173 业务页参数表单：表单值 → flow.* arguments。纯函数，DOM 接线在 index.ts。
// 字段语义以服务端 protenix.input.validate / pxdesign.input.validate 为准，这里只做形状组装与明显缺失提示。

export type EntityKind = "proteinChain" | "dnaSequence" | "rnaSequence" | "ligand" | "ion";

export const entityKinds: ReadonlyArray<{ kind: EntityKind; label: string; placeholder: string }> = [
  { kind: "proteinChain", label: "蛋白链", placeholder: "氨基酸序列，如 AAAAAAAAAA" },
  { kind: "dnaSequence", label: "DNA", placeholder: "碱基序列，如 ATGC" },
  { kind: "rnaSequence", label: "RNA", placeholder: "碱基序列，如 AUGC" },
  { kind: "ligand", label: "配体", placeholder: "CCD_ATP、SMILES 或 FILE_bbfile:<file_id>" },
  { kind: "ion", label: "离子", placeholder: "CCD 码，如 MG" },
];

export type EntityRow = { kind: EntityKind; value: string; count: number };

export type ProtenixForm = {
  name: string;
  entities: EntityRow[];
  seeds: string;
  sample: number;
  useMSA: boolean;
};

export type ChainRow = { id: string; crop: string; hotspots: string };

export type PXDesignForm = {
  taskName: string;
  binderLength: number;
  targetRef: string;
  chains: ChainRow[];
  useMSA: boolean;
};

export type BuildResult = { ok: true; args: Record<string, unknown> } | { ok: false; reason: string };

export const decaAlanineExample: ProtenixForm = {
  name: "deca_alanine",
  entities: [{ kind: "proteinChain", value: "AAAAAAAAAA", count: 1 }],
  seeds: "101",
  sample: 1,
  useMSA: false,
};

// 与 example_test/params/pxdesign_pdl1.json 一致；target 文件由页面上传后填 ref。
export const pdl1Example: PXDesignForm = {
  taskName: "pdl1_quick",
  binderLength: 80,
  targetRef: "",
  chains: [{ id: "A", crop: "1-116", hotspots: "40,99,107" }],
  useMSA: false,
};

function entityBody(row: EntityRow): Record<string, unknown> {
  const value = row.value.trim();
  switch (row.kind) {
    case "ligand":
      return { ligand: { ligand: value, count: row.count } };
    case "ion":
      return { ion: { ion: value.toUpperCase(), count: row.count } };
    default:
      return { [row.kind]: { sequence: value.replace(/\s+/g, "").toUpperCase(), count: row.count } };
  }
}

export function buildProtenixArgs(form: ProtenixForm): BuildResult {
  const name = form.name.trim();
  if (name === "") {
    return { ok: false, reason: "请填写任务名" };
  }
  const rows = form.entities.filter((row) => row.value.trim() !== "");
  if (rows.length === 0) {
    return { ok: false, reason: "至少填写一个实体" };
  }
  const bad = rows.find((row) => !Number.isInteger(row.count) || row.count < 1);
  if (bad) {
    return { ok: false, reason: "实体数量必须是正整数" };
  }
  const args: Record<string, unknown> = {
    input_data: { name, sequences: rows.map(entityBody) },
    use_msa: form.useMSA,
  };
  const seeds = form.seeds.replace(/\s+/g, "");
  if (seeds !== "") {
    args.seeds = seeds;
  }
  if (Number.isFinite(form.sample) && form.sample > 0) {
    args.sample = form.sample;
  }
  return { ok: true, args };
}

function splitList(text: string): string[] {
  return text.split(/[,，\s]+/).map((item) => item.trim()).filter((item) => item !== "");
}

export function buildPXDesignArgs(form: PXDesignForm): BuildResult {
  if (form.targetRef === "") {
    return { ok: false, reason: "请选择目标结构文件（PDB/CIF）" };
  }
  if (!Number.isInteger(form.binderLength) || form.binderLength < 1) {
    return { ok: false, reason: "binder_length 必须是正整数" };
  }
  const chains: Record<string, unknown> = {};
  for (const row of form.chains) {
    const id = row.id.trim();
    if (id === "") {
      continue;
    }
    const crop = splitList(row.crop);
    const hotspots = splitList(row.hotspots).map(Number);
    if (crop.length === 0 && hotspots.length === 0) {
      chains[id] = "all";
      continue;
    }
    const body: Record<string, unknown> = {};
    if (crop.length > 0) {
      body.crop = crop;
    }
    if (hotspots.length > 0) {
      body.hotspots = hotspots;
    }
    chains[id] = body;
  }
  if (Object.keys(chains).length === 0) {
    return { ok: false, reason: "至少填写一条目标链" };
  }
  const inputData: Record<string, unknown> = {
    binder_length: form.binderLength,
    target: { file: form.targetRef, chains },
  };
  const taskName = form.taskName.trim();
  if (taskName !== "") {
    inputData.task_name = taskName;
  }
  return { ok: true, args: { input_data: inputData, preset: "preview", use_msa: form.useMSA } };
}

export function structureFileAllowed(name: string): boolean {
  return /\.(pdb|cif)$/i.test(name);
}

// file.upload 要求标准 base64。
export function bytesToBase64(bytes: Uint8Array): string {
  let binary = "";
  const step = 0x8000;
  for (let i = 0; i < bytes.length; i += step) {
    binary += String.fromCharCode(...bytes.subarray(i, i + step));
  }
  return btoa(binary);
}
