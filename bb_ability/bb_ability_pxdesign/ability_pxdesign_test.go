package bb_ability_pxdesign_test

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/0xdevelop/bioBox/bb_ability"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_pxdesign"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_user"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	authModel "github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_model"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_register"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_session"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_storage"
	"github.com/0xdevelop/bioBox/bb_storage/bb_storage_config"
)

const tinyPDB = "HEADER    TEST\nATOM      1  N   ALA A   1      11.104   6.134  -6.504  1.00  0.00           N\nEND\n"

var sendInterval = 60

// setup 打开临时 SQLite、登录一个用户并上传 target，返回已过门禁的 context 与 bbfile 引用。
// 上传文件落在测试二进制所在目录 data/files（go test 的临时构建目录）。
func setup(t *testing.T, cli *bb_config.CLIConfig) (context.Context, string) {
	t.Helper()
	previousConfig, previousAuth := bb_config.GlobalConfig, bb_api_auth_config.CurrentCfgAuth
	enabled := true
	bb_config.GlobalConfig = &bb_config.FileConfig{CliCfg: cli, StorageCfg: bb_storage_config.Default(filepath.Join(t.TempDir(), "px.db"))}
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
	email, password, code := "alice@example.com", "correct-horse-battery-staple", "111111"
	now := time.Now().UTC()
	hash := bb_api_auth_common.VerificationCodeHash(bb_api_auth_config.CurrentCfgAuth.Verification.CodeHashSecret, email, code)
	if err = db.Create(&authModel.AuthVerifyCode{
		Recipient: email, CodeHash: hash, AttemptsRemaining: 5,
		ExpiresAt: now.Add(10 * time.Minute), ResendAvailableAt: now,
		SendWindowStartedAt: now, SendCount: 1, SentAt: &now,
	}).Error; err != nil {
		t.Fatal(err)
	}
	if _, err = bb_api_auth_register.AuthRegister(context.Background(), map[string]interface{}{
		"user_name": "alice", "email": email, "password": password, "verify_code": code,
	}); err != nil {
		t.Fatal(err)
	}
	login, err := bb_api_auth_session.AuthLoginEmail(context.Background(), map[string]interface{}{"login_method": "password", "email": email, "password": password})
	if err != nil {
		t.Fatal(err)
	}
	ctx, err := bb_api_auth_session.AuthenticateRequest(
		bb_api_auth_session.WithBearerToken(context.Background(), "Bearer "+login.(map[string]interface{})["jwt_token"].(string)), map[string]interface{}{})
	if err != nil {
		t.Fatal(err)
	}
	uploaded, err := bb_ability_file.Upload(ctx, map[string]interface{}{"name": "target.pdb", "content": base64.StdEncoding.EncodeToString([]byte(tinyPDB))})
	if err != nil {
		t.Fatal(err)
	}
	return ctx, uploaded.(map[string]interface{})["ref"].(string)
}

func dummyCLI(t *testing.T, env map[string]string) *bb_config.CLIConfig {
	t.Helper()
	script, err := filepath.Abs(filepath.Join("testdata", "dummy-run.sh"))
	if err != nil {
		t.Fatal(err)
	}
	if err = os.Chmod(script, 0o755); err != nil {
		t.Fatal(err)
	}
	ready := filepath.Join(t.TempDir(), "ready")
	body := []byte("fake-cli-resource")
	if err = os.WriteFile(ready, body, 0o600); err != nil {
		t.Fatal(err)
	}
	sum := sha256.Sum256(body)
	// 假 CLI 只消费这份已核验夹具，不代表真实模型清单。
	resources := &bb_resource.Config{Enabled: true, Files: []bb_resource.File{{Path: ready, SHA256: hex.EncodeToString(sum[:]), Size: int64(len(body))}}}
	return &bb_config.CLIConfig{
		WorkRoot: filepath.Join(t.TempDir(), "jobs"), CancelGraceSeconds: 1,
		PXDesign: &bb_config.CLIBinaryConfig{Resources: resources, Binary: script, ExtraEnv: env},
	}
}

func design(ref string) map[string]interface{} {
	return map[string]interface{}{"input_data": map[string]interface{}{"task_name": "t", "binder_length": 60, "target": map[string]interface{}{
		"file": ref, "chains": map[string]interface{}{"A": map[string]interface{}{"crop": []interface{}{"1-1"}, "hotspots": []interface{}{1}}},
	}}, "preset": "preview"}
}

// Worker 路径：target 拷入作业目录，按上游面向用户格式写 input/input.yaml，并作为 --input 传给 CLI。
func TestExecuteStagesUserYAMLAndTarget(t *testing.T) {
	argvFile := filepath.Join(t.TempDir(), "argv.txt")
	ctx, ref := setup(t, dummyCLI(t, map[string]string{"DUMMY_WRITE_CIF": "1", "DUMMY_ARGV_FILE": argvFile}))
	value, err := bb_ability_pxdesign.Execute(ctx, design(ref))
	if err != nil {
		t.Fatalf("execute: %v", err)
	}
	payload := value.(map[string]interface{})
	if payload["exit_code"] != 0 || payload["cif_count"] != 1 {
		t.Fatalf("payload: %v", payload)
	}
	jobDir := payload["job_dir"].(string)
	staged := filepath.Join(jobDir, "input", "input.yaml")
	body, err := os.ReadFile(staged)
	target := filepath.Join(jobDir, "input", "files", strings.TrimPrefix(ref, "bbfile:")+".pdb")
	if err != nil || !strings.Contains(string(body), "binder_length: 60") || !strings.Contains(string(body), "file: "+target) || strings.Contains(string(body), "bbfile:") {
		t.Fatalf("input.yaml: %s %v", body, err)
	}
	if copied, readErr := os.ReadFile(target); readErr != nil || string(copied) != tinyPDB {
		t.Fatalf("target copy: %v", readErr)
	}
	argv, err := os.ReadFile(argvFile)
	if err != nil || !strings.Contains(string(argv), "pipeline --input "+staged) || !strings.Contains(string(argv), "--use_msa false --preset preview") {
		t.Fatalf("argv: %s %v", argv, err)
	}
}

func TestExecuteRejectsLegacyInputAndUnconfigured(t *testing.T) {
	ctx, ref := setup(t, bb_config.DefaultCLIConfig())
	for _, args := range []map[string]interface{}{
		{"input": "in.yaml"},
		{"input_data": design(ref)["input_data"], "attachments": []interface{}{}},
		{"dump_dir": "out"},
	} {
		if _, err := bb_ability_pxdesign.Execute(ctx, args); err == nil {
			t.Fatalf("%v must be rejected", args)
		} else if coded, ok := bb_api_error_code.As(err); !ok || coded.Code != bb_api_error_code.InvalidArguments {
			t.Fatalf("%v: %v", args, err)
		}
	}
	if _, err := bb_ability_pxdesign.Execute(ctx, design(ref)); err == nil || !strings.Contains(err.Error(), "CLI binary is not configured") {
		t.Fatalf("valid args without binary must return not-configured error: %v", err)
	}
}

func TestExecuteCancelStopsDummyProcess(t *testing.T) {
	ctx, ref := setup(t, dummyCLI(t, map[string]string{"DUMMY_SLEEP": "1"}))
	ctx, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	defer cancel()
	value, err := bb_ability_pxdesign.Execute(ctx, design(ref))
	if err == nil || !strings.Contains(err.Error(), "cancelled") {
		t.Fatalf("expected cancel, err=%v value=%v", err, value)
	}
}
