package bb_ability_file_test

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/0xdevelop/bioBox/bb_ability"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_user"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	authModel "github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_model"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_register"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_session"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_executer"
	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_storage"
	"github.com/0xdevelop/bioBox/bb_storage/bb_storage_config"
	"gorm.io/gorm"
)

const testPassword = "correct-horse-battery-staple"

var sendInterval = 60

const tinyPDB = "HEADER    TEST\nATOM      1  N   ALA A   1      11.104   6.134  -6.504  1.00  0.00           N\nEND\n"

func setup(t *testing.T) (*gorm.DB, string) {
	t.Helper()
	previousConfig := bb_config.GlobalConfig
	previousAuth := bb_api_auth_config.CurrentCfgAuth
	enabled := true
	bb_config.GlobalConfig = &bb_config.FileConfig{StorageCfg: bb_storage_config.Default(filepath.Join(t.TempDir(), "file.db"))}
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
	root := t.TempDir()
	restoreRoot := bb_ability_file.SetRootDirForTest(root)
	t.Cleanup(func() {
		restoreRoot()
		_ = bb_storage.CloseStorage()
		bb_config.GlobalConfig = previousConfig
		bb_api_auth_config.CurrentCfgAuth = previousAuth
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
	return db, root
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
	if _, err := bb_api_auth_register.AuthRegister(context.Background(), map[string]interface{}{
		"user_name": name, "email": email, "password": testPassword, "verify_code": code,
	}); err != nil {
		t.Fatalf("register %s: %v", name, err)
	}
	result, err := bb_api_auth_session.AuthLoginEmail(context.Background(), map[string]interface{}{
		"login_method": "password", "email": email, "password": testPassword,
	})
	if err != nil {
		t.Fatalf("login %s: %v", email, err)
	}
	return result.(map[string]interface{})["jwt_token"].(string)
}

// call 走与线上相同的 APIExecuter 入口，返回 (isError, 解析后的 content 文本)。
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

func b64(text string) string { return base64.StdEncoding.EncodeToString([]byte(text)) }

func TestUploadGetListDeleteIsolatedPerUser(t *testing.T) {
	db, root := setup(t)
	alice := login(t, db, "alice", "alice@example.com", "111111")
	bob := login(t, db, "bob", "bob@example.com", "222222")

	isErr, up := call(t, alice, "file.upload", map[string]interface{}{"name": "tri.pdb", "content": b64(tinyPDB)})
	if isErr {
		t.Fatalf("upload: %v", up)
	}
	fileID := up["file_id"].(string)
	if up["ref"] != "bbfile:"+fileID || up["format"] != "pdb" || int(up["size"].(float64)) != len(tinyPDB) {
		t.Fatalf("upload view: %v", up)
	}
	var stored []string
	_ = filepath.Walk(filepath.Join(root, "data", "files"), func(path string, info os.FileInfo, err error) error {
		if err == nil && info.Mode().IsRegular() {
			stored = append(stored, path)
		}
		return nil
	})
	if len(stored) != 1 || !strings.Contains(stored[0], fileID) {
		t.Fatalf("stored files under binary-relative data/files: %v", stored)
	}

	if isErr, got := call(t, alice, "file.get", map[string]interface{}{"file_id": fileID}); isErr || got["file_id"] != fileID {
		t.Fatalf("owner get: %v", got)
	}
	if isErr, got := call(t, bob, "file.get", map[string]interface{}{"file_id": fileID}); !isErr || got["error_code"].(float64) != 10003 || got["error_msg"] != "file not found" {
		t.Fatalf("other user must not see file: %v", got)
	}
	if isErr, got := call(t, bob, "file.delete", map[string]interface{}{"file_id": fileID}); !isErr || got["error_msg"] != "file not found" {
		t.Fatalf("other user must not delete file: %v", got)
	}
	if _, got := call(t, bob, "file.list", map[string]interface{}{}); len(got["files"].([]interface{})) != 0 {
		t.Fatalf("bob list: %v", got)
	}
	if _, got := call(t, alice, "file.list", map[string]interface{}{}); len(got["files"].([]interface{})) != 1 {
		t.Fatalf("alice list: %v", got)
	}
	if isErr, got := call(t, alice, "file.delete", map[string]interface{}{"file_id": fileID}); isErr || got["deleted"] != true {
		t.Fatalf("delete: %v", got)
	}
	if _, err := os.Stat(stored[0]); !os.IsNotExist(err) {
		t.Fatalf("file body should be removed: %v", err)
	}
}

func TestUploadRejectsBadInput(t *testing.T) {
	db, _ := setup(t)
	alice := login(t, db, "alice", "alice@example.com", "111111")
	line := "ATOM      1  N   ALA A   1      11.104   6.134  -6.504  1.00  0.00           N\n"
	big := strings.Repeat(line, (3<<20)/len(line)+1)
	cases := []struct {
		name, content, want string
	}{
		{"x.json", b64(`{"a":1}`), `file format "json" is not accepted`},
		{"x.pdb", b64(`{"sequences":[]}`), "file content does not look like pdb"},
		{"x.pdb", "!!!not-base64", "content is not valid base64"},
		{"x.pdb", b64(big), "file exceeds 3141632 bytes"},
		{"../../etc/x.pdb", b64(tinyPDB), ""},
	}
	for _, c := range cases {
		isErr, got := call(t, alice, "file.upload", map[string]interface{}{"name": c.name, "content": c.content})
		if c.want == "" {
			if isErr || got["name"] != "x.pdb" {
				t.Fatalf("path components must be stripped from name: %v", got)
			}
			continue
		}
		if !isErr || got["error_code"].(float64) != 10003 || !strings.Contains(got["error_msg"].(string), c.want) {
			t.Fatalf("%s: want %q, got %v", c.name, c.want, got)
		}
	}
	if isErr, got := call(t, alice, "file.upload", map[string]interface{}{"name": "x.pdb"}); !isErr || got["error_code"].(float64) != 10003 {
		t.Fatalf("missing content: %v", got)
	}
}
