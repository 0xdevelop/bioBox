package bb_ability_file

import "testing"

// 上传只认行业文件：扩展名声明的格式必须与内容一致，伪装文件被拒。
func TestSniffFormatRejectsDisguisedFiles(t *testing.T) {
	cases := []struct {
		format string
		body   string
		ok     bool
	}{
		{"pdb", "HEADER    TEST\nATOM      1  N   ALA A   1      11.104   6.134  -6.504  1.00  0.00           N\nEND\n", true},
		{"cif", "data_5O45\nloop_\n_atom_site.group_PDB\nATOM\n", true},
		{"sdf", "lig\n\n\n  0  0  0  0  0  0            999 V2000\nM  END\n$$$$\n", true},
		{"mol2", "@<TRIPOS>MOLECULE\nx\n@<TRIPOS>ATOM\n", true},
		{"a3m", ">query\nACDE\n", true},
		{"pdb", "{\"sequences\": []}", false},
		{"cif", "#!/bin/sh\nrm -rf /\n", false},
		{"pdb", "ATOM  \x00binary", false},
		{"a3m", "not fasta", false},
	}
	for _, c := range cases {
		err := SniffFormat(c.format, []byte(c.body))
		if (err == nil) != c.ok {
			t.Fatalf("format=%s ok=%t err=%v body=%q", c.format, c.ok, err, c.body)
		}
	}
}

func TestParseRefOnlyAcceptsBBFilePrefix(t *testing.T) {
	if id, ok := ParseRef("bbfile:2b7c1f7e-0000-4000-8000-000000000000"); !ok || id == "" {
		t.Fatal("bbfile ref should parse")
	}
	for _, raw := range []string{"/etc/passwd", "./x.cif", "file:abc", "FILE_/tmp/a.sdf"} {
		if _, ok := ParseRef(raw); ok {
			t.Fatalf("%q must not be a file reference", raw)
		}
	}
}
