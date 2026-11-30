package bb_ability_protenix

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
)

func isInvalidArguments(err error) bool {
	coded, ok := bb_api_error_code.As(err)
	return ok && coded.Code == bb_api_error_code.InvalidArguments
}

func protein(sequence string) map[string]interface{} {
	return map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": sequence, "count": 1}}
}

func job(entities ...interface{}) map[string]interface{} {
	return map[string]interface{}{"name": "job", "sequences": entities}
}

// 官方示例 JSON 与十丙氨酸都必须通过；摘要统计实体与残基。
func TestValidateInputAcceptsUpstreamExamples(t *testing.T) {
	deca := map[string]interface{}{"input_data": job(protein("AAAAAAAAAA")), "seeds": "101", "sample": 1, "use_msa": false}
	_, summary, err := ValidateInput(context.Background(), deca)
	if err != nil || summary["polymer_residues"] != 10 || summary["jobs"] != 1 {
		t.Fatalf("deca-alanine: %v %v", summary, err)
	}
	// 上游源码不在仓库内；设 BIOBOX_PROTENIX_SRC 指向 protenix 源码根目录时逐个核对官方示例。
	var examples []string
	if root := os.Getenv("BIOBOX_PROTENIX_SRC"); root != "" {
		top, _ := filepath.Glob(filepath.Join(root, "examples", "*.json"))
		nested, _ := filepath.Glob(filepath.Join(root, "examples", "*", "*.json"))
		examples = append(top, nested...)
	}
	checked := 0
	for _, path := range examples {
		body, readErr := os.ReadFile(path)
		if readErr != nil {
			t.Fatal(readErr)
		}
		var data interface{}
		if json.Unmarshal(body, &data) != nil {
			continue
		}
		if strings.Contains(path, "example_with_json_template") && !strings.Contains(string(body), "\"name\"") {
			continue // 模板数据夹具，不是推理输入
		}
		pathFree := !strings.Contains(string(body), "Path\"") && !strings.Contains(string(body), "\"msa\"") && !strings.Contains(string(body), "FILE_") && !strings.Contains(string(body), "\"mmcif\"")
		if !pathFree {
			// 带 MSA/模板/本地文件路径的示例按契约拒绝；去掉这些路径字段后其余结构仍须通过。
			if _, _, err = ValidateInput(context.Background(), map[string]interface{}{"input_data": data}); !isInvalidArguments(err) {
				t.Errorf("%s: path fields must be rejected, got %v", filepath.Base(path), err)
			}
			if strings.Contains(string(body), "FILE_") {
				continue
			}
			data = stripPathFields(data)
		}
		if _, _, err = ValidateInput(context.Background(), map[string]interface{}{"input_data": data}); err != nil {
			t.Errorf("%s: %v", filepath.Base(path), err)
		}
		checked++
	}
	t.Logf("upstream examples checked: %d", checked)
}

func TestValidateInputRejectsWithJSONPointer(t *testing.T) {
	cases := []struct {
		args map[string]interface{}
		want string
	}{
		{map[string]interface{}{}, "input_data is required"},
		{map[string]interface{}{"input_data": job(protein("AAAAAABAA"))}, "input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7"},
		{map[string]interface{}{"input_data": []interface{}{job(protein("AAA")), map[string]interface{}{"sequences": []interface{}{protein("A")}}}}, "input_data[1].name: required non-empty string"},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"ions": map[string]interface{}{"ion": "MG", "count": 1}})}, `input_data[0].sequences[0]: unknown entity type "ions"`},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"ion": map[string]interface{}{"ion": "MG", "count": 0}})}, "input_data[0].sequences[0].ion.count: required positive integer"},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"ligand": map[string]interface{}{"ligand": "FILE_/etc/passwd", "count": 1}})}, "input_data[0].sequences[0].ligand.ligand: file ligands must be FILE_bbfile:<file_id>"},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": "AAA", "count": 1, "pairedMsaPath": "/data/x.a3m"}})}, "input_data[0].sequences[0].proteinChain.pairedMsaPath: MSA/template files are not accepted"},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": "AAA", "count": 1, "modifications": []interface{}{map[string]interface{}{"ptmType": "CCD_HY3", "ptmPosition": 4}}}})}, "input_data[0].sequences[0].proteinChain.modifications[0].ptmPosition: must be within 1..3"},
		{map[string]interface{}{"input_data": job(map[string]interface{}{"dnaSequence": map[string]interface{}{"sequence": "ACGU", "count": 1}})}, "input_data[0].sequences[0].dnaSequence.sequence: invalid residue 'U' at 4"},
		{map[string]interface{}{"input_data": job(protein("AAA")), "seeds": "1;2"}, "seeds: must be comma-separated"},
		{map[string]interface{}{"input_data": job(protein("AAA")), "sample": 0}, "sample: must be a positive integer"},
		{map[string]interface{}{"input_data": job(protein("AAA")), "attachments": []interface{}{}}, "attachments: inline attachments are no longer accepted"},
	}
	for _, c := range cases {
		_, _, err := ValidateInput(context.Background(), c.args)
		if !isInvalidArguments(err) || !strings.HasPrefix(err.Error(), c.want) {
			t.Errorf("want prefix %q, got %v", c.want, err)
		}
	}
}

func TestValidateInputAcceptsLigandIonAndModifications(t *testing.T) {
	data := job(
		map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": "PREACHINGS", "count": 2, "id": []interface{}{"A", "B"},
			"modifications": []interface{}{map[string]interface{}{"ptmType": "CCD_HY3", "ptmPosition": 1}}}},
		map[string]interface{}{"rnaSequence": map[string]interface{}{"sequence": "GUAC", "count": 1}},
		map[string]interface{}{"ligand": map[string]interface{}{"ligand": "CCD_ATP", "count": 1}},
		map[string]interface{}{"ligand": map[string]interface{}{"ligand": "Nc1ncnc2c1ncn2[C@@H]1O[C@H](CO)[C@@H](O)[C@H]1O", "count": 1}},
		map[string]interface{}{"ion": map[string]interface{}{"ion": "MG", "count": 2}},
	)
	normalized, summary, err := ValidateInput(context.Background(), map[string]interface{}{"input_data": data})
	if err != nil || len(normalized) != 1 || len(summary["entities"].([]interface{})) != 5 || summary["polymer_residues"] != 24 {
		t.Fatalf("mixed entities: %v %v", summary, err)
	}
}

func stripPathFields(value interface{}) interface{} {
	switch typed := value.(type) {
	case map[string]interface{}:
		for _, key := range []string{"msa", "pairedMsaPath", "unpairedMsaPath", "templatesPath", "mmcif", "templateIndices", "queryIndices"} {
			delete(typed, key)
		}
		for key, item := range typed {
			typed[key] = stripPathFields(item)
		}
	case []interface{}:
		for i, item := range typed {
			typed[i] = stripPathFields(item)
		}
	}
	return value
}
