package bb_ability_flow_test

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/0xdevelop/bioBox/bb_ability"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_task/bb_ability_task_model"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_user"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	authModel "github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_model"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_register"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_session"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_executer"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_supported_methods"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_storage"
	"github.com/0xdevelop/bioBox/bb_storage/bb_storage_config"
	"gorm.io/gorm"
)

const tinyPDB = "HEADER    TEST\nATOM      1  N   ALA A   1      11.104   6.134  -6.504  1.00  0.00           N\nEND\n"

var sendInterval = 60

// 上传文件落在测试二进制所在目录 data/files（go test 的临时构建目录）。
func flowResourceFixture(t *testing.T) *bb_config.CLIBinaryConfig {
	t.Helper()
	dir := t.TempDir()
	path := filepath.Join(dir, "private-fixture.dat")
	binary := filepath.Join(dir, "fixture-command")
	body := []byte("test fixture")
	if err := os.WriteFile(path, body, 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(binary, []byte("#!/bin/sh\nexit 1\n"), 0700); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(body)
	return &bb_config.CLIBinaryConfig{Binary: binary, Resources: &bb_resource.Config{
		Enabled: true, Files: []bb_resource.File{{Path: path, SHA256: hex.EncodeToString(sum[:]), Size: int64(len(body))}},
	}}
}

func setup(t *testing.T) *gorm.DB {
	t.Helper()
	previousConfig, previousAuth := bb_config.GlobalConfig, bb_api_auth_config.CurrentCfgAuth
	enabled := true
	bb_config.GlobalConfig = &bb_config.FileConfig{
		StorageCfg: bb_storage_config.Default(filepath.Join(t.TempDir(), "flow.db")),
		CliCfg:     &bb_config.CLIConfig{Protenix: flowResourceFixture(t), PXDesign: flowResourceFixture(t)},
	}
	bb_api_auth_config.CurrentCfgAuth = &bb_api_auth_config.AuthConfig{
		Enabled: &enabled,
		Verification: &bb_api_auth_config.VerificationConfig{
			CodeTTLSeconds: 600, MaxAttempts: 5, HourlySendLimit: 5, CodeHashSecret: "test-only-code-hash-secret-32bytes",
			SendIntervalSeconds: &sendInterval,
		},
		Session: &bb_api_auth_config.SessionConfig{
			JWTSigningSecret: "test-only-signing-secret-at-least-32-bytes",
			Issuer:           "template-test", Audience: "template-test-client",
			AccessTokenTTLSeconds: 60, RefreshTokenTTLSeconds: 120,
		},
	}
	t.Cleanup(func() {
		_ = bb_storage.CloseStorage()
		bb_config.GlobalConfig, bb_api_auth_config.CurrentCfgAuth = previousConfig, previousAuth
	})
	if err := bb_storage.OpenStorage(); err != nil {
		t.Fatal(err)
	}
	if err := bb_storage.GormAutoMigrate(); err != nil {
		t.Fatal(err)
	}
	if err := bb_ability_user.InitializeRoles(context.Background()); err != nil {
		t.Fatal(err)
	}
	bb_ability.LoadAbilityAPIMethods()
	db, err := bb_storage.GormDB(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	return db
}

func login(t *testing.T, db *gorm.DB, name, email, code string) string {
	t.Helper()
	now := time.Now().UTC()
	hash := bb_api_auth_common.VerificationCodeHash(bb_api_auth_config.CurrentCfgAuth.Verification.CodeHashSecret, email, code)
	if err := db.Create(&authModel.AuthVerifyCode{
		Recipient: email, CodeHash: hash, AttemptsRemaining: 5,
		ExpiresAt: now.Add(10 * time.Minute), ResendAvailableAt: now,
		SendWindowStartedAt: now, SendCount: 1, SentAt: &now,
	}).Error; err != nil {
		t.Fatal(err)
	}
	password := "correct-horse-battery-staple"
	if _, err := bb_api_auth_register.AuthRegister(context.Background(), map[string]interface{}{
		"user_name": name, "email": email, "password": password, "verify_code": code,
	}); err != nil {
		t.Fatalf("register %s: %v", name, err)
	}
	result, err := bb_api_auth_session.AuthLoginEmail(context.Background(), map[string]interface{}{
		"login_method": "password", "email": email, "password": password,
	})
	if err != nil {
		t.Fatalf("login %s: %v", email, err)
	}
	return result.(map[string]interface{})["jwt_token"].(string)
}

func call(t *testing.T, token, method string, args map[string]interface{}) (bool, map[string]interface{}) {
	t.Helper()
	ctx := bb_api_auth_session.WithBearerToken(context.Background(), "Bearer "+token)
	result, err := bb_api_executer.APIExecuter(ctx, "tools/call", map[string]interface{}{"name": method, "arguments": args}, "")
	if err != nil {
		t.Fatalf("%s protocol error: %v", method, err)
	}
	raw, _ := json.Marshal(result)
	var envelope struct {
		IsError bool `json:"isError"`
		Content []struct {
			Text string `json:"text"`
		} `json:"content"`
	}
	if err = json.Unmarshal(raw, &envelope); err != nil || len(envelope.Content) == 0 {
		t.Fatalf("%s result: %s", method, raw)
	}
	value := map[string]interface{}{}
	if err = json.Unmarshal([]byte(envelope.Content[0].Text), &value); err != nil {
		t.Fatalf("%s text: %s", method, envelope.Content[0].Text)
	}
	return envelope.IsError, value
}

func payload(t *testing.T, db *gorm.DB, taskID string) (string, string) {
	t.Helper()
	task := &bb_ability_task_model.AsyncTask{}
	if err := db.Where("task_id = ?", taskID).Take(task).Error; err != nil {
		t.Fatal(err)
	}
	return task.Method, task.InputPayload
}

func deca() map[string]interface{} {
	return map[string]interface{}{"input_data": map[string]interface{}{"name": "deca", "sequences": []interface{}{
		map[string]interface{}{"proteinChain": map[string]interface{}{"sequence": "AAAAAAAAAA", "count": 1}},
	}}, "seeds": "101", "sample": 1, "use_msa": false}
}

func design(ref string) map[string]interface{} {
	return map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 60, "target": map[string]interface{}{
		"file": ref, "chains": map[string]interface{}{"A": "all"},
	}}, "preset": "preview", "use_msa": false}
}

func TestFlowResourceAvailabilityBeforeAcceptance(t *testing.T) {
	db := setup(t)
	admin := login(t, db, "first", "first@example.com", "111111")
	member := login(t, db, "member", "member@example.com", "222222")
	if fail, got := call(t, "", "resource.availability", map[string]interface{}{}); !fail || got["error_code"] != float64(10004) {
		t.Fatalf("anonymous availability: %v", got)
	}
	if fail, got := call(t, member, "resource.status", map[string]interface{}{"set": "protenix.v1"}); !fail || got["error_code"] != float64(10004) {
		t.Fatalf("member read admin details: %v", got)
	}
	cfg := bb_config.GlobalConfig.CliCfg
	file := cfg.Protenix.Resources.Files[0]
	check := func(ready bool, want string) {
		t.Helper()
		fail, got := call(t, member, "resource.availability", map[string]interface{}{})
		raw, _ := json.Marshal(got)
		for _, secret := range []string{filepath.Dir(file.Path), filepath.Base(file.Path), file.SHA256, "confirmation_token", "detail", "updated_at", "guidance", "missing_sources"} {
			if strings.Contains(string(raw), secret) {
				t.Fatal("member response exposed private status")
			}
		}
		if fail {
			t.Fatalf("availability: %v", got)
		}
		sets := got["sets"].([]interface{})
		first := sets[0].(map[string]interface{})
		if first["available"] != ready || first["resource_state"] != want || sets[1].(map[string]interface{})["available"] != true {
			t.Fatalf("unexpected independent availability: %v", sets)
		}
		if want == "download_disabled" && (first["missing_count"] != "1" || first["missing_source_count"] != "1" ||
			!strings.Contains(first["message"].(string), "整组无法下载")) {
			t.Fatalf("missing count: %v", first)
		}
		if want == "invalid" && (first["missing_count"] != nil || first["missing_source_count"] != nil) {
			t.Fatal("invalid file should stop counting")
		}
	}
	check(true, "ready")
	if err := os.Rename(file.Path, file.Path+".part"); err != nil {
		t.Fatal(err)
	}
	check(false, "download_disabled")
	if fail, status := call(t, admin, "resource.status", map[string]interface{}{"set": "protenix.v1"}); fail ||
		status["can_prepare"] != false || !strings.Contains(status["guidance"].(string), "重启对应的用户服务") {
		t.Fatal("administrator did not receive the blocked set guidance")
	}
	if fail, _ := call(t, member, "protenix.input.validate", deca()); fail {
		t.Fatal("input validation depends on resources")
	}
	_, up := call(t, member, "file.upload", map[string]interface{}{"name": "t.pdb", "content": base64.StdEncoding.EncodeToString([]byte(tinyPDB))})
	px := design(up["ref"].(string))
	cfg.PXDesign.Binary += ".missing"
	for name, args := range map[string]map[string]interface{}{
		"protenix": deca(), "flow.protenix.predict": deca(), "pxdesign": px, "flow.pxdesign.design": px,
	} {
		fail, got := call(t, member, name, args)
		if !fail || got["error_code"] != float64(10002) || !strings.Contains(got["error_msg"].(string), "暂不可") || strings.Contains(got["error_msg"].(string), "/") {
			t.Fatalf("%s: %v", name, got)
		}
	}
	cfg.PXDesign.Binary = strings.TrimSuffix(cfg.PXDesign.Binary, ".missing")
	if err := os.WriteFile(file.Path, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	check(false, "invalid")
	if err := os.Rename(file.Path+".part", file.Path); err != nil {
		t.Fatal(err)
	}
	check(true, "ready")
	v2 := deca()
	v2["version"] = "v2"
	if fail, got := call(t, member, "protenix", v2); !fail || got["error_code"] != float64(10002) {
		t.Fatalf("unconfigured version fell back: %v", got)
	}
	var count int64
	if err := db.Model(&bb_ability_task_model.AsyncTask{}).Count(&count).Error; err != nil || count != 0 {
		t.Fatalf("refused requests created tasks: %d, %v", count, err)
	}
	if fail, got := call(t, member, "flow.protenix.predict", deca()); fail || got["run_status"] != "queued" {
		t.Fatalf("availability did not recover: %v", got)
	}
}

// 组合与手动逐个调用基础方法时，相同输入落库的任务 method 与 input_payload 一致。
func TestCompositeMatchesManualSteps(t *testing.T) {
	db := setup(t)
	alice := login(t, db, "alice", "alice@example.com", "111111")
	_, up := call(t, alice, "file.upload", map[string]interface{}{"name": "t.pdb", "content": base64.StdEncoding.EncodeToString([]byte(tinyPDB))})
	ref := up["ref"].(string)

	isErr, flow := call(t, alice, "flow.protenix.predict", deca())
	if isErr || flow["run_status"] != "queued" || len(flow["steps"].([]interface{})) != 2 {
		t.Fatalf("flow.protenix.predict: %v", flow)
	}
	if isErr, got := call(t, alice, "protenix.input.validate", deca()); isErr || got["valid"] != true {
		t.Fatalf("manual validate: %v", got)
	}
	_, manual := call(t, alice, "protenix", deca())
	m1, p1 := payload(t, db, flow["task_id"].(string))
	m2, p2 := payload(t, db, manual["task_id"].(string))
	if m1 != "protenix" || m1 != m2 || p1 != p2 {
		t.Fatalf("protenix payload differs:\n%s %s\n%s %s", m1, p1, m2, p2)
	}

	isErr, flow = call(t, alice, "flow.pxdesign.design", design(ref))
	if isErr || flow["target"].(map[string]interface{})["file_id"] != up["file_id"] {
		t.Fatalf("flow.pxdesign.design: %v", flow)
	}
	_, manual = call(t, alice, "pxdesign", design(ref))
	m1, p1 = payload(t, db, flow["task_id"].(string))
	m2, p2 = payload(t, db, manual["task_id"].(string))
	if m1 != "pxdesign" || m1 != m2 || p1 != p2 {
		t.Fatalf("pxdesign payload differs:\n%s %s\n%s %s", m1, p1, m2, p2)
	}

	// 未完成的任务：flow.task.result 只返回 task 与 task.get 一步，不算错误。
	isErr, result := call(t, alice, "flow.task.result", map[string]interface{}{"task_id": flow["task_id"]})
	if isErr || result["task"].(map[string]interface{})["run_status"] != "queued" || len(result["steps"].([]interface{})) != 1 || result["artifacts"] != nil {
		t.Fatalf("flow.task.result queued: %v", result)
	}
}

// 每个组合步骤的失败消息以出错的基础方法名开头，错误码与该步原值一致；失败不入队。
func TestCompositeFailurePrefixes(t *testing.T) {
	db := setup(t)
	alice := login(t, db, "alice", "alice@example.com", "111111")
	bob := login(t, db, "bob", "bob@example.com", "222222")
	_, own := call(t, alice, "file.upload", map[string]interface{}{"name": "t.pdb", "content": base64.StdEncoding.EncodeToString([]byte(tinyPDB))})
	_, sdf := call(t, alice, "file.upload", map[string]interface{}{"name": "l.sdf", "content": base64.StdEncoding.EncodeToString([]byte("l\n\n\n  0  0  0  0  0  0            999 V2000\nM  END\n$$$$\n"))})
	bad := deca()
	bad["input_data"].(map[string]interface{})["sequences"].([]interface{})[0].(map[string]interface{})["proteinChain"].(map[string]interface{})["sequence"] = "AAAAAABAA"
	cases := []struct {
		token, method string
		args          map[string]interface{}
		code          float64
		want          string
	}{
		{alice, "flow.protenix.predict", bad, 10003, "protenix.input.validate: input_data[0].sequences[0].proteinChain.sequence: invalid residue 'B' at 7"},
		{alice, "flow.protenix.predict", map[string]interface{}{}, 10003, "protenix.input.validate: input_data is required"},
		{alice, "flow.pxdesign.design", map[string]interface{}{"input_data": map[string]interface{}{"binder_length": 60}}, 10003, "file.get: file_id is required"},
		{bob, "flow.pxdesign.design", design(own["ref"].(string)), 10003, "file.get: file not found"},
		{alice, "flow.pxdesign.design", design(sdf["ref"].(string)), 10003, "pxdesign.input.validate: input_data.target.file: " + sdf["ref"].(string) + ": format sdf is not allowed here"},
		{alice, "flow.task.result", map[string]interface{}{"task_id": "not-a-uuid-not-a-uuid-not-a-uuid-xxx"}, 10003, "task.get: invalid arguments"},
	}
	for _, c := range cases {
		isErr, got := call(t, c.token, c.method, c.args)
		if !isErr || got["error_code"].(float64) != c.code || !strings.HasPrefix(got["error_msg"].(string), c.want) {
			t.Errorf("%s: want %v %q, got %v", c.method, c.code, c.want, got)
		}
	}
	var count int64
	db.Model(&bb_ability_task_model.AsyncTask{}).Count(&count)
	if count != 0 {
		t.Fatalf("failed composites must not enqueue, got %d tasks", count)
	}
	if isErr, got := call(t, "", "flow.protenix.predict", deca()); !isErr || got["error_code"].(float64) != 10004 {
		t.Fatalf("gate: %v", got)
	}
}

// 组合标识写进方法描述：api_methods.md 与 MCP 工具描述可见；步骤必须是已注册方法。
func TestCompositeRegistry(t *testing.T) {
	setup(t)
	method, ok := bb_api_supported_methods.Method("flow.pxdesign.design")
	if !ok || strings.Join(method.Composite, ",") != "file.get,pxdesign.input.validate,pxdesign" ||
		!strings.HasPrefix(method.Description, "【组合接口】内部步骤：file.get → pxdesign.input.validate → pxdesign。") {
		t.Fatalf("composite registry: %+v", method)
	}
	defer func() {
		if recover() == nil {
			t.Fatal("unregistered composite step must panic")
		}
	}()
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name: "flow.bogus", Composite: []string{"no.such.method"}, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}),
		Execute: func(context.Context, interface{}) (interface{}, error) { return nil, nil },
	})
}
