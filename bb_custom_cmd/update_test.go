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
	"github.com/0xdevelop/bioBox/bb_custom_cmd/bb_user_unit"
	"github.com/0xdevelop/xjbBox"
)

func bbTestUpdateWrite(t *testing.T, path, data string) {
	t.Helper()
	if err := os.WriteFile(path, []byte(data), 0755); err != nil {
		t.Fatal(err)
	}
}

func bbTestUpdateInstance(t *testing.T) (string, string, *bb_config.ExtendApp) {
	t.Helper()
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
	bbTestUpdateWrite(t, filepath.Join(root, "systemctl"), `#!/bin/sh
if [ "$2" = show ]; then
  for name do :; done
  echo LoadState=loaded
  if [ -f "$XDG_CONFIG_HOME/inactive" ]; then echo ActiveState=inactive
  elif [ -f "$XDG_CONFIG_HOME/unknown" ]; then echo ActiveState=activating
  else echo ActiveState=active; fi
  echo NeedDaemonReload=no
  echo "FragmentPath=$XDG_CONFIG_HOME/systemd/user/$name"
  echo "WorkingDirectory=$XDG_CONFIG_HOME/${BB_TEST_WORKDIR:-second}"
  echo "ExecStart={ path=$XDG_CONFIG_HOME/second/bioBox ; }"
  exit 0
fi
echo "$*" >> "$XDG_CONFIG_HOME/actions"
if [ "$2" = restart ]; then
  if [ -f "$XDG_CONFIG_HOME/fail" ]; then exit 1; fi
  if [ -f "$XDG_CONFIG_HOME/fail-once" ]; then
    /bin/rm "$XDG_CONFIG_HOME/fail-once"
    : > "$XDG_CONFIG_HOME/inactive"
    exit 1
  fi
  if [ -f "$XDG_CONFIG_HOME/inactive-once" ]; then
    /bin/mv "$XDG_CONFIG_HOME/inactive-once" "$XDG_CONFIG_HOME/inactive"
    exit 0
  fi
  /bin/rm -f "$XDG_CONFIG_HOME/inactive"
fi
`)
	app := bb_config.NewApp("bioBox", "com.bioBox.bioBox", "test", xjbBox.RunModeRelease)
	app.AppRunAsDir = dir
	app.AppConfigFilePath = filepath.Join(dir, "config.yaml")
	t.Setenv("BB_TEST_WORKDIR", "second")
	return root, unit, app
}

func bbTestUpdateProgram(name string) string {
	return name + "\x00" + bb_user_unit.BBUserUnitCapability + "\x00"
}

func bbTestUpdateRelease(t *testing.T, configPath, program string) string {
	t.Helper()
	var bundle bytes.Buffer
	z := zip.NewWriter(&bundle)
	for name, data := range map[string]string{
		"bioBox": program, "bioBox.service": "[Service]\nExecStart=__APP_DIR__/bioBox\nWorkingDirectory=__APP_DIR__\n",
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
	t.Cleanup(server.Close)
	t.Setenv("UPDATE_RELEASE_API_URL", server.URL+"/latest")
	config := "update:\n  upstream_url: " + server.URL + "/pkg.zip\n"
	bbTestUpdateWrite(t, configPath, config)
	return config
}

func TestBBUpdateRejectsUnmarkedTarget(t *testing.T) {
	root, unit, app := bbTestUpdateInstance(t)
	binary := filepath.Join(app.AppRunAsDir, app.AppName)
	units := filepath.Join(root, "systemd", "user")
	own, peer := filepath.Join(units, unit), filepath.Join(units, "bioBox.service")
	files := map[string]string{
		binary: bbTestUpdateProgram("current"),
		own:    "ExecStart=" + binary + "\nWorkingDirectory=" + app.AppRunAsDir + "\n",
		peer:   "ExecStart=/other/bioBox\nWorkingDirectory=/other\n",
	}
	for path, data := range files {
		bbTestUpdateWrite(t, path, data)
	}
	files[app.AppConfigFilePath] = bbTestUpdateRelease(t, app.AppConfigFilePath, "legacy")
	if err := runUpdate(updateOptions{assumeYes: true}, app); err == nil || !strings.Contains(err.Error(), unit) {
		t.Fatalf("unmarked package: %v", err)
	}
	if _, err := os.Stat(filepath.Join(root, "actions")); !os.IsNotExist(err) {
		t.Fatalf("unmarked update changed service state: %v", err)
	}
	for path, want := range files {
		if got, err := os.ReadFile(path); err != nil || string(got) != want {
			t.Fatalf("unmarked update changed %s: %q %v", path, got, err)
		}
		if backups, err := filepath.Glob(path + ".bak_*"); err != nil || len(backups) != 0 {
			t.Fatalf("unexpected backup %v: %v", backups, err)
		}
	}
}

func TestBBUpdateUnitOwnership(t *testing.T) {
	root, unit, app := bbTestUpdateInstance(t)
	write := func(path, data string) { bbTestUpdateWrite(t, path, data) }
	dir := app.AppRunAsDir
	units := filepath.Join(root, "systemd", "user")
	binary := filepath.Join(dir, "bioBox")
	backup := "bioBox.bak_2026-12-11_10-00-00"
	write(binary, "current")
	previous := bbTestUpdateProgram("previous")
	write(filepath.Join(dir, backup), previous)
	legacy := filepath.Join(units, "bioBox.service")
	own := filepath.Join(units, unit)
	content := "ExecStart=" + binary + "\nWorkingDirectory=" + dir + "\n"
	peerContent := "ExecStart=/other/bioBox\nWorkingDirectory=/other\n"
	write(legacy, peerContent)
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
		updated := bbTestUpdateProgram("updated")
		originalConfig := bbTestUpdateRelease(t, app.AppConfigFilePath, updated)
		write(filepath.Join(root, "fail-once"), "")
		if err := runUpdate(updateOptions{assumeYes: true}, app); err == nil {
			t.Fatal("update accepted failed restart")
		}
		for path, want := range map[string]string{own: content, binary: previous, app.AppConfigFilePath: originalConfig} {
			if got, err := os.ReadFile(path); err != nil || string(got) != want {
				t.Fatalf("update did not restore %s: %q %v", path, got, err)
			}
		}
		if latest, err := newestBinaryBackup(dir, app.AppName); err != nil || filepath.Base(latest) != backup {
			t.Fatalf("failed update changed rollback target: %q %v", latest, err)
		}
		write(filepath.Join(root, "actions"), "")
		if err := runUpdate(updateOptions{assumeYes: true}, app); err != nil {
			t.Fatal(err)
		}
		for path, want := range map[string]string{
			filepath.Join(root, "actions"): "--user daemon-reload\n--user restart " + unit + "\n",
			own:                            "[Service]\n" + content,
			legacy:                         peerContent,
			binary:                         updated,
		} {
			got, err := os.ReadFile(path)
			if err != nil || strings.TrimSpace(string(got)) != strings.TrimSpace(want) {
				t.Errorf("after update %s: %q %v", path, got, err)
			}
		}
		for range 2 {
			if err := rollbackAction([]string{"-y"}, app); err != nil {
				t.Fatal(err)
			}
			for path, want := range map[string]string{binary: previous, app.AppConfigFilePath: originalConfig} {
				if got, err := os.ReadFile(path); err != nil || string(got) != want {
					t.Fatalf("rollback after update: %s: %q %v", path, got, err)
				}
			}
		}
		if err := runUpdate(updateOptions{assumeYes: true}, app); err != nil {
			t.Fatal(err)
		}
		if got, err := os.ReadFile(binary); err != nil || string(got) != updated {
			t.Fatalf("second upgrade: %q %v", got, err)
		}
	})
	if err := os.Rename(own, legacy); err != nil {
		t.Fatal(err)
	}
	write(filepath.Join(root, "actions"), "")
	write(filepath.Join(dir, backup), "legacy")
	if err := rollback(); err != nil {
		t.Fatal(err)
	}
	got, err = os.ReadFile(filepath.Join(root, "actions"))
	if err != nil || string(got) != "--user daemon-reload\n--user restart bioBox.service\n" {
		t.Fatalf("legacy service actions: %q %v", got, err)
	}
}

func TestBBRollbackLifecycle(t *testing.T) {
	for _, scenario := range []string{"active", "inactive", "fail-once", "inactive-once", "fail", "unknown", "foreign", "legacy", "missing-config-backup"} {
		t.Run(scenario, func(t *testing.T) {
			root, unit, app := bbTestUpdateInstance(t)
			const suffix = ".bak_2026-12-11_10-00-00"
			exe := filepath.Join(app.AppRunAsDir, app.AppName)
			cfg, actions := app.AppConfigFilePath, filepath.Join(root, "actions")
			write := func(path, data string) { bbTestUpdateWrite(t, path, data) }
			read := func(path string) string {
				t.Helper()
				data, err := os.ReadFile(path)
				if err != nil {
					t.Fatal(err)
				}
				return string(data)
			}
			write(filepath.Join(root, "systemd", "user", unit), "ExecStart="+exe+"\nWorkingDirectory="+app.AppRunAsDir+"\n")
			current, previous := bbTestUpdateProgram("A"), bbTestUpdateProgram("B")
			if scenario == "legacy" {
				previous = "#!/bin/sh\n: > \"$XDG_CONFIG_HOME/probed\"\n"
			}
			write(exe, current)
			write(exe+suffix, previous)
			write(cfg, "A-config")
			write(actions, "")
			peer := filepath.Join(root, "peer")
			write(peer, "untouched")
			if scenario == "foreign" {
				if err := os.Symlink(peer, cfg+suffix); err != nil {
					t.Fatal(err)
				}
			} else if scenario != "missing-config-backup" {
				write(cfg+suffix, "B-config")
			}
			write(filepath.Join(root, scenario), "")
			rollback := func() error { return rollbackAction([]string{"-y"}, app) }
			switch scenario {
			case "unknown", "foreign", "legacy":
				err := rollback()
				if scenario == "legacy" {
					if err == nil || !strings.Contains(err.Error(), unit) {
						t.Fatalf("unmarked backup: %v", err)
					}
					if retry := rollbackAction([]string{"-y", filepath.Base(exe + suffix)}, app); retry == nil || !strings.Contains(retry.Error(), unit) {
						t.Fatalf("explicit unmarked backup: %v", retry)
					}
				}
				if err == nil || read(exe) != current || read(cfg) != "A-config" || read(peer) != "untouched" || read(actions) != "" {
					t.Fatal("unsafe rollback was not rejected before mutation")
				}
				for _, pattern := range []string{exe + ".rollback_*", cfg + ".rollback_*", filepath.Join(root, "probed")} {
					if paths, err := filepath.Glob(pattern); err != nil || len(paths) != 0 {
						t.Fatalf("unexpected side effects: %v %v", paths, err)
					}
				}
				return
			case "fail":
				if err := rollback(); err == nil || !strings.Contains(err.Error(), "恢复不完整") || read(exe) != current || read(cfg) != "A-config" {
					t.Fatalf("persistent failure not reported or files not restored: %v", err)
				}
				if err := os.Remove(filepath.Join(root, "fail")); err != nil {
					t.Fatal(err)
				}
			case "fail-once", "inactive-once":
				if rollback() == nil {
					t.Fatal("failed restart accepted")
				}
				if read(exe) != current || read(cfg) != "A-config" || strings.Count(read(actions), "--user restart "+unit+"\n") != 2 {
					t.Fatalf("incomplete recovery: binary=%q config=%q actions=%q", read(exe), read(cfg), read(actions))
				}
				if _, err := os.Stat(filepath.Join(root, "inactive")); !os.IsNotExist(err) {
					t.Fatal("original service not restored")
				}
			}
			if err := rollback(); err != nil {
				t.Fatal(err)
			}
			wantCfg := "B-config"
			if scenario == "missing-config-backup" {
				wantCfg = "A-config"
			}
			if read(exe) != previous || read(cfg) != wantCfg {
				t.Fatalf("did not reach B: %s %s", read(exe), read(cfg))
			}
			if scenario == "inactive" && strings.Contains(read(actions), "restart") {
				t.Fatal("started a stopped service")
			}
			write(cfg, "operator-change")
			write(actions, "")
			if err := rollback(); err != nil {
				t.Fatal(err)
			}
			if read(exe) != previous || read(cfg) != "operator-change" || read(actions) != "" {
				t.Fatalf("repeat changed the installation: %s %s %s", read(exe), read(cfg), read(actions))
			}
			if candidate, err := newestBinaryBackup(app.AppRunAsDir, app.AppName); err != nil || candidate != exe+suffix {
				t.Fatalf("safety copy became rollback target: %q %v", candidate, err)
			}
			if read(peer) != "untouched" {
				t.Fatal("changed another installation")
			}
			if scenario == "active" {
				copies, err := filepath.Glob(exe + ".rollback_*")
				if err != nil || len(copies) != 1 {
					t.Fatalf("protection copies: %v %v", copies, err)
				}
				if err := rollbackAction([]string{"-y", filepath.Base(copies[0])}, app); err != nil {
					t.Fatal(err)
				}
				if read(exe) != current || read(cfg) != "A-config" {
					t.Fatal("explicit backup did not restore the pair")
				}
			}
		})
	}
}

func TestBBUpdateLockPerInstall(t *testing.T) {
	root, _, app := bbTestUpdateInstance(t)
	bbTestUpdateWrite(t, filepath.Join(app.AppRunAsDir, app.AppName), "fixture")
	lock, err := bbUpdateLock(app.AppRunAsDir)
	if err != nil {
		t.Fatal(err)
	}
	defer lock.Close()
	for _, run := range []func(updateOptions, *bb_config.ExtendApp) error{runUpdate, runRollback} {
		if err := run(updateOptions{assumeYes: true}, app); err == nil || !strings.Contains(err.Error(), "无法锁定安装目录") {
			t.Fatalf("concurrent maintenance was not blocked: %v", err)
		}
	}
	peer, err := bbUpdateLock(filepath.Join(root, "systemd"))
	if err != nil {
		t.Fatalf("unrelated directory locked: %v", err)
	}
	peer.Close()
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
	exe := filepath.Join(dir, "app")
	p1 := exe + bbUpdateBackupSuffix(ts1, exe)
	p2 := exe + bbUpdateBackupSuffix(ts2, exe)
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
	cfg := filepath.Join(dir, "config.yaml")
	bbTestUpdateWrite(t, cfg, "update:\n  auto: false\n")
	suffix := bbUpdateBackupSuffix(ts2, exe, cfg)
	if exe+suffix == p2 {
		t.Fatal("backup would overwrite same-second binary")
	}
	bak, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", suffix)
	if err != nil || bak != cfg+suffix {
		t.Fatalf("config backup does not match binary: %q %v", bak, err)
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
	bak, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", ".bak_2026-12-11_12-00-00")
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
	bak2, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", bbUpdateBackupSuffix(time.Now(), cfg))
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
	bak, err := migrateUpdateConfig(cfg, "https://example/{version}.zip", ".bak_2026-12-11_17-00-00")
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
