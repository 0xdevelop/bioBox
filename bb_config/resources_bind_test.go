package bb_config

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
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
