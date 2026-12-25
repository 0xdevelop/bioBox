// Package bb_build 为预构建生成器与发布检查共享交付配置。
package bb_build

import (
	"bytes"
	"cmp"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"gopkg.in/yaml.v3"
)

const BuildTemplate = "bb_build/pre_build_config_template.yaml"
const BuildToolVersionsFile = "gen_runtime_versions.env"

type BuildConfig struct {
	Project struct {
		Name    string `yaml:"name"`
		Version string `yaml:"version"`
	} `yaml:"project"`
	RunMode string `yaml:"run_mode"`
	Target  struct {
		Goos   string `yaml:"goos"`
		Goarch string `yaml:"goarch"`
	} `yaml:"target"`
	HostCapability struct {
		CUDA                   string `yaml:"cuda"`
		UVVersion              string `yaml:"uv_version"`
		PythonVersion          string `yaml:"python_version"`
		PythonHostAnchor       string `yaml:"python_host_anchor"`
		NodeLTS                string `yaml:"node_lts"`
		ProductPythonMin       string `yaml:"product_python_min"`
		ProductPythonMax       string `yaml:"product_python_max"`
		ProductPythonPreferred string `yaml:"product_python_preferred"`
		TorchCUDAInPrefix      string `yaml:"torch_cuda_in_prefix"`
		Note                   string `yaml:"note"`
	} `yaml:"host_capability"`
	EnvStrategy     string         `yaml:"env_strategy"`
	EnvStrategyNote string         `yaml:"env_strategy_note"`
	SDKs            []BuildSDK     `yaml:"sdks"`
	Products        []BuildProduct `yaml:"products"`
	Paths           buildPaths     `yaml:"paths"`
	Delivery        string         `yaml:"delivery"`
	DeliveryNote    string         `yaml:"delivery_note"`
}

type BuildSDK struct {
	Name   string `yaml:"name"`
	Prefix string `yaml:"prefix"`
}

type BuildProduct struct {
	Name                 string   `yaml:"name"`
	BundleRequires       []string `yaml:"bundle_requires"`
	CheckSet             string   `yaml:"check_set"`
	Patches              []string `yaml:"patches"`
	SrcPath              string   `yaml:"src_path"`
	SourceRef            string   `yaml:"source_ref"`
	BuildSubdir          string   `yaml:"build_subdir"`
	EnvFile              string   `yaml:"env_file"`
	Wrapper              string   `yaml:"wrapper"`
	InstallScript        string   `yaml:"install_script"`
	RuntimePrepareScript string   `yaml:"runtime_prepare_script"`
	EnvPolicy            string   `yaml:"env_policy"`
	PinnedProtenixRef    string   `yaml:"pinned_protenix_ref"`
	TorchHint            string   `yaml:"torch_hint"`
	CLIName              string   `yaml:"cli_name"`
	WrapperName          string   `yaml:"wrapper_name"`
	ProductPython        string   `yaml:"product_python"`
}

type buildPaths struct {
	BuildRoot       string `yaml:"build_root"`
	UploadTmpDir    string `yaml:"upload_tmp_dir"`
	ExampleFilesDir string `yaml:"example_files_dir"`
	ScriptsDir      string `yaml:"scripts_dir"`
}

func LoadBuildConfig(path string, concrete bool) (*BuildConfig, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var cfg BuildConfig
	decoder := yaml.NewDecoder(bytes.NewReader(raw))
	decoder.KnownFields(true)
	if err := decoder.Decode(&cfg); err != nil {
		return nil, fmt.Errorf("parse %s: %w", path, err)
	}
	if err := cfg.validateBuild(concrete); err != nil {
		return nil, fmt.Errorf("%s: %w", path, err)
	}
	return &cfg, nil
}

func (p *BuildProduct) applyBuildDefaults(python string) {
	base := "bb_suites/" + p.Name + "/"
	p.SrcPath = cmp.Or(p.SrcPath, "build_srcs/"+p.Name)
	p.SourceRef = cmp.Or(p.SourceRef, "latest")
	p.BuildSubdir = cmp.Or(p.BuildSubdir, p.Name)
	p.EnvFile = cmp.Or(p.EnvFile, base+p.Name+".env")
	p.Wrapper = cmp.Or(p.Wrapper, base+p.Name+"-run")
	p.InstallScript = cmp.Or(p.InstallScript, base+"install_"+p.Name+".sh")
	p.RuntimePrepareScript = cmp.Or(p.RuntimePrepareScript, "scripts/suites/"+p.Name+"/prepare_runtime_"+p.Name+".sh")
	p.EnvPolicy = cmp.Or(p.EnvPolicy, "submodule")
	p.CLIName = cmp.Or(p.CLIName, p.Name)
	p.WrapperName = cmp.Or(p.WrapperName, p.Name+"-run")
	p.ProductPython = cmp.Or(p.ProductPython, python)
}

var buildNameRE = regexp.MustCompile(`^[a-z][a-z0-9_]*$`)
var buildToolVersionRE = regexp.MustCompile(`^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$`)

// 兼容已有系列字段。显式值与本包解释器不符时拒绝构建。
func (cfg *BuildConfig) validateBuildTools() error {
	h := &cfg.HostCapability
	if !buildToolVersionRE.MatchString(h.UVVersion) {
		return fmt.Errorf("host_capability.uv_version requires an exact version (x.y.z)")
	}
	if !buildToolVersionRE.MatchString(h.PythonVersion) || !strings.HasPrefix(h.PythonVersion, "3.") {
		return fmt.Errorf("host_capability.python_version requires an exact Python 3 version (3.y.z)")
	}
	series := h.PythonVersion[:strings.LastIndexByte(h.PythonVersion, '.')]
	for _, field := range []*string{&h.PythonHostAnchor, &h.ProductPythonMin, &h.ProductPythonMax, &h.ProductPythonPreferred} {
		if *field != "" && *field != series {
			return fmt.Errorf("host_capability Python series %q differs from python_version %s", *field, h.PythonVersion)
		}
		*field = series
	}
	return nil
}

// BuildToolVersions 供源码目录的只读检查使用，与交付包 BUILD_INFO.txt 的两个字段一致。
func (cfg *BuildConfig) BuildToolVersions() string {
	return "uv_version=" + cfg.HostCapability.UVVersion + "\npython_version=" + cfg.HostCapability.PythonVersion + "\n"
}

// LoadBuildTarget 校验目标配置和源码检查脚本使用的版本均与模板一致。
func (template *BuildConfig) LoadBuildTarget(path string) (*BuildConfig, error) {
	cfg, err := LoadBuildConfig(path, true)
	if err != nil {
		return nil, err
	}
	file := filepath.Join(filepath.Dir(BuildTemplate), BuildToolVersionsFile)
	data, err := os.ReadFile(file)
	if err != nil {
		return nil, fmt.Errorf("%w，请执行 bash scripts/gen_pre_build_config.sh all", err)
	}
	want := template.BuildToolVersions()
	var stale []string
	if cfg.BuildToolVersions() != want {
		stale = append(stale, path)
	}
	if string(data) != want {
		stale = append(stale, file)
	}
	if len(stale) != 0 {
		return nil, fmt.Errorf("%s 的工具版本与模板不符，请执行 bash scripts/gen_pre_build_config.sh all", strings.Join(stale, "、"))
	}
	return cfg, nil
}

// LoadBuildSDKs 只读取 C 归档的名称和符号前缀，独立构建不依赖运行时配置。
func LoadBuildSDKs() ([]BuildSDK, error) {
	raw, err := os.ReadFile(BuildTemplate)
	if err != nil {
		return nil, err
	}
	var catalog struct {
		SDKs []BuildSDK `yaml:"sdks"`
	}
	if err := yaml.Unmarshal(raw, &catalog); err != nil {
		return nil, err
	}
	return catalog.SDKs, validateBuildSDKs(catalog.SDKs)
}

func validateBuildSDKs(items []BuildSDK) error {
	prefixRE := regexp.MustCompile(`^[A-Z][A-Z0-9_]*$`)
	sdks, prefixes := map[string]bool{}, map[string]bool{}
	for _, sdk := range items {
		if !buildNameRE.MatchString(sdk.Name) || !prefixRE.MatchString(sdk.Prefix) || sdks[sdk.Name] || prefixes[sdk.Prefix] {
			return fmt.Errorf("invalid or duplicate SDK name/prefix: %q %q", sdk.Name, sdk.Prefix)
		}
		sdks[sdk.Name], prefixes[sdk.Prefix] = true, true
	}
	if !sdks["client"] || !sdks["server"] {
		return fmt.Errorf("sdks must include both client and server")
	}
	return nil
}

func (cfg *BuildConfig) validateBuild(requireConcreteTarget bool) error {
	if cfg.Project.Name == "" {
		return fmt.Errorf("project.name required")
	}
	if cfg.Project.Version == "" {
		return fmt.Errorf("project.version required")
	}
	if cfg.RunMode == "" {
		return fmt.Errorf("run_mode required")
	}
	switch cfg.RunMode {
	case "release", "test", "debug":
	default:
		return fmt.Errorf("run_mode must be release|test|debug, got %q", cfg.RunMode)
	}
	if cfg.EnvStrategy == "" {
		return fmt.Errorf("env_strategy required")
	}
	if cfg.HostCapability.CUDA != "13" || cfg.HostCapability.NodeLTS != "24" {
		return fmt.Errorf("runtime requires cuda=13 node_lts=24, got cuda=%q node=%q",
			cfg.HostCapability.CUDA, cfg.HostCapability.NodeLTS)
	}
	if err := cfg.validateBuildTools(); err != nil {
		return err
	}
	if cfg.Delivery != "" && cfg.Delivery != "zip" {
		return fmt.Errorf("delivery must be zip (no docker main path), got %q", cfg.Delivery)
	}
	if requireConcreteTarget {
		if cfg.Target.Goos == "" || strings.Contains(cfg.Target.Goos, "{{") {
			return fmt.Errorf("target.goos must be concrete")
		}
		if cfg.Target.Goarch == "" || strings.Contains(cfg.Target.Goarch, "{{") {
			return fmt.Errorf("target.goarch must be concrete")
		}
		if cfg.Target.Goos != "linux" {
			return fmt.Errorf("this stage only supports goos=linux, got %q", cfg.Target.Goos)
		}
		switch cfg.Target.Goarch {
		case "amd64", "arm64":
		default:
			return fmt.Errorf("this stage only supports goarch=amd64|arm64, got %q", cfg.Target.Goarch)
		}
	}
	if cfg.Paths.BuildRoot == "" || cfg.Paths.UploadTmpDir == "" {
		return fmt.Errorf("paths.build_root and paths.upload_tmp_dir required")
	}
	if err := validateBuildSDKs(cfg.SDKs); err != nil {
		return err
	}
	patchRE := regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.-]*\.patch$`)
	setRE := regexp.MustCompile(`^[a-z][a-z0-9_]*\.[a-zA-Z0-9_.-]+$`)
	seen := map[string]bool{}
	for i := range cfg.Products {
		p := &cfg.Products[i]
		// uv 是旧整合包保留的共享工具目录名，biobox 会与整合安装前缀 BIOBOX_PREFIX 同名。
		if !buildNameRE.MatchString(p.Name) || strings.HasPrefix(p.Name, "bb_sdk_") || p.Name == "uv" || p.Name == "biobox" {
			return fmt.Errorf("invalid products[%d].name %q", i, p.Name)
		}
		if seen[p.Name] {
			return fmt.Errorf("duplicate product name %q", p.Name)
		}
		// 打包按配置顺序执行。只允许引用前项，同时拒绝自依赖和环。
		for _, dep := range p.BundleRequires {
			if !seen[dep] {
				return fmt.Errorf("products[%s].bundle_requires: %q must be declared before %s", p.Name, dep, p.Name)
			}
		}
		seen[p.Name] = true
		for _, file := range p.Patches {
			if !patchRE.MatchString(file) {
				return fmt.Errorf("products[%s].patches: invalid file %q", p.Name, file)
			}
		}
		if (p.Name == "protenix" || p.Name == "pxdesign") && p.CheckSet == "" {
			return fmt.Errorf("products[%s].check_set required", p.Name)
		}
		if p.CheckSet != "" && (!setRE.MatchString(p.CheckSet) || !strings.HasPrefix(p.CheckSet, p.Name+".")) {
			return fmt.Errorf("products[%s].check_set invalid", p.Name)
		}
		p.applyBuildDefaults(cfg.HostCapability.PythonHostAnchor)
		if p.ProductPython != cfg.HostCapability.PythonHostAnchor {
			return fmt.Errorf("products[%s].product_python conflicts with python_version %s", p.Name, cfg.HostCapability.PythonVersion)
		}
		if p.SrcPath != "build_srcs/"+p.Name || p.BuildSubdir != p.Name {
			return fmt.Errorf("unexpected source or bundle path for %s", p.Name)
		}
		if p.SourceRef != "latest" && exec.Command("git", "check-ref-format", "refs/tags/"+p.SourceRef).Run() != nil {
			return fmt.Errorf("invalid source_ref for %s: %q", p.Name, p.SourceRef)
		}
		switch p.Name {
		case "protenix":
			if p.EnvPolicy != "submodule" {
				return fmt.Errorf("protenix.env_policy must be submodule")
			}
		case "pxdesign":
			if p.EnvPolicy != "pinned_protenix_v0_5_0_pxd" {
				return fmt.Errorf("pxdesign.env_policy must be pinned_protenix_v0_5_0_pxd")
			}
			if p.PinnedProtenixRef == "" {
				return fmt.Errorf("pxdesign.pinned_protenix_ref required")
			}
		}
	}
	if !seen["protenix"] || !seen["pxdesign"] {
		return fmt.Errorf("products must include both protenix and pxdesign")
	}
	return nil
}
