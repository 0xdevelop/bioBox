package bb_build

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestBuildDependencyLock(t *testing.T) {
	cfg, err := LoadBuildConfig(filepath.Base(BuildTemplate), false)
	if err != nil {
		t.Fatal(err)
	}
	t.Chdir(t.TempDir())
	p := BuildProduct{Name: "fixture", Patches: []string{"local.patch"}}
	write := func(path, body string) {
		t.Helper()
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	inputs := []string{"tools.txt", "build.txt", "fixture/deps.txt", "fixture/deps.in", "fixture/patches/local.patch"}
	for _, path := range inputs {
		write("bb_suites/"+path, "original")
	}
	source := strings.Repeat("a", 40)
	header, err := cfg.buildLockHeader(p, "arm64", source)
	if err != nil {
		t.Fatal(err)
	}
	body := fmt.Sprintf("# build backend==1 --hash=sha256:%x\nexample==1 --hash=sha256:%x\n", sha256.Sum256(nil), sha256.Sum256([]byte("example")))
	data := fmt.Sprintf("%s# packages_sha256=%x\n%s", header, sha256.Sum256([]byte(body)), body)
	path := p.BuildLockPath("arm64")
	write(path, data)
	if _, err := cfg.LoadBuildLock(p, "arm64", source); err != nil {
		t.Fatal(err)
	}
	if _, err := cfg.LoadBuildLock(p, "arm64", strings.Repeat("b", 40)); err == nil {
		t.Fatal("accepted a different source commit")
	}
	for _, invalid := range []string{strings.Replace(data, "linux_arm64", "linux_amd64", 1), data + "extra==2\n"} {
		write(path, invalid)
		if _, err := cfg.LoadBuildLock(p, "arm64", source); err == nil {
			t.Fatal("accepted a mismatched lock")
		}
	}
	write(path, data)
	for _, file := range inputs {
		write("bb_suites/"+file, "changed")
		if _, err := cfg.LoadBuildLock(p, "arm64", source); err == nil {
			t.Fatalf("did not detect change to %s", file)
		}
		write("bb_suites/"+file, "original")
	}
}

func TestBuildLockRequirements(t *testing.T) {
	const pkg = "[[packages]]\nname = 'example'\nversion = '1.2'\n"
	sha := strings.Repeat("a", 40)
	git := pkg + "vcs = { type = 'git', url = 'https://github.com/example/sample.git', commit-id = '" + sha + "', requested-revision = '" + sha + "' }\n"
	wheel := pkg + "wheels = [{hashes = {sha256 = '" + strings.Repeat("1", 64) + "'}}]\n"
	if got, err := buildLockRequirements([]byte(git), false); err != nil || !strings.HasSuffix(string(got), "@"+sha+"\n") {
		t.Fatalf("fixed revision: %s %v", got, err)
	}
	if got, err := buildLockRequirements([]byte(wheel), true); err != nil || !strings.HasPrefix(string(got), "# build example==1.2 --hash=sha256:") {
		t.Fatalf("hashed build package: %s %v", got, err)
	}
	for _, input := range []string{"", pkg, wheel + wheel, strings.Replace(git, "requested-revision = '"+sha, "requested-revision = 'main", 1)} {
		if _, err := buildLockRequirements([]byte(input), false); err == nil {
			t.Fatalf("accepted invalid resolution %q", input)
		}
	}
}

func TestBuildToolVersions(t *testing.T) {
	template, err := os.ReadFile(filepath.Base(BuildTemplate))
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ name, field, replacement, want string }{
		{"floating-uv", "  uv_version:", "  uv_version: latest #", "uv_version"},
		{"partial-python", "  python_version:", "  python_version: '3.99' #", "python_version"},
		{"wrong-major", "  python_version:", "  python_version: '2.7.18' #", "python_version"},
		{"host-conflict", "host_capability:", "host_capability:\n  python_host_anchor: '2.7'", "Python series"},
		{"product-conflict", "  - name: protenix", "  - name: protenix\n    product_python: '2.7'", "product_python"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			input := strings.Replace(string(template), tc.field, tc.replacement, 1)
			path := filepath.Join(t.TempDir(), "build.yaml")
			if err := os.WriteFile(path, []byte(input), 0600); err != nil {
				t.Fatal(err)
			}
			if _, err := LoadBuildConfig(path, false); err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("expected %q, got %v", tc.want, err)
			}
		})
	}
}

func TestBuildDeliveryRegistration(t *testing.T) {
	template, err := os.ReadFile(filepath.Base(BuildTemplate))
	if err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct{ name, rows, wantError string }{
		{"ordered", "  - {name: reader}\n  - {name: reporter, bundle_requires: [reader]}", ""},
		{"missing", "  - {name: reporter, bundle_requires: [missing]}", "bundle_requires"},
		{"self", "  - {name: reader, bundle_requires: [reader]}", "bundle_requires"},
		{"cycle", "  - {name: reader, bundle_requires: [reporter]}\n  - {name: reporter, bundle_requires: [reader]}", "bundle_requires"},
		{"typo", "  - {name: reader, bundle_require: [missing]}", "bundle_require"},
		{"foreign-set", "  - {name: reader, check_set: other.default}", "check_set"},
		{"empty-suffix", "  - {name: reader, check_set: reader.}", "check_set"},
		{"tool-directory", "  - {name: uv}", "invalid products"},
		{"prefix-collision", "  - {name: biobox}", "invalid products"},
		{"patch-path", "  - {name: reader, patches: [../other.patch]}", "invalid file"},
	} {
		t.Run(tc.name, func(t *testing.T) {
			input := strings.Replace(string(template), "\npaths:", "\n"+tc.rows+"\npaths:", 1)
			input = strings.Replace(input, "\nproducts:", "\n  - {name: extra, prefix: BB_X}\nproducts:", 1)
			file := filepath.Join(t.TempDir(), "delivery.yaml")
			if err := os.WriteFile(file, []byte(input), 0600); err != nil {
				t.Fatal(err)
			}
			cfg, err := LoadBuildConfig(file, false)
			if tc.wantError != "" {
				if err == nil || !strings.Contains(err.Error(), tc.wantError) {
					t.Fatalf("expected error containing %q, got %v", tc.wantError, err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			p := cfg.Products[len(cfg.Products)-1]
			if p.Name != "reporter" || p.SrcPath != "build_srcs/reporter" || p.SourceRef != "latest" ||
				p.InstallScript != "bb_suites/reporter/install_reporter.sh" || p.CheckSet != "" || len(p.Patches) != 0 ||
				cfg.SDKs[len(cfg.SDKs)-1] != (BuildSDK{Name: "extra", Prefix: "BB_X"}) {
				t.Fatal("unexpected defaults or ownership for added components")
			}
		})
	}
}
