package bb_custom_cmd

import (
	"archive/zip"
	"bytes"
	"crypto/sha256"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/xjbBox"
)

func TestBBUpdateUnitOwnership(t *testing.T) {
	if os.Geteuid() == 0 {
		t.Skip("requires ordinary install user")
	}
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(root, "second")
	units := filepath.Join(root, "systemd", "user")
	for _, path := range []string{dir, units} {
		if err := os.MkdirAll(path, 0755); err != nil {
			t.Fatal(err)
		}
	}
	write := func(path, data string) {
		t.Helper()
		if err := os.WriteFile(path, []byte(data), 0755); err != nil {
			t.Fatal(err)
		}
	}
	cmd := exec.Command("bash", "-c", `source ../example_files/install_bioBox.sh
INSTALL_HOME=$1 APP_DIR=$2 SYSTEMD_PATH=$3
bb_install_select_unit
echo "$BB_INSTALL_UNIT"`, "_", root, dir, units)
	raw, err := cmd.CombinedOutput()
	if err != nil {
		t.Fatalf("installer: %v %s", err, raw)
	}
	unit := strings.TrimSpace(string(raw))
	if !strings.HasPrefix(unit, "bioBox-") || !strings.HasSuffix(unit, ".service") {
		t.Fatalf("custom unit %q", unit)
	}
	t.Setenv("XDG_CONFIG_HOME", root)
	t.Setenv("PATH", root)
	write(filepath.Join(root, "systemctl"), `#!/bin/sh
if [ "$2" = show ]; then
  for name do :; done
  echo LoadState=loaded
  echo NeedDaemonReload=no
  echo "FragmentPath=$XDG_CONFIG_HOME/systemd/user/$name"
  echo "WorkingDirectory=$XDG_CONFIG_HOME/${BB_TEST_WORKDIR:-second}"
  echo "ExecStart={ path=$XDG_CONFIG_HOME/second/bioBox ; }"
  exit 0
fi
echo "$*" >> "$XDG_CONFIG_HOME/actions"
if [ "$2" = restart ] && [ -f "$XDG_CONFIG_HOME/fail" ]; then exit 1; fi
`)
	app := bb_config.NewApp("bioBox", "com.bioBox.bioBox", "test", xjbBox.RunModeRelease)
	app.AppRunAsDir = dir
	binary := filepath.Join(dir, "bioBox")
	backup := "bioBox.bak_2026-12-11_10-00-00"
	write(binary, "current")
	write(filepath.Join(dir, backup), "previous")
	legacy := filepath.Join(units, "bioBox.service")
	own := filepath.Join(units, unit)
	content := "ExecStart=" + binary + "\nWorkingDirectory=" + dir + "\n"
	write(legacy, "ExecStart=/other/bioBox\nWorkingDirectory=/other\n")
	rollback := func() error {
		return runRollback(updateOptions{assumeYes: true, backupName: backup}, app)
	}
	for _, tc := range []struct{ name, unit, loaded string }{
		{"foreign unit", "ExecStart=/other/bioBox\nWorkingDirectory=" + dir + "\n", "second"},
		{"ambiguous", content + "WorkingDirectory=/other\n", "second"},
		{"foreign manager", content, "other"},
	} {
		t.Setenv("BB_TEST_WORKDIR", tc.loaded)
		write(own, tc.unit)
		if err := rollback(); err == nil {
			t.Fatalf("%s allowed", tc.name)
		}
		files, err := os.ReadDir(dir)
		if err != nil || len(files) != 2 {
			t.Fatalf("%s touched installation: %v %v", tc.name, files, err)
		}
		if _, err := os.Stat(filepath.Join(root, "actions")); !os.IsNotExist(err) {
			t.Fatalf("%s touched service", tc.name)
		}
	}
	t.Setenv("BB_TEST_WORKDIR", "second")
	if err := rollback(); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(root, "actions"))
	if err != nil || string(got) != "--user daemon-reload\n--user restart "+unit+"\n" {
		t.Fatalf("rollback service actions: %q %v", got, err)
	}
	t.Run("online update", func(t *testing.T) {
		var bundle bytes.Buffer
		z := zip.NewWriter(&bundle)
		for name, data := range map[string]string{
			"bioBox": "updated", "bioBox.service": "[Service]\nExecStart=__APP_DIR__/bioBox\nWorkingDirectory=__APP_DIR__\n",
		} {
			f, err := z.Create("bioBox/" + name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := f.Write([]byte(data)); err != nil {
				t.Fatal(err)
			}
		}
		if err := z.Close(); err != nil {
			t.Fatal(err)
		}
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == "/latest" {
				fmt.Fprintf(w, `{"tag_name":"v1.0.0","assets":[{"name":"pkg.zip","digest":"sha256:%x"}]}`, sha256.Sum256(bundle.Bytes()))
				return
			}
			w.Write(bundle.Bytes())
		}))
		defer server.Close()
		t.Setenv("UPDATE_RELEASE_API_URL", server.URL+"/latest")
		app.AppConfigFilePath = filepath.Join(dir, "config.yaml")
		write(app.AppConfigFilePath, "update:\n  update_type: github-release\n  upstream_url: "+server.URL+"/pkg.zip\n")
		write(filepath.Join(root, "fail"), "")
		if err := runUpdate(updateOptions{assumeYes: true}, app); err == nil {
			t.Fatal("update accepted failed restart")
		}
		for path, want := range map[string]string{own: content, binary: "previous"} {
			if got, err := os.ReadFile(path); err != nil || string(got) != want {
				t.Fatalf("update did not restore %s: %q %v", path, got, err)
			}
		}
		if err := os.Remove(filepath.Join(root, "fail")); err != nil {
			t.Fatal(err)
		}
		write(filepath.Join(root, "actions"), "")
		if err := runUpdate(updateOptions{assumeYes: true}, app); err != nil {
			t.Fatal(err)
		}
		for path, want := range map[string]string{
			filepath.Join(root, "actions"): "--user daemon-reload\n--user restart " + unit + "\n",
			own:                            "[Service]\n" + content,
			legacy:                         "ExecStart=/other/bioBox\nWorkingDirectory=/other\n",
			binary:                         "updated",
		} {
			got, err := os.ReadFile(path)
			if err != nil || strings.TrimSpace(string(got)) != strings.TrimSpace(want) {
				t.Errorf("after update %s: %q %v", path, got, err)
			}
		}
	})
	if err := os.Rename(own, legacy); err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(root, "actions"), "")
	if err := rollback(); err != nil {
		t.Fatal(err)
	}
	got, err = os.ReadFile(filepath.Join(root, "actions"))
	if err != nil || string(got) != "--user daemon-reload\n--user restart bioBox.service\n" {
		t.Fatalf("legacy service actions: %q %v", got, err)
	}
}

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
