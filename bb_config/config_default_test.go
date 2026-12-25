package bb_config

import (
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	"github.com/0xdevelop/xjbBox"
	"github.com/goccy/go-yaml"
)

func TestGenerateDefaultConfigUsesLocalPortsAndRelativeRuntimes(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", xjbBox.RunModeRelease)
	t.Cleanup(func() { CurrentApp = nil })
	cfg := generateDefaultConfig()
	if cfg.ApiCfg == nil || cfg.ApiCfg.APICfgJsonRPC == nil {
		t.Fatal("missing jsonrpc")
	}
	if cfg.ApiCfg.APICfgJsonRPC.Port != apiPortDefault {
		t.Fatalf("jsonrpc port %d", cfg.ApiCfg.APICfgJsonRPC.Port)
	}
	if cfg.ApiCfg.APICfgMCP.Port != apiPortDefault+1 || cfg.TestUICfg.Port != apiPortDefault+2 || cfg.ApiCfg.APICfgWebSocket.Port != apiPortDefault+3 || cfg.ApiCfg.APICfgGRPC.Port != apiPortDefault+4 || cfg.FrontendCfg.Port != apiPortDefault+5 {
		t.Fatalf("port sequence starting at %d was not preserved", apiPortDefault)
	}
	if cfg.ApiCfg.APICfgJsonRPC.BindAddress != "127.0.0.1" {
		t.Fatalf("default bind %s", cfg.ApiCfg.APICfgJsonRPC.BindAddress)
	}
	if cfg.CliCfg.Protenix.Binary != "./runtime/protenix/bin/protenix-run" {
		t.Fatalf("protenix binary %s", cfg.CliCfg.Protenix.Binary)
	}
	if cfg.CliCfg.PXDesign.Binary != "./runtime/pxdesign/bin/pxdesign-run" {
		t.Fatalf("pxdesign binary %s", cfg.CliCfg.PXDesign.Binary)
	}
	if strings.Contains(cfg.CliCfg.Protenix.Binary, "/bioBox/") {
		t.Fatal("generated config must not hardcode /bioBox")
	}
	if cfg.CliCfg.Protenix.Resources == nil || !cfg.CliCfg.Protenix.Resources.Enabled || cfg.CliCfg.Protenix.Resources.Download.DownloadEnabled {
		t.Fatal("generated protenix resources must be enabled with download disabled")
	}
	if len(cfg.CliCfg.Protenix.Resources.Files) == 0 {
		t.Fatal("generated protenix resource list is empty")
	}
	if cfg.CliCfg.PXDesign.Resources == nil || !cfg.CliCfg.PXDesign.Resources.Enabled || cfg.CliCfg.PXDesign.Resources.Download.DownloadEnabled {
		t.Fatal("generated pxdesign resources must be enabled with download disabled")
	}
	if len(cfg.CliCfg.PXDesign.Resources.Files) == 0 {
		t.Fatal("generated pxdesign resource list is empty")
	}
	if cfg.UpdateCfg == nil || cfg.UpdateCfg.Auto || cfg.UpdateCfg.UpdateType != "github-release" || cfg.UpdateCfg.UpstreamURL != OnlineUpdateUpstreamURL {
		t.Fatalf("default update section: %+v", cfg.UpdateCfg)
	}
	assertGeneratedAuthSecrets(t, cfg)
	other := generateDefaultConfig()
	if other.AuthCfg.Session.JWTSigningSecret == cfg.AuthCfg.Session.JWTSigningSecret {
		t.Fatal("generated jwt_signing_secret must be unique per install, not hardcoded")
	}
	if other.AuthCfg.Verification.CodeHashSecret == cfg.AuthCfg.Verification.CodeHashSecret {
		t.Fatal("generated code_hash_secret must be unique per install, not hardcoded")
	}
}

func TestDefaultCLIConfigStaysResourceEmpty(t *testing.T) {
	cfg := DefaultCLIConfig()
	if cfg.Protenix.Resources != nil || cfg.PXDesign.Resources != nil {
		t.Fatal("DefaultCLIConfig must stay resource-empty")
	}
	if cfg.Protenix.Binary != "" || cfg.PXDesign.Binary != "" {
		t.Fatal("DefaultCLIConfig must keep empty binaries")
	}
}

func TestEnsureConfigFileCreatesDefaultWhenMissing(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", xjbBox.RunModeRelease)
	t.Cleanup(func() { CurrentApp = nil })
	dir := t.TempDir()
	path := filepath.Join(dir, "conf", "config.yaml")
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(raw), "17168") {
		t.Fatalf("generated config missing default jsonrpc port:\n%s", raw)
	}
	if !strings.Contains(string(raw), "./runtime/protenix/bin/protenix-run") {
		t.Fatalf("generated config missing relative protenix binary:\n%s", raw)
	}
	if !strings.Contains(string(raw), "auto: false") || !strings.Contains(string(raw), "github-release") || !strings.Contains(string(raw), "bioBox_linux_{arch}_release_{version}.zip") {
		t.Fatalf("generated config missing update section:\n%s", raw)
	}
}

func TestBBConfigResourceFirstStartUsesServiceTestUIDefault(t *testing.T) {
	app, cfg := CurrentApp, GlobalConfig
	t.Cleanup(func() { CurrentApp, GlobalConfig = app, cfg })
	CurrentApp = nil
	path := filepath.Join(t.TempDir(), "conf", "config.yaml")
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	GlobalConfig = &FileConfig{}
	if err := yaml.Unmarshal(raw, GlobalConfig); err != nil {
		t.Fatal(err)
	}
	if ui := GlobalConfig.TestUICfg; ui == nil || ui.Port != apiPortDefault+2 || ui.BindAddress != "127.0.0.1" {
		t.Fatal("missing test UI listener configuration")
	}
	for _, mode := range []xjbBox.RunMode{xjbBox.RunModeRelease, xjbBox.RunModeTest, xjbBox.RunModeDebug} {
		CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", mode)
		if TestUIEnabled() != (mode != xjbBox.RunModeRelease) {
			t.Fatalf("resource command overrode test UI default for %s", mode)
		}
	}
}

func TestEnsureConfigFileLeavesExistingConfig(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "conf", "config.yaml")
	if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
		t.Fatal(err)
	}
	const sentinel = "keep-config-sentinel: true\n"
	if err := os.WriteFile(path, []byte(sentinel), 0644); err != nil {
		t.Fatal(err)
	}
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if string(raw) != sentinel {
		t.Fatalf("existing config was rewritten: %q", raw)
	}
}

func TestEnsureConfigFileRewritesEmptyFile(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", xjbBox.RunModeRelease)
	t.Cleanup(func() { CurrentApp = nil })
	dir := t.TempDir()
	path := filepath.Join(dir, "config.yaml")
	if err := os.WriteFile(path, []byte{}, 0644); err != nil {
		t.Fatal(err)
	}
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if len(raw) == 0 || !strings.Contains(string(raw), "17168") {
		t.Fatalf("empty config was not replaced: %q", raw)
	}
}

func TestEnsureConfigFileRoundTripLoad(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", xjbBox.RunModeRelease)
	t.Cleanup(func() { CurrentApp = nil })
	path := filepath.Join(t.TempDir(), "conf", "config.yaml")
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(raw), "admin_users #") && !strings.Contains(string(raw), "admin_users:") {
		t.Fatalf("generated yaml lost the admin_users colon:\n%s", raw)
	}
	if err := LoadConfig(path); err != nil {
		t.Fatalf("generated default config must be loadable: %v", err)
	}
	if GlobalConfig == nil || GlobalConfig.ApiCfg == nil || GlobalConfig.ApiCfg.APICfgJsonRPC == nil {
		t.Fatal("loaded config missing api")
	}
	if GlobalConfig.ApiCfg.APICfgJsonRPC.Port != apiPortDefault {
		t.Fatalf("loaded jsonrpc port %d", GlobalConfig.ApiCfg.APICfgJsonRPC.Port)
	}
	if !strings.HasSuffix(GlobalConfig.CliCfg.Protenix.Binary, "/runtime/protenix/bin/protenix-run") && GlobalConfig.CliCfg.Protenix.Binary != "./runtime/protenix/bin/protenix-run" {
		t.Fatalf("loaded protenix binary %s", GlobalConfig.CliCfg.Protenix.Binary)
	}
	if !reflect.DeepEqual(GlobalConfig.CliCfg.Protenix.Resources, defaultProtenixResources()) {
		t.Fatal("generated protenix resource manifest or download options changed on reload")
	}
	if !reflect.DeepEqual(GlobalConfig.CliCfg.PXDesign.Resources, defaultPXDesignResources()) {
		t.Fatal("generated pxdesign resource manifest or download options changed on reload")
	}
	t.Cleanup(func() { bb_api_auth_config.CurrentCfgAuth = nil })
	assertGeneratedAuthSecrets(t, GlobalConfig)
	if _, err := bb_api_auth_config.CurrentSessionConfig(); err != nil {
		t.Fatalf("generated session config must be usable: %v", err)
	}
	if _, err := bb_api_auth_config.CurrentVerificationConfig(); err != nil {
		t.Fatalf("generated verification config must be usable: %v", err)
	}
	if GlobalConfig.UpdateCfg == nil || GlobalConfig.UpdateCfg.Auto || GlobalConfig.UpdateCfg.UpdateType != "github-release" || GlobalConfig.UpdateCfg.UpstreamURL != OnlineUpdateUpstreamURL {
		t.Fatalf("loaded update config: %+v", GlobalConfig.UpdateCfg)
	}
}

func assertGeneratedAuthSecrets(t *testing.T, cfg *FileConfig) {
	t.Helper()
	if cfg == nil || cfg.AuthCfg == nil || cfg.AuthCfg.Session == nil || cfg.AuthCfg.Verification == nil {
		t.Fatal("generated config missing auth session/verification")
	}
	if len(cfg.AuthCfg.Session.JWTSigningSecret) < 32 {
		t.Fatalf("jwt_signing_secret length %d, want >= 32", len(cfg.AuthCfg.Session.JWTSigningSecret))
	}
	if len(cfg.AuthCfg.Verification.CodeHashSecret) < 32 {
		t.Fatalf("code_hash_secret length %d, want >= 32", len(cfg.AuthCfg.Verification.CodeHashSecret))
	}
}
