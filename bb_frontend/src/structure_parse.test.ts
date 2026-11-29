import { expect, test } from "bun:test";
import { parseStructureText } from "./structure_parse.ts";

const cif = `loop_
_atom_site.group_PDB
_atom_site.id
_atom_site.type_symbol
_atom_site.label_atom_id
_atom_site.label_alt_id
_atom_site.label_comp_id
_atom_site.label_asym_id
_atom_site.label_seq_id
_atom_site.Cartn_x
_atom_site.Cartn_y
_atom_site.Cartn_z
_atom_site.occupancy
_atom_site.pdbx_PDB_model_num
ATOM 1 C CA . ALA A 1 1.000 2.000 3.000 1.00 1
ATOM 2 N N . ALA A 1 1.200 1.400 2.400 1.00 1
ATOM 3 C CA . ALA A 2 4.200 2.100 3.100 1.00 1
`;

const pdb = `ATOM      1  CA  ALA A   1       1.000   2.000   3.000  1.00  0.00           C
ATOM      2  CA  ALA A   2       4.200   2.100   3.100  1.00  0.00           C
`;

test("parseStructureText reads official row-oriented mmCIF atoms", () => {
  const atoms = parseStructureText(cif);
  expect(atoms.length).toBe(3);
  expect(atoms[0]).toMatchObject({ name: "CA", residue: "ALA", chain: "A", x: 1, y: 2, z: 3, model: "1" });
});

test("parseStructureText reads fixed-width PDB atoms", () => {
  const atoms = parseStructureText(pdb);
  expect(atoms.length).toBe(2);
  expect(atoms[1]).toMatchObject({ name: "CA", residue: "ALA", chain: "A", x: 4.2 });
});

test("empty or non-structure text does not invent atoms", () => {
  expect(parseStructureText("")).toEqual([]);
  expect(parseStructureText("# just a comment")).toEqual([]);
});
