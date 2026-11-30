package bb_ability_pxdesign

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/goccy/go-yaml"
)

// MethodPXDesignInputValidate 是 pxdesign 入参的同步校验基础方法，与提交方法共用 schema 和 ValidateInput。
const MethodPXDesignInputValidate = "pxdesign.input.validate"

// 业务参数键（顶层 arguments）。preset/N_*/dtype/eta_*/use_msa 是 CLI 参数，不进 input_data。
var argumentKeys = []string{"input_data", "dump_dir", "use_msa", "preset", "N_sample", "N_step", "N_max_runs", "dtype", "eta_max", "eta_min", "eta_type"}

// removedArguments 是已删除的旧输入方式，给出明确迁移提示。
var removedArguments = map[string]string{
	"input":       "server paths are no longer accepted; pass input_data and reference uploaded files as bbfile:<file_id> (file.upload)",
	"attachments": "inline attachments are no longer accepted; upload files with file.upload and reference them as bbfile:<file_id>",
}

var (
	chainIDText = regexp.MustCompile(`^[A-Za-z0-9]{1,4}$`)
	cropText    = regexp.MustCompile(`^(\d+)-(\d+)$`)
)

// ValidateInput 是 pxdesign 入参的唯一校验函数：pxdesign.input.validate、Worker 的 input_preparation、
// 组合方法都调用它。input_data 是上游面向用户的 YAML 结构（binder_length、task_name?、target{file, chains}），
// target.file 只接受 bbfile:<file_id>（pdb/cif）。返回规范化 input_data（引用未展开）与摘要。
func ValidateInput(ctx context.Context, input interface{}) (map[string]interface{}, map[string]interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, nil, invalid("arguments must be an object")
	}
	for key := range params {
		if removed, isRemoved := removedArguments[key]; isRemoved {
			return nil, nil, invalid("%s: %s", key, removed)
		}
		if !contains(argumentKeys, key) {
			return nil, nil, invalid("unknown argument %q", key)
		}
	}
	if err := validateTopLevel(params); err != nil {
		return nil, nil, err
	}
	data, isObject := params["input_data"].(map[string]interface{})
	if !isObject {
		if raw, exists := params["input_data"]; !exists || raw == nil {
			return nil, nil, invalid("input_data is required")
		}
		return nil, nil, invalid("input_data: must be an object")
	}
	for key := range data {
		if !contains([]string{"task_name", "binder_length", "target"}, key) {
			return nil, nil, invalid("input_data: unknown field %q", key)
		}
	}
	out := map[string]interface{}{}
	if raw, exists := data["task_name"]; exists {
		name, isText := raw.(string)
		if !isText || strings.TrimSpace(name) == "" {
			return nil, nil, invalid("input_data.task_name: must be a non-empty string")
		}
		out["task_name"] = name
	}
	binderLength, isInt := intValue(data["binder_length"])
	if !isInt || binderLength < 1 {
		return nil, nil, invalid("input_data.binder_length: required positive integer")
	}
	out["binder_length"] = binderLength
	target, isObject := data["target"].(map[string]interface{})
	if !isObject {
		return nil, nil, invalid("input_data.target: required object with file and chains")
	}
	for key := range target {
		if key != "file" && key != "chains" {
			return nil, nil, invalid("input_data.target: unknown field %q", key)
		}
	}
	ref, isText := target["file"].(string)
	if !isText || ref == "" {
		return nil, nil, invalid("input_data.target.file: required bbfile:<file_id> of an uploaded pdb/cif")
	}
	if _, isRef := bb_ability_file.ParseRef(ref); !isRef {
		return nil, nil, invalid("input_data.target.file: must be bbfile:<file_id>; server paths are not accepted")
	}
	record, err := bb_ability_file.ResolveRef(ctx, ref, "pdb", "cif")
	if err != nil {
		if coded, isCoded := err.(*bb_api_error_code.Error); isCoded && coded.Code != bb_api_error_code.InvalidArguments {
			return nil, nil, err
		}
		return nil, nil, invalid("input_data.target.file: %s", errorMessage(err))
	}
	chainsRaw, isObject := target["chains"].(map[string]interface{})
	if !isObject || len(chainsRaw) == 0 {
		return nil, nil, invalid("input_data.target.chains: required non-empty object, e.g. {\"A\": \"all\"}")
	}
	ids := make([]string, 0, len(chainsRaw))
	for id := range chainsRaw {
		ids = append(ids, id)
	}
	sort.Strings(ids)
	chains := map[string]interface{}{}
	chainSummary := make([]interface{}, 0, len(ids))
	for _, id := range ids {
		at := "input_data.target.chains." + id
		if !chainIDText.MatchString(id) {
			return nil, nil, invalid("%s: chain ID must be 1-4 letters or digits", at)
		}
		chain, info, chainErr := validateChain(at, chainsRaw[id])
		if chainErr != nil {
			return nil, nil, chainErr
		}
		chains[id] = chain
		info["id"] = id
		chainSummary = append(chainSummary, info)
	}
	out["target"] = map[string]interface{}{"file": ref, "chains": chains}
	summary := map[string]interface{}{
		"binder_length": binderLength,
		"target":        map[string]interface{}{"file_id": record.FileID, "name": record.Name, "format": record.Format},
		"chains":        chainSummary,
		"preset":        stringOr(params["preset"], "preview"),
		"use_msa":       boolValue(params["use_msa"]),
	}
	return out, summary, nil
}

func validateTopLevel(params map[string]interface{}) error {
	if value, ok := params["preset"]; ok {
		if text, isText := value.(string); !isText || !contains([]string{"preview", "extended", "custom"}, text) {
			return invalid("preset: must be preview, extended or custom")
		}
	}
	if value, ok := params["dtype"]; ok {
		if text, isText := value.(string); !isText || (text != "bf16" && text != "fp32") {
			return invalid("dtype: must be bf16 or fp32")
		}
	}
	for _, key := range []string{"N_sample", "N_step", "N_max_runs"} {
		if value, ok := params[key]; ok {
			if n, isInt := intValue(value); !isInt || n < 1 {
				return invalid("%s: must be a positive integer", key)
			}
		}
	}
	for _, key := range []string{"eta_max", "eta_min"} {
		if value, ok := params[key]; ok {
			if _, isNumber := floatValue(value); !isNumber {
				return invalid("%s: must be a number", key)
			}
		}
	}
	if value, ok := params["use_msa"]; ok {
		if _, isBool := value.(bool); !isBool {
			return invalid("use_msa: must be true or false")
		}
	}
	for _, key := range []string{"dump_dir", "eta_type"} {
		if value, ok := params[key]; ok {
			if text, isText := value.(string); !isText || strings.TrimSpace(text) == "" {
				return invalid("%s: must be a non-empty string", key)
			}
		}
	}
	return nil
}

// validateChain 接受 "all" 或 {crop?: ["a-b",…] | "a-b,…", hotspots?: [int]}；受管 preview 不接受 msa。
func validateChain(at string, raw interface{}) (interface{}, map[string]interface{}, error) {
	if text, isText := raw.(string); isText {
		if text != "all" {
			return nil, nil, invalid("%s: must be \"all\" or an object with crop/hotspots", at)
		}
		return "all", map[string]interface{}{"crop": "all"}, nil
	}
	body, isObject := raw.(map[string]interface{})
	if !isObject {
		return nil, nil, invalid("%s: must be \"all\" or an object with crop/hotspots", at)
	}
	out := map[string]interface{}{}
	info := map[string]interface{}{"crop": "all"}
	for key, value := range body {
		switch key {
		case "crop":
			ranges, err := cropRanges(at+".crop", value)
			if err != nil {
				return nil, nil, err
			}
			out["crop"] = ranges
			info["crop"] = ranges
		case "hotspots":
			list, isList := value.([]interface{})
			if !isList {
				return nil, nil, invalid("%s.hotspots: must be an array of residue numbers", at)
			}
			hotspots := make([]interface{}, 0, len(list))
			for k, item := range list {
				n, isInt := intValue(item)
				if !isInt || n < 1 {
					return nil, nil, invalid("%s.hotspots[%d]: must be a positive residue number", at, k)
				}
				hotspots = append(hotspots, n)
			}
			out["hotspots"] = hotspots
			info["hotspots"] = hotspots
		case "msa":
			return nil, nil, invalid("%s.msa: MSA directories are not accepted; the managed runtime runs with use_msa=false", at)
		default:
			return nil, nil, invalid("%s: unknown field %q", at, key)
		}
	}
	if len(out) == 0 {
		return "all", info, nil
	}
	return out, info, nil
}

func cropRanges(at string, raw interface{}) ([]interface{}, error) {
	var items []interface{}
	switch typed := raw.(type) {
	case string:
		for _, part := range strings.Split(typed, ",") {
			items = append(items, strings.TrimSpace(part))
		}
	case []interface{}:
		items = typed
	default:
		return nil, invalid("%s: must be an array of ranges such as [\"1-116\"]", at)
	}
	if len(items) == 0 {
		return nil, invalid("%s: at least one range is required", at)
	}
	out := make([]interface{}, 0, len(items))
	for k, item := range items {
		text, isText := item.(string)
		match := cropText.FindStringSubmatch(text)
		if !isText || match == nil {
			return nil, invalid("%s[%d]: range must look like \"1-116\"", at, k)
		}
		from, _ := strconv.Atoi(match[1])
		to, _ := strconv.Atoi(match[2])
		if from < 1 || from > to {
			return nil, invalid("%s[%d]: range start must be >= 1 and <= end", at, k)
		}
		out = append(out, text)
	}
	return out, nil
}

// stageInputData 把 target.file 引用拷入 input/files/ 并改写为作业内绝对路径，
// 再按上游面向用户格式写 input/input.yaml（上游只对 .yaml 走 parse_yaml_to_json 与字段校验）。
func stageInputData(ctx context.Context, jobDir string, data map[string]interface{}) (string, error) {
	target := data["target"].(map[string]interface{})
	path, err := bb_ability_file.Materialize(ctx, target["file"].(string), filepath.Join(jobDir, "input", "files"), "pdb", "cif")
	if err != nil {
		return "", err
	}
	body, err := inputYAML(data, path)
	if err != nil {
		return "", err
	}
	inputDir := filepath.Join(jobDir, "input")
	if err = os.MkdirAll(inputDir, 0o755); err != nil {
		return "", err
	}
	stagedPath := filepath.Join(inputDir, "input.yaml")
	return stagedPath, os.WriteFile(stagedPath, body, 0o644)
}

// inputYAML 生成上游面向用户的 YAML：target.file 换成作业内绝对路径，其余字段原样。
func inputYAML(data map[string]interface{}, targetPath string) ([]byte, error) {
	staged := map[string]interface{}{}
	for key, value := range data {
		staged[key] = value
	}
	target := data["target"].(map[string]interface{})
	staged["target"] = map[string]interface{}{"file": targetPath, "chains": target["chains"]}
	return yaml.Marshal(staged)
}

// ValidateMethod 是 pxdesign.input.validate 的执行函数：无副作用，返回 normalized 与 summary。
func ValidateMethod(ctx context.Context, input interface{}) (interface{}, error) {
	normalized, summary, err := ValidateInput(ctx, input)
	if err != nil {
		return nil, err
	}
	return map[string]interface{}{"valid": true, "normalized": normalized, "summary": summary}, nil
}

func invalid(format string, args ...interface{}) error {
	return &bb_api_error_code.Error{Code: bb_api_error_code.InvalidArguments, Message: fmt.Sprintf(format, args...)}
}

func errorMessage(err error) string {
	if coded, ok := err.(*bb_api_error_code.Error); ok {
		return coded.Message
	}
	return err.Error()
}

func contains(list []string, value string) bool {
	for _, item := range list {
		if item == value {
			return true
		}
	}
	return false
}

func intValue(raw interface{}) (int, bool) {
	switch typed := raw.(type) {
	case int:
		return typed, true
	case int64:
		return int(typed), true
	case float64:
		if typed == float64(int(typed)) {
			return int(typed), true
		}
	case json.Number:
		n, err := strconv.Atoi(typed.String())
		return n, err == nil
	}
	return 0, false
}

func floatValue(raw interface{}) (float64, bool) {
	switch typed := raw.(type) {
	case int:
		return float64(typed), true
	case int64:
		return float64(typed), true
	case float64:
		return typed, true
	case json.Number:
		n, err := typed.Float64()
		return n, err == nil
	}
	return 0, false
}

func boolValue(raw interface{}) bool {
	value, _ := raw.(bool)
	return value
}

func stringOr(raw interface{}, fallback string) string {
	if text, ok := raw.(string); ok && text != "" {
		return text
	}
	return fallback
}
