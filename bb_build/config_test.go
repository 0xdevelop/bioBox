package bb_build

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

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
