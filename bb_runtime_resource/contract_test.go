package bb_runtime_resource

import (
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
)

func TestRuntimeBundledCode(t *testing.T) {
	original := inspectedCode
	t.Cleanup(func() { inspectedCode = original })
	sum := sha256.Sum256([]byte("reviewed"))
	digest := hex.EncodeToString(sum[:])
	inspectedCode = []runtimeCodeFile{
		{"fixture", "source", "entry", digest},
		{"fixture", "site", "module", digest},
		{"fixture", "dependency", "installed-only", digest},
		{"other", "source", "unrelated", digest},
	}
	files := map[string]string{"entry": "reviewed", "module": "reviewed"}
	read := func(path string) ([]byte, error) {
		data, ok := files[path]
		if !ok {
			return nil, os.ErrNotExist
		}
		return []byte(data), nil
	}
	if err := ValidateBundledCode("fixture", read); err != nil {
		t.Fatal(err)
	}
	files["module"] = "changed"
	if err := ValidateBundledCode("fixture", read); err == nil || !strings.Contains(err.Error(), "module") {
		t.Fatalf("changed bundled module: %v", err)
	}
	delete(files, "entry")
	if err := ValidateBundledCode("fixture", read); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("missing entry: %v", err)
	}
}

func TestOfficialManifestCompletenessAndRelativeSymlinkRoots(t *testing.T) {
	app := t.TempDir()
	prefix := filepath.Join(app, "runtime/protenix")
	os.MkdirAll(filepath.Join(prefix, "conf"), 0700)
	os.MkdirAll(filepath.Join(prefix, "bin"), 0700)
	os.WriteFile(filepath.Join(prefix, "conf/protenix.env"), []byte("PROTENIX_ROOT_DIR=models\n"), 0600)
	existing := t.TempDir()
	if err := os.Symlink(existing, filepath.Join(prefix, "models")); err != nil {
		t.Fatal(err)
	}
	binary := filepath.Join(prefix, "bin/protenix-run")
	files, err := Required("protenix", binary, app)
	if err != nil || len(files) == 0 {
		t.Fatal(files, err)
	}
	cfg := &bb_resource.Config{Enabled: true}
	for _, p := range files {
		if err = os.MkdirAll(filepath.Dir(p), 0700); err != nil {
			t.Fatal(err)
		}
		body := []byte("fixture")
		os.WriteFile(p, body, 0600)
		sum := sha256.Sum256(body)
		cfg.Files = append(cfg.Files, bb_resource.File{Path: p, SHA256: hex.EncodeToString(sum[:])})
	}
	if err = ValidateManifest("protenix", binary, app, nil, cfg); err != nil {
		t.Fatal(err)
	}
	cfg.Files = cfg.Files[:len(cfg.Files)-1]
	if err = ValidateManifest("protenix", binary, app, nil, cfg); err == nil {
		t.Fatal("incomplete official manifest accepted")
	}
	for _, args := range [][]string{{"pred"}, {"pred", "--use_msa", "true"}, {"pred", "--use_msa", "false", "--model_name", "protenix_mini_esm_v0.5.0"}, {"pred", "--use_msa", "false", "--use_template", "true"}} {
		if err = ValidateArguments("protenix", args); !errors.Is(err, ErrUnsupported) {
			t.Fatal(args, err)
		}
	}
	if err = ValidateArguments("protenix", []string{"pred", "--use_msa", "false"}); err != nil {
		t.Fatal(err)
	}
	if err = ValidateInstalled("protenix", binary, app); !errors.Is(err, ErrUnsupported) {
		t.Fatal("unknown runtime should block", err)
	}
}

func TestResourceInstalledRejectsMissingCommand(t *testing.T) {
	root := t.TempDir()
	prefix := filepath.Join(root, "runtime", "protenix")
	bin := filepath.Join(prefix, "venv", "bin")
	if err := os.MkdirAll(bin, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(bin, "python"), []byte("#!/bin/sh\nexit 1\n"), 0700); err != nil {
		t.Fatal(err)
	}
	err := ValidateInstalled("protenix", filepath.Join(prefix, "bin", "protenix-run"), root)
	if !errors.Is(err, ErrUnsupported) || !strings.Contains(err.Error(), "runtime entry: protenix") {
		t.Fatalf("missing command was not identified: %v", err)
	}
}

func TestRuntimeInstalledPython(t *testing.T) {
	root := t.TempDir()
	prefix := filepath.Join(root, "runtime", "reader")
	release := filepath.Join(prefix, "releases", "v1")
	binary := filepath.Join(prefix, "bin", "reader-run")
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0700); err != nil {
			t.Fatal(err)
		}
	}
	check := func(label string, want bool) {
		t.Helper()
		err := ValidateInstalled("reader", binary, root)
		if (err == nil) != want || (err != nil && !errors.Is(err, ErrUnsupported)) {
			t.Errorf("%s: want ready=%v, got %v", label, want, err)
		}
	}
	link := func(target, name string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(name), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.Remove(name); err != nil && !os.IsNotExist(err) {
			t.Fatal(err)
		}
		if err := os.Symlink(target, name); err != nil {
			t.Fatal(err)
		}
	}
	write(binary, "entry")
	write(filepath.Join(prefix, "venv/bin/reader"), "command")
	write(filepath.Join(prefix, "venv/bin/python"), "local")
	write(filepath.Join(prefix, "venv/lib/python3.14/site-packages/fixture"), "")
	check("flat development directory", true)
	write(filepath.Join(prefix, ".installed_by"), "reader\n")
	check("installed without current", false)
	write(filepath.Join(release, "venv/lib/python3.14/site-packages/fixture"), "")
	info := filepath.Join(release, "BUILD_INFO.txt")
	write(info, "uv_scope=release\n")
	current := filepath.Join(prefix, "current")
	link("releases/v1", current)
	python := filepath.Join(release, "venv/bin/python")
	managed := filepath.Join(release, "runtime/uv/python/managed")
	shared := filepath.Join(root, "runtime/uv/python/managed")
	foreign := filepath.Join(root, "runtime/other/releases/v1/runtime/uv/python/managed")
	write(managed, "local")
	write(shared, "legacy")
	write(foreign, "other")
	link(managed, python)
	check("missing command", false)
	write(filepath.Join(release, "venv/bin/reader"), "command")
	check("private", true)
	cache := filepath.Join(release, "runtime/uv/cache")
	link(filepath.Dir(shared), cache)
	check("redirected cache", false)
	if err := os.Remove(cache); err != nil {
		t.Fatal(err)
	}
	link(foreign, python)
	check("foreign", false)
	link(shared, python)
	check("private using legacy Python", false)
	if err := os.Rename(filepath.Join(release, "runtime"), filepath.Join(release, "saved")); err != nil {
		t.Fatal(err)
	}
	check("private tools removed", false)
	write(info, "version=legacy\n")
	check("legacy", true)
	link(foreign, python)
	check("legacy using foreign Python", false)
	link(shared, python)
	write(info, "uv_scope=unknown\n")
	check("invalid scope", false)
	write(info, "version=legacy\n")
	link("../reader/releases/v1", current)
	check("indirect current", false)
	link("releases/v1", current)
	write(filepath.Join(prefix, ".installed_by"), "other\n")
	check("wrong owner", false)
}

func TestRuntimePythonSite(t *testing.T) {
	for _, tc := range []struct {
		name, info, want string
		multiple         bool
	}{
		{"legacy", "", "python3.91", false},
		{"old-record", "version=old\n", "python3.91", false},
		{"ambiguous", "version=old\n", "", true},
		{"selected", "python_version=3.92.7\n", "python3.92", true},
		{"missing-series", "python_version=3.92.7\n", "", false},
		{"invalid", "python_version=3.91\n", "", false},
		{"incomplete", "uv_version=0.99.97\n", "", false},
		{"duplicate", "python_version=3.91.1\npython_version=3.91.1\n", "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			release := t.TempDir()
			site := func(dir string) string { return filepath.Join(release, "venv", "lib", dir, "site-packages") }
			if err := os.MkdirAll(site("python3.91"), 0755); err != nil {
				t.Fatal(err)
			}
			if tc.multiple {
				if err := os.MkdirAll(site("python3.92"), 0755); err != nil {
					t.Fatal(err)
				}
			}
			if tc.info != "" {
				if err := os.WriteFile(filepath.Join(release, "BUILD_INFO.txt"), []byte(tc.info), 0600); err != nil {
					t.Fatal(err)
				}
			}
			got, err := runtimePythonSite(release)
			if tc.want == "" {
				if !errors.Is(err, ErrUnsupported) {
					t.Fatalf("expected unsupported installation, got %q %v", got, err)
				}
			} else if err != nil || got != site(tc.want) {
				t.Fatalf("want %s, got %q %v", site(tc.want), got, err)
			}
		})
	}
}

func TestPXDesignSourceRootFollowsInstalledBuildInfo(t *testing.T) {
	release := t.TempDir()
	newSHA := strings.Repeat("a", 40)
	oldSHA := strings.Repeat("b", 40)
	for _, sha := range []string{newSHA, oldSHA} {
		if err := os.MkdirAll(filepath.Join(release, "src", "pxdesign-"+sha[:12]), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(filepath.Join(release, "BUILD_INFO.txt"), []byte("src_sha="+newSHA+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	got, err := pxdesignSourceRoot(release)
	if err != nil || got != filepath.Join(release, "src", "pxdesign-"+newSHA[:12]) {
		t.Fatalf("source root=%q err=%v", got, err)
	}
	if err := os.Remove(filepath.Join(release, "BUILD_INFO.txt")); err != nil {
		t.Fatal(err)
	}
	if _, err := pxdesignSourceRoot(release); !errors.Is(err, ErrUnsupported) || !strings.Contains(err.Error(), "multiple") {
		t.Fatalf("ambiguous legacy source was accepted: %v", err)
	}
	if err := os.RemoveAll(filepath.Join(release, "src", "pxdesign-"+oldSHA[:12])); err != nil {
		t.Fatal(err)
	}
	got, err = pxdesignSourceRoot(release)
	if err != nil || !strings.HasSuffix(got, "pxdesign-"+newSHA[:12]) {
		t.Fatalf("unique legacy source root=%q err=%v", got, err)
	}
}

func TestRoleManifestFollowsSingleConfiguredRootValue(t *testing.T) {
	app, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	prefix := filepath.Join(app, "runtime/protenix")
	os.MkdirAll(filepath.Join(prefix, "conf"), 0700)
	binary := filepath.Join(prefix, "bin/protenix-run")
	cfg := &bb_resource.Config{Enabled: true}
	for _, id := range []string{"ccd_components_file", "ccd_components_rdkit_mol_file", "pdb_cluster_file", "obsolete_release_data_csv", "model"} {
		cfg.Files = append(cfg.Files, bb_resource.File{ID: id, SHA256: "not-an-authenticity-claim"})
	}
	for _, dir := range []string{"existing_one", "existing_two"} {
		os.WriteFile(filepath.Join(prefix, "conf/protenix.env"), []byte("PROTENIX_ROOT_DIR="+dir+"\n"), 0600)
		compiled, err := Compile("protenix", binary, app, nil, cfg)
		if err != nil {
			t.Fatal(err)
		}
		for _, file := range compiled.Files {
			if !strings.HasPrefix(file.Path, filepath.Join(prefix, dir)+string(filepath.Separator)) {
				t.Fatal(file.Path)
			}
		}
	}
	// Digests above are deliberately invalid: compilation binds paths, whereas
	// Preparer/Controller must reject them. No model checksum is invented here.
}

func officialProtenixCfg() *bb_resource.Config {
	cfg := &bb_resource.Config{Enabled: true, Download: bb_resource.Options{DownloadEnabled: false}}
	for _, id := range []string{"ccd_components_file", "ccd_components_rdkit_mol_file", "pdb_cluster_file", "obsolete_release_data_csv", "model"} {
		cfg.Files = append(cfg.Files, bb_resource.File{ID: id, SHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})
	}
	return cfg
}

func officialPXDesignCfg() *bb_resource.Config {
	cfg := &bb_resource.Config{Enabled: true, Download: bb_resource.Options{DownloadEnabled: false}}
	for _, id := range []string{"ccd_components_file", "ccd_components_rdkit_mol_file", "pdb_cluster_file", "model", "protenix_base_default_v0.5.0.pt", "protenix_mini_default_v0.5.0.pt", "protenix_mini_tmpl_v0.5.0.pt", "af2_model_1", "af2_model_1_ptm", "mpnn_ca", "mpnn_bb"} {
		cfg.Files = append(cfg.Files, bb_resource.File{ID: id, SHA256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})
	}
	return cfg
}

func TestCompileDoesNotTreatUnresolvedPrefixAsSuccess(t *testing.T) {
	app, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	prefix := filepath.Join(app, "runtime/protenix")
	if err = os.MkdirAll(filepath.Join(prefix, "conf"), 0700); err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(filepath.Join(prefix, "conf/protenix.env"), []byte("PROTENIX_ROOT_DIR=@PREFIX@/data\n"), 0600); err != nil {
		t.Fatal(err)
	}
	binary := filepath.Join(prefix, "bin/protenix-run")
	_, err = Compile("protenix", binary, app, nil, officialProtenixCfg())
	if !errors.Is(err, ErrUnresolvedPrefix) {
		t.Fatalf("unresolved @PREFIX@ must not compile: %v", err)
	}
}

func TestCompileUsesExplicitSubstitutedEnvNotPackageTemplate(t *testing.T) {
	app, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	pkg := filepath.Join(app, "unpack", "runtime/protenix")
	installed := filepath.Join(app, "prefix", "runtime/protenix")
	for _, dir := range []string{filepath.Join(pkg, "conf"), filepath.Join(installed, "conf"), filepath.Join(pkg, "bin"), filepath.Join(installed, "bin")} {
		if err = os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err = os.WriteFile(filepath.Join(pkg, "conf/protenix.env"), []byte("PROTENIX_ROOT_DIR=@PREFIX@/data\n"), 0600); err != nil {
		t.Fatal(err)
	}
	data := filepath.Join(installed, "data")
	if err = os.WriteFile(filepath.Join(installed, "conf/protenix.env"), []byte("PROTENIX_ROOT_DIR="+data+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	pkgBinary := filepath.Join(pkg, "bin/protenix-run")
	_, err = Compile("protenix", pkgBinary, filepath.Join(app, "unpack"), nil, officialProtenixCfg())
	if !errors.Is(err, ErrUnresolvedPrefix) {
		t.Fatalf("package template must stay rejected: %v", err)
	}
	compiled, err := CompileWith("protenix", pkgBinary, filepath.Join(app, "unpack"), nil, officialProtenixCfg(), Bind{EnvFile: filepath.Join(installed, "conf/protenix.env")})
	if err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(data, "checkpoint/protenix_base_default_v1.0.0.pt")
	found := false
	for _, f := range compiled.Files {
		if f.ID == "model" {
			found = true
			if f.Path != want {
				t.Fatalf("model path=%s want=%s", f.Path, want)
			}
		}
	}
	if !found {
		t.Fatal("model role missing")
	}
}

func TestCompilePXDesignUsesExplicitSubstitutedEnv(t *testing.T) {
	app, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	pkg := filepath.Join(app, "unpack", "runtime/pxdesign")
	installed := filepath.Join(app, "prefix", "runtime/pxdesign")
	for _, dir := range []string{filepath.Join(pkg, "conf"), filepath.Join(installed, "conf")} {
		if err = os.MkdirAll(dir, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err = os.WriteFile(filepath.Join(pkg, "conf/pxdesign.env"), []byte("PXDESIGN_DATA=@PREFIX@/data\n"), 0600); err != nil {
		t.Fatal(err)
	}
	data := filepath.Join(installed, "data")
	if err = os.WriteFile(filepath.Join(installed, "conf/pxdesign.env"), []byte("PXDESIGN_DATA="+data+"\n"), 0600); err != nil {
		t.Fatal(err)
	}
	binary := filepath.Join(pkg, "bin/pxdesign-run")
	_, err = Compile("pxdesign", binary, filepath.Join(app, "unpack"), nil, officialPXDesignCfg())
	if !errors.Is(err, ErrUnresolvedPrefix) {
		t.Fatalf("package template must stay rejected: %v", err)
	}
	compiled, err := CompileWith("pxdesign", binary, filepath.Join(app, "unpack"), nil, officialPXDesignCfg(), Bind{EnvFile: filepath.Join(installed, "conf/pxdesign.env")})
	if err != nil {
		t.Fatal(err)
	}
	want := filepath.Join(data, "release_data/checkpoint/pxdesign_v0.1.0.pt")
	found := false
	for _, f := range compiled.Files {
		if f.ID == "model" {
			found = true
			if f.Path != want {
				t.Fatalf("model path=%s want=%s", f.Path, want)
			}
		}
	}
	if !found {
		t.Fatal("pxdesign model role missing")
	}
}
