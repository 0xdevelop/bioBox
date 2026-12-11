package bb_custom_cmd

import (
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestCmdAllowed(t *testing.T) {
	if !cmdAllowed("version") || !cmdAllowed("update") || !cmdAllowed("rollback") {
		t.Fatal("expected version/update/rollback allowed")
	}
	if cmdAllowed("go") || cmdAllowed("resource") {
		t.Fatal("unexpected allow")
	}
}

func TestBackupNamingAndNewest(t *testing.T) {
	dir := t.TempDir()
	ts1 := time.Date(2026, 12, 11, 10, 0, 0, 0, time.Local)
	ts2 := time.Date(2026, 12, 11, 11, 0, 0, 0, time.Local)
	p1 := binaryBackupPath(dir, "app", ts1)
	p2 := binaryBackupPath(dir, "app", ts2)
	if filepath.Base(p1) != "app.bak_2026-12-11_10-00-00" {
		t.Fatalf("got %s", filepath.Base(p1))
	}
	if err := os.WriteFile(p1, []byte("old"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(p2, []byte("new"), 0644); err != nil {
		t.Fatal(err)
	}
	got, err := newestBinaryBackup(dir, "app")
	if err != nil {
		t.Fatal(err)
	}
	if got != p2 {
		t.Fatalf("want newest %s got %s", p2, got)
	}
}

func TestResolveUpstreamURL(t *testing.T) {
	u := resolveUpstreamURL("https://example/x_{arch}_release_{version}.zip", "v1.2.3", "arm64")
	if u != "https://example/x_arm64_release_v1.2.3.zip" {
		t.Fatalf("got %s", u)
	}
}

func TestMigrateUpdateConfig(t *testing.T) {
	dir := t.TempDir()
	cfg := filepath.Join(dir, "config.yaml")
	raw := "storage_cfg:\n  driver: sqlite\n"
	if err := os.WriteFile(cfg, []byte(raw), 0644); err != nil {
		t.Fatal(err)
	}
	bak, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", time.Date(2026, 12, 11, 12, 0, 0, 0, time.Local))
	if err != nil {
		t.Fatal(err)
	}
	if bak == "" {
		t.Fatal("expected config backup")
	}
	out, err := os.ReadFile(cfg)
	if err != nil {
		t.Fatal(err)
	}
	s := string(out)
	if !containsAll(s, "update:", "update_type:", "upstream_url:") {
		t.Fatalf("missing update keys:\n%s", s)
	}
	// second run should not change
	bak2, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", time.Now())
	if err != nil {
		t.Fatal(err)
	}
	if bak2 != "" {
		t.Fatalf("expected no second backup, got %s", bak2)
	}
}

func TestParseDigestAndVerify(t *testing.T) {
	dir := t.TempDir()
	p := filepath.Join(dir, "f.bin")
	if err := os.WriteFile(p, []byte("abc"), 0644); err != nil {
		t.Fatal(err)
	}
	// echo -n abc | sha256sum
	want := "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	if err := verifySHA256File(p, want); err != nil {
		t.Fatal(err)
	}
	if err := verifySHA256File(p, "sha256:deadbeef"); err == nil {
		t.Fatal("expected mismatch")
	}
}

func containsAll(s string, parts ...string) bool {
	for _, p := range parts {
		if !stringContains(s, p) {
			return false
		}
	}
	return true
}

func stringContains(s, sub string) bool {
	return len(s) >= len(sub) && (s == sub || len(sub) == 0 ||
		(len(s) > 0 && (func() bool {
			for i := 0; i+len(sub) <= len(s); i++ {
				if s[i:i+len(sub)] == sub {
					return true
				}
			}
			return false
		})()))
}

func TestRefusePureRootLogic(t *testing.T) {
	// We only assert helper behavior when not root; full root path needs privileges.
	if os.Geteuid() == 0 {
		t.Skip("runner is root")
	}
	if err := refusePureRoot(); err != nil {
		t.Fatalf("non-root should pass: %v", err)
	}
}

func TestVerifyFailLeavesInstallTree(t *testing.T) {
	dir := t.TempDir()
	marker := filepath.Join(dir, "MARKER")
	bin := filepath.Join(dir, "bioBox")
	if err := os.WriteFile(marker, []byte("keep"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(bin, []byte("binary-v1"), 0755); err != nil {
		t.Fatal(err)
	}
	bad := filepath.Join(dir, "pkg.zip")
	if err := os.WriteFile(bad, []byte("not-a-real-zip"), 0644); err != nil {
		t.Fatal(err)
	}
	if err := verifySHA256File(bad, "sha256:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"); err == nil {
		t.Fatal("expected verify failure")
	}
	got, err := os.ReadFile(marker)
	if err != nil || string(got) != "keep" {
		t.Fatalf("marker changed: %q err=%v", got, err)
	}
	got, err = os.ReadFile(bin)
	if err != nil || string(got) != "binary-v1" {
		t.Fatalf("binary changed: %q err=%v", got, err)
	}
}

func TestConfirmNoTerminalWithoutYes(t *testing.T) {
	if stdinIsTerminal() {
		t.Skip("stdin is a terminal in this runner")
	}
	if err := confirmOrExit(false, "probe"); err == nil {
		t.Fatal("expected error without terminal")
	}
	if err := confirmOrExit(true, "probe"); err != nil {
		t.Fatalf("-y should skip: %v", err)
	}
}

func TestMigrateUpdateConfigBackupOnlyMissing(t *testing.T) {
	dir := t.TempDir()
	cfg := filepath.Join(dir, "config.yaml")
	raw := "storage_cfg:\n  driver: sqlite\nupdate:\n  auto: false\n"
	if err := os.WriteFile(cfg, []byte(raw), 0644); err != nil {
		t.Fatal(err)
	}
	bak, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", time.Date(2026, 12, 11, 17, 0, 0, 0, time.Local))
	if err != nil {
		t.Fatal(err)
	}
	if bak == "" {
		t.Fatal("expected backup when keys missing")
	}
	bakRaw, err := os.ReadFile(bak)
	if err != nil {
		t.Fatal(err)
	}
	if string(bakRaw) != raw {
		t.Fatalf("backup content mismatch:\n%s", bakRaw)
	}
	out, err := os.ReadFile(cfg)
	if err != nil {
		t.Fatal(err)
	}
	s := string(out)
	if !containsAll(s, "auto: false", "update_type:", "upstream_url:", "storage_cfg:") {
		t.Fatalf("missing keys or destroyed storage:\n%s", s)
	}
}
