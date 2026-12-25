//go:build ignore

package main

import (
	"crypto/sha256"
	"flag"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/0xdevelop/bioBox/bb_build"
)

func main() {
	locks := flag.Bool("locks", false, "显式解析并更新所有套件的两架构依赖清单")
	pack := flag.Bool("pack", false, "导出时核对当前检出的依赖清单")
	validatePath := flag.String("validate", "", "校验已有 gen yaml 路径")
	exportPath := flag.String("export", "", "导出 shell 变量（供 build.sh source）")
	sources := flag.Bool("sources", false, "从模板读取各子模块的同步目标")
	sdks := flag.Bool("sdks", false, "从模板读取独立 C SDK 名称和符号前缀")
	output := flag.String("output", "", "指定 -target 生成路径，供同步前比较")
	target := flag.String("target", "", "生成目标：linux_amd64 或 linux_arm64")
	flag.Parse()

	root, err := os.Getwd()
	if err != nil {
		fail(err.Error())
	}

	if *sdks {
		items, err := bb_build.LoadBuildSDKs()
		if err != nil {
			fail(err.Error())
		}
		for _, sdk := range items {
			fmt.Printf("%s\t%s\n", sdk.Name, sdk.Prefix)
		}
		return
	}
	template, err := bb_build.LoadBuildConfig(bb_build.BuildTemplate, false)
	if err != nil {
		fail(err.Error())
	}
	switch {
	case *locks:
		if err := template.GenerateBuildLocks(); err != nil {
			fail(err.Error())
		}
	case *sources:
		for _, p := range template.Products {
			fmt.Printf("%s\t%s\t%s\n", p.Name, p.SrcPath, p.SourceRef)
		}
	case *validatePath != "":
		cfg, err := template.LoadBuildTarget(*validatePath)
		if err != nil {
			fail(err.Error())
		}
		fmt.Printf("[gen_pre_build_config] ok validate %s (%s/%s, %d products)\n",
			*validatePath, cfg.Target.Goos, cfg.Target.Goarch, len(cfg.Products))
	case *exportPath != "":
		cfg, err := template.LoadBuildTarget(*exportPath)
		if err != nil {
			fail(err.Error())
		}
		if *pack {
			for _, product := range cfg.Products {
				sha, err := product.BuildSourceCommit()
				if err != nil {
					fail(err.Error())
				}
				data, err := cfg.LoadBuildLock(product, cfg.Target.Goarch, sha)
				if err != nil {
					fail(err.Error())
				}
				fmt.Printf("PRODUCT_%s_LOCK_SHA256='%x'\n", strings.ToUpper(product.Name), sha256.Sum256(data))
			}
		}
		printExport(cfg)
	case *target != "":
		goos, goarch, outName, err := parseTarget(*target)
		if err != nil {
			fail(err.Error())
		}
		outPath := filepath.Join(root, outName)
		if *output != "" {
			outPath = *output
		}
		if err := generateFromTemplate(root, goos, goarch, outPath); err != nil {
			fail(err.Error())
		}
		cfg, err := bb_build.LoadBuildConfig(outPath, true)
		if err != nil {
			fail(err.Error())
		}
		if err := os.WriteFile(filepath.Join(filepath.Dir(outPath), bb_build.BuildToolVersionsFile), []byte(cfg.BuildToolVersions()), 0644); err != nil {
			fail(err.Error())
		}
		fmt.Printf("[gen_pre_build_config] wrote %s (%s/%s)\n", outName, goos, goarch)
	default:
		fmt.Fprintf(os.Stderr, "usage:\n")
		fmt.Fprintf(os.Stderr, "  go run scripts/gen_pre_build_config.go -sources|-sdks|-locks\n")
		fmt.Fprintf(os.Stderr, "  go run scripts/gen_pre_build_config.go -target linux_amd64|linux_arm64\n")
		fmt.Fprintf(os.Stderr, "  go run scripts/gen_pre_build_config.go -validate bb_build/gen_pre_build_config_linux_amd64.yaml\n")
		fmt.Fprintf(os.Stderr, "  go run scripts/gen_pre_build_config.go -export bb_build/gen_pre_build_config_linux_amd64.yaml\n")
		os.Exit(2)
	}
}

func parseTarget(t string) (goos, goarch, outName string, err error) {
	switch t {
	case "linux_amd64":
		return "linux", "amd64", "bb_build/gen_pre_build_config_linux_amd64.yaml", nil
	case "linux_arm64":
		return "linux", "arm64", "bb_build/gen_pre_build_config_linux_arm64.yaml", nil
	default:
		return "", "", "", fmt.Errorf("unsupported target %q (want linux_amd64|linux_arm64)", t)
	}
}

func generateFromTemplate(root, goos, goarch, outPath string) error {
	raw, err := os.ReadFile(filepath.Join(root, bb_build.BuildTemplate))
	if err != nil {
		return err
	}
	text := string(raw)
	text = strings.ReplaceAll(text, "{{GOOS}}", goos)
	text = strings.ReplaceAll(text, "{{GOARCH}}", goarch)
	lines := strings.Split(text, "\n")
	start := 0
	for start < len(lines) {
		trim := strings.TrimSpace(lines[start])
		if trim == "" || strings.HasPrefix(trim, "#") {
			start++
			continue
		}
		break
	}
	body := strings.Join(lines[start:], "\n")
	return os.WriteFile(outPath, []byte(body), 0o644)
}

func printExport(cfg *bb_build.BuildConfig) {
	escape := func(s string) string {
		return strings.ReplaceAll(s, `'`, `'"'"'`)
	}
	fmt.Printf("PROJECT_NAME='%s'\n", escape(cfg.Project.Name))
	fmt.Printf("PROJECT_VERSION='%s'\n", escape(cfg.Project.Version))
	fmt.Printf("RUN_MODE='%s'\n", escape(cfg.RunMode))
	fmt.Printf("GOOS_TARGET='%s'\n", escape(cfg.Target.Goos))
	fmt.Printf("GOARCH_TARGET='%s'\n", escape(cfg.Target.Goarch))
	fmt.Printf("ENV_STRATEGY='%s'\n", escape(cfg.EnvStrategy))
	fmt.Printf("HOST_CUDA='%s'\n", escape(cfg.HostCapability.CUDA))
	fmt.Printf("BB_HOST_UV_PIN='%s'\n", escape(cfg.HostCapability.UVVersion))
	fmt.Printf("BB_HOST_PYTHON_PIN='%s'\n", escape(cfg.HostCapability.PythonVersion))
	fmt.Printf("HOST_PYTHON_ANCHOR='%s'\n", escape(cfg.HostCapability.PythonHostAnchor))
	fmt.Printf("HOST_NODE_LTS='%s'\n", escape(cfg.HostCapability.NodeLTS))
	fmt.Printf("PRODUCT_PYTHON_MIN='%s'\n", escape(cfg.HostCapability.ProductPythonMin))
	fmt.Printf("PRODUCT_PYTHON_MAX='%s'\n", escape(cfg.HostCapability.ProductPythonMax))
	fmt.Printf("BUILD_ROOT='%s'\n", escape(cfg.Paths.BuildRoot))
	fmt.Printf("UPLOAD_TMP_DIR='%s'\n", escape(cfg.Paths.UploadTmpDir))
	fmt.Printf("DELIVERY='%s'\n", escape(cfg.Delivery))
	var sdks []string
	for _, sdk := range cfg.SDKs {
		sdks = append(sdks, sdk.Name)
	}
	fmt.Printf("SDK_NAMES='%s'\n", strings.Join(sdks, " "))
	names := make([]string, 0, len(cfg.Products))
	for _, p := range cfg.Products {
		names = append(names, p.Name)
		prefix := strings.ToUpper(strings.ReplaceAll(p.Name, "-", "_"))
		fmt.Printf("PRODUCT_%s_SRC='%s'\n", prefix, escape(p.SrcPath))
		fmt.Printf("PRODUCT_%s_SOURCE_REF='%s'\n", prefix, escape(p.SourceRef))
		fmt.Printf("PRODUCT_%s_PATCHES='%s'\n", prefix, strings.Join(p.Patches, " "))
		fmt.Printf("PRODUCT_%s_CHECK_SET='%s'\n", prefix, p.CheckSet)
		fmt.Printf("PRODUCT_%s_BUILD_SUBDIR='%s'\n", prefix, escape(p.BuildSubdir))
		fmt.Printf("PRODUCT_%s_ENV='%s'\n", prefix, escape(p.EnvFile))
		fmt.Printf("PRODUCT_%s_WRAPPER='%s'\n", prefix, escape(p.Wrapper))
		fmt.Printf("PRODUCT_%s_INSTALL='%s'\n", prefix, escape(p.InstallScript))
		fmt.Printf("PRODUCT_%s_RUNTIME_PREPARE='%s'\n", prefix, escape(p.RuntimePrepareScript))
		fmt.Printf("PRODUCT_%s_ENV_POLICY='%s'\n", prefix, escape(p.EnvPolicy))
		fmt.Printf("PRODUCT_%s_CLI='%s'\n", prefix, escape(p.CLIName))
		fmt.Printf("PRODUCT_%s_WRAPPER_NAME='%s'\n", prefix, escape(p.WrapperName))
		fmt.Printf("PRODUCT_%s_PRODUCT_PYTHON='%s'\n", prefix, escape(p.ProductPython))
		fmt.Printf("PRODUCT_%s_PINNED_PROTENIX_REF='%s'\n", prefix, escape(p.PinnedProtenixRef))
		fmt.Printf("PRODUCT_%s_TORCH_HINT='%s'\n", prefix, escape(p.TorchHint))
	}
	fmt.Printf("PRODUCT_NAMES='%s'\n", escape(strings.Join(names, " ")))
}

func fail(msg string) {
	fmt.Fprintf(os.Stderr, "[gen_pre_build_config] %s\n", msg)
	os.Exit(1)
}
