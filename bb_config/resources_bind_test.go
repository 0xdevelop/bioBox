package bb_config

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_config"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_runtime_resource"
	"github.com/0xdevelop/xjbBox"
)

func loadGeneratedConfig(t *testing.T, dir string) {
	t.Helper()
	CurrentApp = NewApp(ProjectName, ProjectBundleID, "test", xjbBox.RunModeRelease)
	t.Cleanup(func() {
		CurrentApp = nil
		GlobalConfig = nil
		bb_api_auth_config.CurrentCfgAuth = nil
	})
	path := filepath.Join(dir, "conf", "config.yaml")
	if err := EnsureConfigFile(path); err != nil {
		t.Fatal(err)
	}
	if err := LoadConfig(path); err != nil {
		t.Fatal(err)
	}
}

func TestBBConfigPXDesignRetainedArchiveSources(t *testing.T) {
	root := t.TempDir()
	loadGeneratedConfig(t, root)
	px := GlobalConfig.CliCfg.PXDesign
	want := map[string]bb_resource.TarSource{}
	for i, file := range px.Resources.Files {
		switch file.ID {
		case "af2_model_1", "af2_model_1_ptm":
			if file.Archive == nil || file.Archive.Size != 5587968000 || file.Archive.Entry == "" || file.Archive.SHA256 == file.SHA256 {
				t.Fatalf("%s 缺少独立的整包校验", file.ID)
			}
			want[file.ID] = *file.Archive
			px.Resources.Files[i].Archive = nil
		}
	}
	a, b := want["af2_model_1"], want["af2_model_1_ptm"]
	if len(want) != 2 || a.URL == "" || a.URL != b.URL || a.SHA256 != b.SHA256 || a.Entry != "params_model_1.npz" || b.Entry != "params_model_1_ptm.npz" {
		t.Fatal("两个成员须使用同一份已固定版本的归档")
	}
	px.Resources.Download.DownloadEnabled = true
	px.Resources.Download.RetryCount = 3
	px.Resources.Download.RetryEnabled = true
	file := filepath.Join(root, "retained.yaml")
	if err := SaveConfig(file, GlobalConfig); err != nil {
		t.Fatal(err)
	}
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	if err := LoadConfig(file); err != nil {
		t.Fatal(err)
	}
	loaded := GlobalConfig.CliCfg.PXDesign.Resources
	if !loaded.Download.DownloadEnabled || !loaded.Download.RetryEnabled || loaded.Download.RetryCount != 3 {
		t.Fatal("升级改变了管理员策略")
	}
	for _, f := range loaded.Files {
		if source, ok := want[f.ID]; ok && (f.Archive == nil || *f.Archive != source) {
			t.Fatalf("%s 从旧配置加载后来源不完整", f.ID)
		}
	}
	after, err := os.ReadFile(file)
	if err != nil || !bytes.Equal(before, after) {
		t.Fatal("读取旧配置不应改写文件")
	}

	var legacy bb_resource.File
	for _, f := range px.Resources.Files {
		if f.ID == "af2_model_1" {
			legacy = f
		}
	}
	custom := []bb_resource.File{legacy, legacy, legacy, legacy}
	custom[0].URL = "https://example.test/model.npz"
	custom[1].Archive = &bb_resource.TarSource{URL: "https://example.test/own.tar"}
	custom[2].Path = "local-only/model.npz"
	custom[3].SHA256 = strings.Repeat("a", 64)
	copyFiles := slices.Clone(custom)
	cli := &CLIConfig{PXDesign: &CLIBinaryConfig{Binary: px.Binary, Resources: &bb_resource.Config{Files: copyFiles}}}
	bbConfigApplyPXDesignArchiveSources(cli)
	if !reflect.DeepEqual(copyFiles, custom) {
		t.Fatal("显式来源、路径或其他内容基准应保持原意")
	}
	cli.PXDesign.Binary = "/custom/fixture-run"
	cli.PXDesign.Resources.Files = []bb_resource.File{legacy}
	bbConfigApplyPXDesignArchiveSources(cli)
	if cli.PXDesign.Resources.Files[0].Archive != nil {
		t.Fatal("外部套件不应继承原装下载来源")
	}
}

func writeRuntimeEnv(t *testing.T, root, kind, body string) string {
	t.Helper()
	path := filepath.Join(root, "runtime", kind, "conf", kind+".env")
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(body), 0600); err != nil {
		t.Fatal(err)
	}
	return path
}

func TestBindResourceSetsRejectsUnresolvedPackageTemplate(t *testing.T) {
	unpack, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	writeRuntimeEnv(t, unpack, "protenix", "PROTENIX_ROOT_DIR=@PREFIX@/data\n")
	writeRuntimeEnv(t, unpack, "pxdesign", "PXDESIGN_DATA=@PREFIX@/data\n")
	loadGeneratedConfig(t, unpack)
	_, errs := BindResourceSets(ResourceSession{Root: unpack})
	if !errors.Is(errs["protenix.v1"], bb_runtime_resource.ErrUnresolvedPrefix) {
		t.Fatalf("package template protenix: %v", errs["protenix.v1"])
	}
	if !errors.Is(errs["pxdesign.preview"], bb_runtime_resource.ErrUnresolvedPrefix) {
		t.Fatalf("package template pxdesign: %v", errs["pxdesign.preview"])
	}
}

func TestBindResourceSetsUsesExplicitEnvAndDoesNotReportUnsupported(t *testing.T) {
	app, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	unpack := filepath.Join(app, "unpack")
	prefix := filepath.Join(app, "prefix")
	writeRuntimeEnv(t, unpack, "protenix", "PROTENIX_ROOT_DIR=@PREFIX@/data\n")
	writeRuntimeEnv(t, unpack, "pxdesign", "PXDESIGN_DATA=@PREFIX@/data\n")
	protenixEnv := writeRuntimeEnv(t, prefix, "protenix", "PROTENIX_ROOT_DIR="+filepath.Join(prefix, "runtime/protenix/data")+"\n")
	pxdesignEnv := writeRuntimeEnv(t, prefix, "pxdesign", "PXDESIGN_DATA="+filepath.Join(prefix, "runtime/pxdesign/data")+"\n")
	loadGeneratedConfig(t, prefix)

	// Same binary as an unpack-dir coordinator: if the bind still guessed the
	// package template, Compile would fail. The explicit env must win.
	sets, errs := BindResourceSets(ResourceSession{
		Root: prefix,
		EnvFiles: map[string]string{
			"protenix": protenixEnv,
			"pxdesign": pxdesignEnv,
		},
	})
	if errs["protenix.v1"] != nil || sets["protenix.v1"] == nil {
		t.Fatalf("explicit protenix env should compile: %v", errs["protenix.v1"])
	}
	if errs["pxdesign.preview"] != nil || sets["pxdesign.preview"] == nil {
		t.Fatalf("explicit pxdesign env should compile: %v", errs["pxdesign.preview"])
	}

	for _, id := range []string{"protenix.v1", "pxdesign.preview"} {
		var out, errBuf bytes.Buffer
		c := bb_resource.Controller{Root: prefix, Sets: map[string]*bb_resource.Config{id: sets[id]}}
		rc := bb_resource.RunCLI(context.Background(), c, []string{"status", id}, bytes.NewReader(nil), &out, &errBuf, false)
		if rc != 0 {
			t.Fatalf("%s status rc=%d err=%s", id, rc, errBuf.String())
		}
		var snap bb_resource.Snapshot
		if err := json.Unmarshal(out.Bytes(), &snap); err != nil {
			t.Fatal(err)
		}
		if snap.State != "download_disabled" {
			t.Fatalf("%s state=%s want download_disabled (not unsupported)", id, snap.State)
		}
		if errBuf.Len() != 0 || !strings.Contains(snap.Detail, "下载已关闭") {
			t.Fatalf("%s expected one JSON status and no duplicate stderr", id)
		}
		if len(snap.Missing) == 0 || len(snap.Missing) != len(sets[id].Files) {
			t.Fatalf("%s empty directory: missing %d of %d configured files", id, len(snap.Missing), len(sets[id].Files))
		}
		var localOnly []string
		for i, file := range sets[id].Files {
			if file.ID == "" || file.Size <= 0 || snap.Missing[i] != file.Path {
				t.Fatalf("%s entry %d: incomplete or mismatched default declaration", id, i)
			}
			if file.URL == "" && file.Archive == nil {
				localOnly = append(localOnly, file.Path)
			}
		}
		if snap.CanPrepare || !slices.Equal(snap.MissingSources, localOnly) {
			t.Fatalf("%s: disabled status disagrees with declared sources", id)
		}
		t.Logf("%s missing=%d missing_sources=%d can_prepare=%t", id, len(snap.Missing), len(snap.MissingSources), snap.CanPrepare)
	}

	// --root alone must read <root>/runtime/<app>/conf/<app>.env, not the coordinator binary dir.
	sets, errs = BindResourceSets(ResourceSession{Root: prefix})
	if errs["protenix.v1"] != nil || sets["protenix.v1"] == nil {
		t.Fatalf("root-only protenix bind: %v", errs["protenix.v1"])
	}
	if errs["pxdesign.preview"] != nil || sets["pxdesign.preview"] == nil {
		t.Fatalf("root-only pxdesign bind: %v", errs["pxdesign.preview"])
	}
}
