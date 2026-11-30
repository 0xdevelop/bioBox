package bb_ability_protenix

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
)

// MethodProtenixInputValidate 是 protenix 入参的同步校验基础方法，与提交方法共用 schema 和 ValidateInput。
const MethodProtenixInputValidate = "protenix.input.validate"

// 业务参数键（顶层 arguments）。seeds/sample/step/cycle/dtype/use_msa/model_name 是 CLI 参数，不进 input_data。
var argumentKeys = []string{"version", "input_data", "out_dir", "model_name", "seeds", "cycle", "step", "sample", "dtype", "use_msa", "use_default_params"}

// removedArguments 是已删除的旧输入方式，给出明确迁移提示。
var removedArguments = map[string]string{
	"input":       "server paths are no longer accepted; pass input_data and reference uploaded files as bbfile:<file_id> (file.upload)",
	"attachments": "inline attachments are no longer accepted; upload files with file.upload and reference them as bbfile:<file_id>",
}

var (
	ccdCode      = regexp.MustCompile(`^CCD_[A-Za-z0-9]{1,5}(_[A-Za-z0-9]{1,5})*$`)
	ionCode      = regexp.MustCompile(`^[A-Z][A-Z0-9]{0,2}$`)
	smilesText   = regexp.MustCompile(`^[A-Za-z0-9@+\-\[\]\(\)=#$%:/\\.*~]+$`)
	seedsText    = regexp.MustCompile(`^\d+(,\d+)*$`)
	chainIDText  = regexp.MustCompile(`^[A-Za-z0-9]{1,4}$`)
	polymerAlpha = map[string]string{
		"proteinChain": "ACDEFGHIKLMNPQRSTVWYX",
		"dnaSequence":  "ACGTN",
		"rnaSequence":  "ACGUN",
	}
	entityTypes = []string{"proteinChain", "dnaSequence", "rnaSequence", "ligand", "ion"}
)

// ValidateInput 是 protenix 入参的唯一校验函数：protenix.input.validate、Worker 的 input_preparation、
// 组合方法都调用它。返回规范化后的作业数组（bbfile 引用已核对归属但未展开路径）与摘要。
// 失败统一 10003，消息以 JSON 指针定位，如 input_data[0].sequences[1].proteinChain.sequence: invalid residue 'B' at 7。
func ValidateInput(ctx context.Context, input interface{}) ([]interface{}, map[string]interface{}, error) {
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
	raw, exists := params["input_data"]
	if !exists || raw == nil {
		return nil, nil, invalid("input_data is required")
	}
	var jobs []interface{}
	switch typed := raw.(type) {
	case map[string]interface{}:
		jobs = []interface{}{typed}
	case []interface{}:
		jobs = typed
	default:
		return nil, nil, invalid("input_data: must be an object or an array of objects")
	}
	if len(jobs) == 0 {
		return nil, nil, invalid("input_data: at least one job is required")
	}
	normalized := make([]interface{}, 0, len(jobs))
	chains := make([]interface{}, 0)
	totalResidues := 0
	for i, item := range jobs {
		at := fmt.Sprintf("input_data[%d]", i)
		job, err := validateJob(ctx, at, item)
		if err != nil {
			return nil, nil, err
		}
		for _, entity := range job["sequences"].([]interface{}) {
			info := entitySummary(entity.(map[string]interface{}))
			info["job"] = i
			chains = append(chains, info)
			if length, ok := info["length"].(int); ok {
				totalResidues += length * info["count"].(int)
			}
		}
		normalized = append(normalized, job)
	}
	summary := map[string]interface{}{"jobs": len(normalized), "entities": chains, "polymer_residues": totalResidues, "use_msa": boolValue(params["use_msa"])}
	return normalized, summary, nil
}

func validateTopLevel(params map[string]interface{}) error {
	if value, ok := params["version"]; ok {
		if text, isText := value.(string); !isText || (text != "v1" && text != "v2") {
			return invalid("version: must be v1 or v2")
		}
	}
	if value, ok := params["dtype"]; ok {
		if text, isText := value.(string); !isText || (text != "bf16" && text != "fp32") {
			return invalid("dtype: must be bf16 or fp32")
		}
	}
	if value, ok := params["seeds"]; ok {
		if text, isText := value.(string); !isText || !seedsText.MatchString(text) {
			return invalid("seeds: must be comma-separated non-negative integers, e.g. 101 or 101,102")
		}
	}
	for _, key := range []string{"cycle", "step", "sample"} {
		if value, ok := params[key]; ok {
			if n, isInt := intValue(value); !isInt || n < 1 {
				return invalid("%s: must be a positive integer", key)
			}
		}
	}
	for _, key := range []string{"use_msa", "use_default_params"} {
		if value, ok := params[key]; ok {
			if _, isBool := value.(bool); !isBool {
				return invalid("%s: must be true or false", key)
			}
		}
	}
	for _, key := range []string{"model_name", "out_dir"} {
		if value, ok := params[key]; ok {
			if text, isText := value.(string); !isText || strings.TrimSpace(text) == "" {
				return invalid("%s: must be a non-empty string", key)
			}
		}
	}
	return nil
}

func validateJob(ctx context.Context, at string, item interface{}) (map[string]interface{}, error) {
	job, ok := item.(map[string]interface{})
	if !ok {
		return nil, invalid("%s: must be an object", at)
	}
	for key := range job {
		if !contains([]string{"name", "sequences", "covalent_bonds", "constraint", "modelSeeds", "assembly_id"}, key) {
			return nil, invalid("%s: unknown field %q", at, key)
		}
	}
	name, ok := job["name"].(string)
	if !ok || strings.TrimSpace(name) == "" {
		return nil, invalid("%s.name: required non-empty string", at)
	}
	sequences, ok := job["sequences"].([]interface{})
	if !ok || len(sequences) == 0 {
		return nil, invalid("%s.sequences: required non-empty array", at)
	}
	out := map[string]interface{}{"name": name}
	entities := make([]interface{}, 0, len(sequences))
	for j, raw := range sequences {
		entity, err := validateEntity(ctx, fmt.Sprintf("%s.sequences[%d]", at, j), raw)
		if err != nil {
			return nil, err
		}
		entities = append(entities, entity)
	}
	out["sequences"] = entities
	if bonds, exists := job["covalent_bonds"]; exists {
		list, isList := bonds.([]interface{})
		if !isList {
			return nil, invalid("%s.covalent_bonds: must be an array", at)
		}
		for k, bond := range list {
			if _, isObject := bond.(map[string]interface{}); !isObject {
				return nil, invalid("%s.covalent_bonds[%d]: must be an object", at, k)
			}
		}
		out["covalent_bonds"] = list
	}
	if seeds, exists := job["modelSeeds"]; exists {
		list, isList := seeds.([]interface{})
		if !isList {
			return nil, invalid("%s.modelSeeds: must be an array of integers", at)
		}
		for k, seed := range list {
			if n, isInt := intValue(seed); !isInt || n < 0 {
				return nil, invalid("%s.modelSeeds[%d]: must be a non-negative integer", at, k)
			}
		}
		out["modelSeeds"] = list
	}
	if assembly, exists := job["assembly_id"]; exists {
		if _, isText := assembly.(string); !isText {
			return nil, invalid("%s.assembly_id: must be a string", at)
		}
		out["assembly_id"] = assembly
	}
	if constraint, exists := job["constraint"]; exists {
		if _, isObject := constraint.(map[string]interface{}); !isObject {
			return nil, invalid("%s.constraint: must be an object", at)
		}
		out["constraint"] = constraint
	}
	return out, nil
}

func validateEntity(ctx context.Context, at string, raw interface{}) (map[string]interface{}, error) {
	wrapper, ok := raw.(map[string]interface{})
	if !ok || len(wrapper) != 1 {
		return nil, invalid("%s: must be an object with exactly one of %s", at, strings.Join(entityTypes, "/"))
	}
	var kind string
	var body map[string]interface{}
	for key, value := range wrapper {
		kind = key
		body, ok = value.(map[string]interface{})
	}
	if !contains(entityTypes, kind) {
		return nil, invalid("%s: unknown entity type %q (want one of %s)", at, kind, strings.Join(entityTypes, "/"))
	}
	at += "." + kind
	if !ok {
		return nil, invalid("%s: must be an object", at)
	}
	count, ok := intValue(body["count"])
	if !ok || count < 1 {
		return nil, invalid("%s.count: required positive integer", at)
	}
	if err := validateChainIDs(at, body["id"], count); err != nil {
		return nil, err
	}
	allowed := []string{"count", "id"}
	switch kind {
	case "proteinChain", "dnaSequence", "rnaSequence":
		allowed = append(allowed, "sequence", "modifications", "pairedMsaPath", "unpairedMsaPath", "templatesPath")
		if err := validatePolymer(at, kind, body); err != nil {
			return nil, err
		}
	case "ligand":
		allowed = append(allowed, "ligand")
		if err := validateLigand(ctx, at, body["ligand"]); err != nil {
			return nil, err
		}
	case "ion":
		allowed = append(allowed, "ion")
		code, isText := body["ion"].(string)
		if !isText || !ionCode.MatchString(code) {
			return nil, invalid("%s.ion: required element/CCD code such as MG or NA", at)
		}
	}
	for key := range body {
		if !contains(allowed, key) {
			return nil, invalid("%s: unknown field %q", at, key)
		}
	}
	return map[string]interface{}{kind: body}, nil
}

func validatePolymer(at, kind string, body map[string]interface{}) error {
	sequence, ok := body["sequence"].(string)
	if !ok || sequence == "" {
		return invalid("%s.sequence: required non-empty string", at)
	}
	alphabet := polymerAlpha[kind]
	for i, r := range sequence {
		if !strings.ContainsRune(alphabet, r) {
			return invalid("%s.sequence: invalid residue '%c' at %d (allowed %s)", at, r, i+1, alphabet)
		}
	}
	for _, key := range []string{"pairedMsaPath", "unpairedMsaPath", "templatesPath"} {
		if _, exists := body[key]; exists {
			return invalid("%s.%s: MSA/template files are not accepted; the managed runtime runs with use_msa=false", at, key)
		}
	}
	mods, exists := body["modifications"]
	if !exists {
		return nil
	}
	list, ok := mods.([]interface{})
	if !ok {
		return invalid("%s.modifications: must be an array", at)
	}
	typeKey, positionKey := "modificationType", "basePosition"
	if kind == "proteinChain" {
		typeKey, positionKey = "ptmType", "ptmPosition"
	}
	for k, raw := range list {
		modAt := fmt.Sprintf("%s.modifications[%d]", at, k)
		mod, isObject := raw.(map[string]interface{})
		if !isObject {
			return invalid("%s: must be an object", modAt)
		}
		if code, isText := mod[typeKey].(string); !isText || !ccdCode.MatchString(code) {
			return invalid("%s.%s: required CCD code such as CCD_HY3", modAt, typeKey)
		}
		position, isInt := intValue(mod[positionKey])
		if !isInt || position < 1 || position > len(sequence) {
			return invalid("%s.%s: must be within 1..%d", modAt, positionKey, len(sequence))
		}
		for key := range mod {
			if key != typeKey && key != positionKey {
				return invalid("%s: unknown field %q", modAt, key)
			}
		}
	}
	return nil
}

// validateLigand 接受 CCD_ 码、SMILES 或 FILE_bbfile:<file_id>（pdb/sdf/mol/mol2）；拒绝任何服务器路径。
func validateLigand(ctx context.Context, at string, raw interface{}) error {
	value, ok := raw.(string)
	if !ok || value == "" {
		return invalid("%s.ligand: required string (CCD_xxx, SMILES, or FILE_bbfile:<file_id>)", at)
	}
	switch {
	case strings.HasPrefix(value, "FILE_"):
		ref := strings.TrimPrefix(value, "FILE_")
		if _, isRef := bb_ability_file.ParseRef(ref); !isRef {
			return invalid("%s.ligand: file ligands must be FILE_bbfile:<file_id>; server paths are not accepted", at)
		}
		if _, err := bb_ability_file.ResolveRef(ctx, ref, "pdb", "sdf", "mol", "mol2"); err != nil {
			if coded, isCoded := err.(*bb_api_error_code.Error); isCoded && coded.Code != bb_api_error_code.InvalidArguments {
				return err
			}
			return invalid("%s.ligand: %s", at, errorMessage(err))
		}
	case strings.HasPrefix(value, "CCD_"):
		if !ccdCode.MatchString(value) {
			return invalid("%s.ligand: invalid CCD code %q", at, value)
		}
	default:
		if !smilesText.MatchString(value) {
			return invalid("%s.ligand: not a valid SMILES string", at)
		}
	}
	return nil
}

func validateChainIDs(at string, raw interface{}, count int) error {
	if raw == nil {
		return nil
	}
	list, ok := raw.([]interface{})
	if !ok || len(list) != count {
		return invalid("%s.id: must be an array of %d chain IDs (one per copy)", at, count)
	}
	for k, item := range list {
		if text, isText := item.(string); !isText || !chainIDText.MatchString(text) {
			return invalid("%s.id[%d]: chain ID must be 1-4 letters or digits", at, k)
		}
	}
	return nil
}

func entitySummary(entity map[string]interface{}) map[string]interface{} {
	for kind, raw := range entity {
		body := raw.(map[string]interface{})
		count, _ := intValue(body["count"])
		info := map[string]interface{}{"type": kind, "count": count}
		if sequence, ok := body["sequence"].(string); ok {
			info["length"] = len(sequence)
		}
		if ligand, ok := body["ligand"].(string); ok {
			info["ligand"] = ligand
		}
		if ion, ok := body["ion"].(string); ok {
			info["ion"] = ion
		}
		return info
	}
	return map[string]interface{}{}
}

// stageInputData 在作业目录展开 FILE_bbfile 引用（拷入 input/files/）后写 input/input.json。
func stageInputData(ctx context.Context, jobDir string, jobs []interface{}) (string, error) {
	filesDir := filepath.Join(jobDir, "input", "files")
	for _, rawJob := range jobs {
		for _, rawEntity := range rawJob.(map[string]interface{})["sequences"].([]interface{}) {
			ligand, ok := rawEntity.(map[string]interface{})["ligand"].(map[string]interface{})
			if !ok {
				continue
			}
			value, _ := ligand["ligand"].(string)
			if !strings.HasPrefix(value, "FILE_"+bb_ability_file.RefPrefix) {
				continue
			}
			path, err := bb_ability_file.Materialize(ctx, strings.TrimPrefix(value, "FILE_"), filesDir, "pdb", "sdf", "mol", "mol2")
			if err != nil {
				return "", err
			}
			ligand["ligand"] = "FILE_" + path
		}
	}
	inputDir := filepath.Join(jobDir, "input")
	if err := os.MkdirAll(inputDir, 0o755); err != nil {
		return "", err
	}
	body, err := json.MarshalIndent(jobs, "", "  ")
	if err != nil {
		return "", err
	}
	staged := filepath.Join(inputDir, "input.json")
	return staged, os.WriteFile(staged, body, 0o644)
}

// ValidateMethod 是 protenix.input.validate 的执行函数：无副作用，返回 normalized 与 summary。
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

func boolValue(raw interface{}) bool {
	value, _ := raw.(bool)
	return value
}
