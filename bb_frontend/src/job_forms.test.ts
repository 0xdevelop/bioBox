import { describe, expect, test } from "bun:test";
import { buildProtenixArgs, buildPXDesignArgs, bytesToBase64, decaAlanineExample, ligandFileAllowed, pdl1Example, structureFileAllowed } from "./job_forms.ts";

describe("buildProtenixArgs", () => {
  test("deca-alanine example matches example_test/params/protenix_deca_ala.json", () => {
    expect(buildProtenixArgs(decaAlanineExample)).toEqual({
      ok: true,
      args: {
        input_data: { name: "deca_alanine", sequences: [{ proteinChain: { sequence: "AAAAAAAAAA", count: 1 } }] },
        seeds: "101",
        sample: 1,
        use_msa: false,
      },
    });
  });

  test("ligand and ion use their own keys; blank rows are dropped", () => {
    const result = buildProtenixArgs({
      name: "mix",
      entities: [
        { kind: "proteinChain", value: " aa aa ", count: 2 },
        { kind: "ligand", value: "CCD_ATP", count: 1 },
        { kind: "ion", value: "mg", count: 1 },
        { kind: "dnaSequence", value: "", count: 1 },
      ],
      seeds: "101, 102",
      sample: 2,
      useMSA: true,
    });
    expect(result).toEqual({
      ok: true,
      args: {
        input_data: {
          name: "mix",
          sequences: [
            { proteinChain: { sequence: "AAAA", count: 2 } },
            { ligand: { ligand: "CCD_ATP", count: 1 } },
            { ion: { ion: "MG", count: 1 } },
          ],
        },
        seeds: "101,102",
        sample: 2,
        use_msa: true,
      },
    });
  });

  test("rejects empty name, no entities, bad count", () => {
    expect(buildProtenixArgs({ ...decaAlanineExample, name: " " }).ok).toBe(false);
    expect(buildProtenixArgs({ ...decaAlanineExample, entities: [] }).ok).toBe(false);
    expect(buildProtenixArgs({ ...decaAlanineExample, entities: [{ kind: "ion", value: "MG", count: 0 }] }).ok).toBe(false);
  });
});

describe("buildPXDesignArgs", () => {
  test("pdl1 example matches example_test/params/pxdesign_pdl1.json once a file ref is set", () => {
    expect(buildPXDesignArgs({ ...pdl1Example, targetRef: "bbfile:<file_id>" })).toEqual({
      ok: true,
      args: {
        input_data: {
          task_name: "pdl1_quick",
          binder_length: 80,
          target: { file: "bbfile:<file_id>", chains: { A: { crop: ["1-116"], hotspots: [40, 99, 107] } } },
        },
        preset: "preview",
        use_msa: false,
      },
    });
  });

  test("crop/hotspots chain and an all chain", () => {
    expect(buildPXDesignArgs({
      taskName: "pdl1_quick",
      binderLength: 80,
      targetRef: "bbfile:abc",
      chains: [{ id: "A", crop: "1-116", hotspots: "40, 99,107" }, { id: "B", crop: "", hotspots: "" }, { id: "", crop: "1-2", hotspots: "" }],
      useMSA: false,
    })).toEqual({
      ok: true,
      args: {
        input_data: {
          task_name: "pdl1_quick",
          binder_length: 80,
          target: { file: "bbfile:abc", chains: { A: { crop: ["1-116"], hotspots: [40, 99, 107] }, B: "all" } },
        },
        preset: "preview",
        use_msa: false,
      },
    });
  });

  test("requires target, binder_length and a chain", () => {
    const base = { taskName: "", binderLength: 80, targetRef: "bbfile:x", chains: [{ id: "A", crop: "", hotspots: "" }], useMSA: false };
    expect(buildPXDesignArgs({ ...base, targetRef: "" }).ok).toBe(false);
    expect(buildPXDesignArgs({ ...base, binderLength: 0 }).ok).toBe(false);
    expect(buildPXDesignArgs({ ...base, chains: [] }).ok).toBe(false);
  });
});

test("structure file extensions and base64", () => {
  expect(structureFileAllowed("5o45.CIF")).toBe(true);
  expect(structureFileAllowed("x.sdf")).toBe(false);
  expect(ligandFileAllowed("ligand.SDF")).toBe(true);
  expect(ligandFileAllowed("ligand.pdb")).toBe(true);
  expect(ligandFileAllowed("ligand.mol2")).toBe(true);
  expect(ligandFileAllowed("target.cif")).toBe(false);
  expect(bytesToBase64(new TextEncoder().encode("ATOM"))).toBe("QVRPTQ==");
});
