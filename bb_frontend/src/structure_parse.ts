// CIF/PDB parser taken from bb_test_ui/flow_debug.html (PARSE_CIF_BEGIN/END).
// Coordinates come only from the file text; this does not invent atoms.

export type ParsedAtom = {
  x: number;
  y: number;
  z: number;
  element: string;
  name: string;
  seq: number | null;
  chain: string;
  residue: string;
  insertion: string;
  model: string;
  alt: string;
  segment: number;
  occupancy: number;
};

export function parseStructureText(text: string): ParsedAtom[] {
  const atoms: ParsedAtom[] = [];
  const lines = String(text).split(/\r?\n/);
  let headers: string[] = [];
  let model = "1";
  let segment = 0;
  const clean = (v: string) => (!v || v === "." || v === "?" ? "" : v);
  const push = (a: ParsedAtom) => {
    if ([a.x, a.y, a.z].every(Number.isFinite) && (!a.alt || a.alt === "A" || a.alt === "1") && a.occupancy !== 0) {
      atoms.push(a);
    }
  };
  for (const line of lines) {
    const t = line.trim();
    if (t === "loop_" || t.startsWith("#")) {
      headers = [];
      continue;
    }
    if (t.startsWith("_atom_site.")) {
      headers.push(t.split(/\s+/)[0]);
      continue;
    }
    if (headers.length && t && !t.startsWith("_")) {
      const cols = (t.match(/'(?:[^']*)'|"(?:[^"]*)"|\S+/g) || []).map((v) => v.replace(/^(['"])(.*)\1$/, "$2"));
      if (cols.length !== headers.length) {
        continue;
      }
      const row = Object.fromEntries(headers.map((h, i) => [h.slice(11), clean(cols[i])]));
      const seq = row.label_seq_id || row.auth_seq_id;
      push({
        x: Number(row.Cartn_x || NaN),
        y: Number(row.Cartn_y || NaN),
        z: Number(row.Cartn_z || NaN),
        element: row.type_symbol || "C",
        name: row.label_atom_id || row.auth_atom_id || "",
        seq: seq ? Number(seq) : null,
        chain: row.label_asym_id || row.auth_asym_id || "",
        residue: row.label_comp_id || row.auth_comp_id || "",
        insertion: row.pdbx_PDB_ins_code || "",
        model: row.pdbx_PDB_model_num || "1",
        alt: row.label_alt_id || "",
        segment: 0,
        occupancy: row.occupancy ? Number(row.occupancy) : 1,
      });
      continue;
    }
    if (t.startsWith("_")) {
      headers = [];
      continue;
    }
    if (line.startsWith("MODEL ")) {
      model = line.slice(10, 14).trim() || "1";
      segment = 0;
      continue;
    }
    if (line.startsWith("TER")) {
      segment += 1;
      continue;
    }
    if (!line.startsWith("ATOM  ") && !line.startsWith("HETATM")) {
      continue;
    }
    push({
      x: parseFloat(line.slice(30, 38)),
      y: parseFloat(line.slice(38, 46)),
      z: parseFloat(line.slice(46, 54)),
      element: line.slice(76, 78).trim() || line.slice(12, 16).trim()[0] || "C",
      name: line.slice(12, 16).trim(),
      seq: Number(line.slice(22, 26)),
      chain: line.slice(21, 22).trim(),
      residue: line.slice(17, 20).trim(),
      insertion: line.slice(26, 27).trim(),
      model,
      alt: line.slice(16, 17).trim(),
      segment,
      occupancy: parseFloat(line.slice(54, 60)),
    });
  }
  return atoms;
}

const amino = new Set("ALA ARG ASN ASP CYS GLN GLU GLY HIS ILE LEU LYS MET PHE PRO SER THR TRP TYR VAL MSE".split(" "));

export function backboneLinks(atoms: ParsedAtom[]): { ca: ParsedAtom[]; links: Array<[ParsedAtom, ParsedAtom]> } {
  const ca = atoms.filter((a) => a.name === "CA" && a.element === "C" && amino.has(a.residue));
  const links: Array<[ParsedAtom, ParsedAtom]> = [];
  const seen = new Set<string>();
  for (let i = 1; i < ca.length; i += 1) {
    const a = ca[i - 1];
    const b = ca[i];
    if (a.model !== b.model || a.chain !== b.chain || a.segment !== b.segment || a.insertion || b.insertion || b.seq !== (a.seq ?? 0) + 1) {
      continue;
    }
    const key = [b.model, b.chain, b.segment, b.seq].join("|");
    if (seen.has(key)) {
      continue;
    }
    seen.add(key);
    const distance = Math.hypot(b.x - a.x, b.y - a.y, b.z - a.z);
    if (distance < 2.5 || distance > 4.5) {
      continue;
    }
    links.push([a, b]);
  }
  return { ca, links };
}
