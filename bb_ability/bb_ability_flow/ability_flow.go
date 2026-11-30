// Package bb_ability_flow 注册组合接口 flow.*：每个组合方法按序直接调用基础方法的同一批 Go 函数，
// 失败时 error_msg 以出错的基础方法名开头、错误码保持该步原值。提交类组合先跑与基础方法相同的校验，
// 再经同一 AcceptAsyncTask 入队，入队即返回 task_id；推理只在 Worker 中执行。
package bb_ability_flow

import (
	"context"
	"encoding/json"
	"fmt"
	"path"
	"strings"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_protenix"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_pxdesign"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_task"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_supported_methods"
)

const (
	MethodFlowProtenixPredict = "flow.protenix.predict"
	MethodFlowPXDesignDesign  = "flow.pxdesign.design"
	MethodFlowTaskResult      = "flow.task.result"
)

func LoadAPIMethods() {
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFlowProtenixPredict,
		Description: "提交 Protenix 预测：先同步校验（与 protenix.input.validate 同一函数），通过后按 protenix 原样入队，返回 {task_id, run_status, summary, steps}。入参与 protenix 相同。",
		Composite:   []string{bb_ability_protenix.MethodProtenixInputValidate, bb_ability_protenix.MethodProtenix},
		InputSchema: bb_ability_protenix.InputSchema(),
		Execute:     ProtenixPredict,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFlowPXDesignDesign,
		Description: "提交 PXDesign 设计：先 file.get 核对 input_data.target.file 引用的文件，再同步校验（与 pxdesign.input.validate 同一函数），通过后按 pxdesign 原样入队，返回 {task_id, run_status, target, summary, steps}。入参与 pxdesign 相同。",
		Composite:   []string{bb_ability_file.MethodFileGet, bb_ability_pxdesign.MethodPXDesignInputValidate, bb_ability_pxdesign.MethodPXDesign},
		InputSchema: bb_ability_pxdesign.InputSchema(),
		Execute:     PXDesignDesign,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFlowTaskResult,
		Description: "取任务结果（只读）：task.get；任务 done/success 时再 task.artifacts 列产物，并用 task.artifact 读取首选结构（PXDesign 取通过过滤的 rank_1，Protenix 取 sample_0）。未完成只返回 task，不算错误。返回 {task, artifacts?, top_structure?, steps}。",
		Composite:   []string{bb_ability_task.MethodTaskGet, bb_ability_task.MethodTaskArtifacts, bb_ability_task.MethodTaskArtifact},
		InputSchema: bb_api_auth_common.InputSchema(
			map[string]interface{}{"task_id": bb_api_auth_common.StringSchema("", 36, 36)},
			"task_id",
		),
		Execute: TaskResult,
	})
}

// stepError 让失败消息以出错的基础方法名开头；业务错误码保持该步原值。
func stepError(step string, err error) error {
	if coded, ok := bb_api_error_code.As(err); ok {
		return &bb_api_error_code.Error{Code: coded.Code, Message: step + ": " + coded.Message}
	}
	return fmt.Errorf("%s: %w", step, err)
}

func done(step string) map[string]interface{} {
	return map[string]interface{}{"method": step, "ok": true}
}

// accept 与 APIExecuter 受理 Async 方法调用同一 AcceptAsyncTask；任务 method 记基础方法名，Worker 执行同一 Execute。
func accept(ctx context.Context, method string, params map[string]interface{}) (map[string]interface{}, error) {
	accepted, err := bb_ability_task.AcceptAsyncTask(ctx, method, params)
	if err != nil {
		return nil, stepError(method, err)
	}
	return accepted.(map[string]interface{}), nil
}

func ProtenixPredict(ctx context.Context, input interface{}) (interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, stepError(bb_ability_protenix.MethodProtenixInputValidate, bb_api_error_code.ErrInvalidArguments)
	}
	_, summary, err := bb_ability_protenix.ValidateInput(ctx, params)
	if err != nil {
		return nil, stepError(bb_ability_protenix.MethodProtenixInputValidate, err)
	}
	accepted, err := accept(ctx, bb_ability_protenix.MethodProtenix, params)
	if err != nil {
		return nil, err
	}
	return map[string]interface{}{
		"task_id":    accepted["task_id"],
		"run_status": accepted["run_status"],
		"summary":    summary,
		"steps": []interface{}{
			done(bb_ability_protenix.MethodProtenixInputValidate),
			map[string]interface{}{"method": bb_ability_protenix.MethodProtenix, "ok": true, "task_id": accepted["task_id"]},
		},
	}, nil
}

func PXDesignDesign(ctx context.Context, input interface{}) (interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, stepError(bb_ability_file.MethodFileGet, bb_api_error_code.ErrInvalidArguments)
	}
	fileID, err := targetFileID(params)
	if err != nil {
		return nil, stepError(bb_ability_file.MethodFileGet, err)
	}
	target, err := bb_ability_file.Get(ctx, map[string]interface{}{"file_id": fileID})
	if err != nil {
		return nil, stepError(bb_ability_file.MethodFileGet, err)
	}
	_, summary, err := bb_ability_pxdesign.ValidateInput(ctx, params)
	if err != nil {
		return nil, stepError(bb_ability_pxdesign.MethodPXDesignInputValidate, err)
	}
	accepted, err := accept(ctx, bb_ability_pxdesign.MethodPXDesign, params)
	if err != nil {
		return nil, err
	}
	return map[string]interface{}{
		"task_id":    accepted["task_id"],
		"run_status": accepted["run_status"],
		"target":     target,
		"summary":    summary,
		"steps": []interface{}{
			done(bb_ability_file.MethodFileGet),
			done(bb_ability_pxdesign.MethodPXDesignInputValidate),
			map[string]interface{}{"method": bb_ability_pxdesign.MethodPXDesign, "ok": true, "task_id": accepted["task_id"]},
		},
	}, nil
}

// targetFileID 从 input_data.target.file 取 bbfile 引用的 file_id，作为 file.get 的入参。
func targetFileID(params map[string]interface{}) (string, error) {
	data, _ := params["input_data"].(map[string]interface{})
	target, _ := data["target"].(map[string]interface{})
	ref, _ := target["file"].(string)
	fileID, ok := bb_ability_file.ParseRef(ref)
	if !ok || fileID == "" {
		return "", &bb_api_error_code.Error{Code: bb_api_error_code.InvalidArguments, Message: "file_id is required: input_data.target.file must be " + bb_ability_file.RefPrefix + "<file_id>"}
	}
	return fileID, nil
}

func TaskResult(ctx context.Context, input interface{}) (interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, stepError(bb_ability_task.MethodTaskGet, bb_api_error_code.ErrInvalidArguments)
	}
	got, err := bb_ability_task.TaskGet(ctx, params)
	if err != nil {
		return nil, stepError(bb_ability_task.MethodTaskGet, err)
	}
	task, _ := got.(map[string]interface{})["task"].(map[string]interface{})
	out := map[string]interface{}{"task": task}
	steps := []interface{}{done(bb_ability_task.MethodTaskGet)}
	if task["run_status"] != bb_ability_task.RunStatusDone || task["process_status"] != bb_ability_task.ProcessStatusSuccess {
		out["steps"] = steps
		return out, nil
	}
	taskID := task["task_id"]
	listed, err := bb_ability_task.TaskArtifacts(ctx, map[string]interface{}{"task_id": taskID})
	if err != nil {
		return nil, stepError(bb_ability_task.MethodTaskArtifacts, err)
	}
	artifacts, err := genericList(listed.(map[string]interface{})["artifacts"])
	if err != nil {
		return nil, stepError(bb_ability_task.MethodTaskArtifacts, err)
	}
	out["artifacts"] = artifacts
	steps = append(steps, done(bb_ability_task.MethodTaskArtifacts))
	if top := topStructure(artifacts); top != "" {
		file, readErr := bb_ability_task.TaskArtifact(ctx, map[string]interface{}{"task_id": taskID, "path": top})
		if readErr != nil {
			return nil, stepError(bb_ability_task.MethodTaskArtifact, readErr)
		}
		out["top_structure"] = file
		steps = append(steps, map[string]interface{}{"method": bb_ability_task.MethodTaskArtifact, "ok": true, "path": top})
	}
	out["steps"] = steps
	return out, nil
}

func genericList(value interface{}) ([]interface{}, error) {
	body, err := json.Marshal(value)
	if err != nil {
		return nil, err
	}
	var list []interface{}
	return list, json.Unmarshal(body, &list)
}

// topStructure 选首选结构：PXDesign 通过过滤的 rank_1 → 设计 rank_1 → Protenix sample_0 → 第一个 CIF。
func topStructure(artifacts []interface{}) string {
	var cifs []string
	for _, item := range artifacts {
		entry, _ := item.(map[string]interface{})
		if rel, _ := entry["path"].(string); strings.HasSuffix(rel, ".cif") {
			cifs = append(cifs, rel)
		}
	}
	rules := []func(string) bool{
		func(rel string) bool { return strings.Contains(rel, "/passing-") && path.Base(rel) == "rank_1.cif" },
		func(rel string) bool {
			return strings.Contains(rel, "/orig_designed/") && path.Base(rel) == "rank_1.cif"
		},
		func(rel string) bool { return strings.HasSuffix(rel, "_sample_0.cif") },
		func(string) bool { return true },
	}
	for _, match := range rules {
		for _, rel := range cifs {
			if match(rel) {
				return rel
			}
		}
	}
	return ""
}
