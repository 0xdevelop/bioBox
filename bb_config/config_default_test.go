package bb_config

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/george012/gtbox"
)

func TestGenerateDefaultConfigUsesLocalPortsAndRelativeRuntimes(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", gtbox.RunModeRelease)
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
}

func TestEnsureConfigFileCreatesDefaultWhenMissing(t *testing.T) {
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", gtbox.RunModeRelease)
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
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", gtbox.RunModeRelease)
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
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", gtbox.RunModeRelease)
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
}
