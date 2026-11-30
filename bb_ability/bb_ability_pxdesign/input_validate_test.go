package bb_ability_pxdesign

import (
	"context"
	"strings"
	"testing"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/goccy/go-yaml"
)

func design(target map[string]interface{}) map[string]interface{} {
	return map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 80, "target": target}}
}

// 引用校验之前的字段错误逐条带字段路径返回 10003；bbfile 归属与格式由 bb_ability_file 的接口测试覆盖。
func TestValidateInputRejectsWithFieldPath(t *testing.T) {
	ref := "bbfile:00000000-0000-0000-0000-000000000000"
	cases := []struct {
		args map[string]interface{}
		want string
	}{
		{map[string]interface{}{}, "input_data is required"},
		{map[string]interface{}{"input_data": []interface{}{}}, "input_data: must be an object"},
		{map[string]interface{}{"input_data": map[string]interface{}{"target": map[string]interface{}{"file": ref}}}, "input_data.binder_length: required positive integer"},
		{map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 0}}, "input_data.binder_length: required positive integer"},
		{design(map[string]interface{}{"file": "/data/5o45.cif", "chains": map[string]interface{}{"A": "all"}}), "input_data.target.file: must be bbfile:<file_id>"},
		{design(map[string]interface{}{"file": "./examples/5o45.cif"}), "input_data.target.file: must be bbfile:<file_id>"},
		{map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 80, "name": "x"}}, `input_data: unknown field "name"`},
		{map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 80}, "preset": "fast"}, "preset: must be preview, extended or custom"},
		{map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 80}, "N_sample": 0}, "N_sample: must be a positive integer"},
		{map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 80}, "attachments": []interface{}{}}, "attachments: inline attachments are no longer accepted"},
	}
	for _, c := range cases {
		_, _, err := ValidateInput(context.Background(), c.args)
		coded, ok := bb_api_error_code.As(err)
		if !ok || coded.Code != bb_api_error_code.InvalidArguments || !strings.HasPrefix(coded.Message, c.want) {
			t.Errorf("want prefix %q, got %v", c.want, err)
		}
	}
}

func TestValidateChainForms(t *testing.T) {
	good := []interface{}{
		"all",
		map[string]interface{}{},
		map[string]interface{}{"crop": []interface{}{"1-116"}, "hotspots": []interface{}{40.0, 99.0, 107.0}},
		map[string]interface{}{"crop": "1-50,80-100"},
	}
	for _, raw := range good {
		if _, _, err := validateChain("c", raw); err != nil {
			t.Errorf("%v: %v", raw, err)
		}
	}
	bad := map[string]interface{}{
		"c: must be":                              "full",
		"c.crop[0]: range must look like":         map[string]interface{}{"crop": []interface{}{"1..9"}},
		"c.crop[0]: range start":                  map[string]interface{}{"crop": []interface{}{"9-1"}},
		"c.hotspots[1]: must be a positive":       map[string]interface{}{"hotspots": []interface{}{3.0, -1.0}},
		"c.msa: MSA directories are not accepted": map[string]interface{}{"msa": "./msa/PDL1/0"},
	}
	for want, raw := range bad {
		if _, _, err := validateChain("c", raw); err == nil || !strings.HasPrefix(err.Error(), want) {
			t.Errorf("want %q, got %v", want, err)
		}
	}
}

// 落盘 YAML 必须是上游 parse_yaml_to_json 读取的面向用户结构，target.file 为作业内绝对路径。
func TestInputYAMLMatchesUpstreamShape(t *testing.T) {
	data := map[string]interface{}{
		"task_name":     "pdl1",
		"binder_length": 80,
		"target": map[string]interface{}{"file": "bbfile:x", "chains": map[string]interface{}{
			"A": map[string]interface{}{"crop": []interface{}{"1-116"}, "hotspots": []interface{}{40, 99, 107}},
			"B": "all",
		}},
	}
	body, err := inputYAML(data, "/jobs/t/input/files/x.cif")
	if err != nil {
		t.Fatal(err)
	}
	var back struct {
		TaskName     string `yaml:"task_name"`
		BinderLength int    `yaml:"binder_length"`
		Target       struct {
			File   string                 `yaml:"file"`
			Chains map[string]interface{} `yaml:"chains"`
		} `yaml:"target"`
	}
	if err = yaml.Unmarshal(body, &back); err != nil {
		t.Fatalf("%s: %v", body, err)
	}
	chainA, _ := back.Target.Chains["A"].(map[string]interface{})
	if back.TaskName != "pdl1" || back.BinderLength != 80 || back.Target.File != "/jobs/t/input/files/x.cif" || back.Target.Chains["B"] != "all" || chainA["crop"] == nil {
		t.Fatalf("yaml shape: %s", body)
	}
	if data["target"].(map[string]interface{})["file"] != "bbfile:x" {
		t.Fatal("normalized input must keep the bbfile reference")
	}
}
