package bb_build

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/pelletier/go-toml/v2"
)

// buildLockHeader 将锁定结果绑定到套件、目标架构及影响解析的输入。上游源码由 gitlink 标识。
func (cfg *BuildConfig) buildLockHeader(p BuildProduct, arch, source string) ([]byte, error) {
	base := "bb_suites/" + p.Name + "/"
	files := []string{"bb_suites/tools.txt", "bb_suites/build.txt", base + "deps.in", base + "deps.txt"}
	for _, patch := range p.Patches {
		files = append(files, base+"patches/"+patch)
	}
	h := sha256.New()
	fmt.Fprintf(h, "%s\n%s\n%s\n", cfg.HostCapability.TorchCUDAInPrefix, p.TorchHint, p.PinnedProtenixRef)
	for _, file := range files {
		data, err := os.ReadFile(file)
		if err != nil {
			return nil, err
		}
		fmt.Fprintf(h, "%s %x\n", file, sha256.Sum256(data))
	}
	return fmt.Appendf(nil, "# %s linux_%s uv=%s python=%s\n# src_sha=%s\n# inputs_sha256=%x\n",
		p.Name, arch, cfg.HostCapability.UVVersion, cfg.HostCapability.PythonVersion, source, h.Sum(nil)), nil
}

func (p BuildProduct) BuildLockPath(arch string) string {
	return filepath.Join("bb_suites", p.Name, "locks", "linux_"+arch+".txt")
}

// LoadBuildLock 仅检查已提交的锁文件，不运行 uv、不更新版本。
func (cfg *BuildConfig) LoadBuildLock(p BuildProduct, arch, source string) ([]byte, error) {
	path := p.BuildLockPath(arch)
	header, err := cfg.buildLockHeader(p, arch, source)
	if err != nil {
		return nil, err
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	content, ok := bytes.CutPrefix(data, header)
	checksum, body, found := bytes.Cut(content, []byte("\n"))
	if !ok || !found || !bytes.HasPrefix(body, []byte("# build ")) ||
		!bytes.Contains(body, []byte(" --hash=sha256:")) ||
		!bytes.Equal(checksum, fmt.Appendf(nil, "# packages_sha256=%x", sha256.Sum256(body))) {
		return nil, fmt.Errorf("%s 与来源、构建输入或清单摘要不符，请核对改动后执行 bash scripts/gen_pre_build_config.sh locks", path)
	}
	return data, nil
}

// BuildSourceCommit 返回子模块检出的提交，拒绝空子模块回溯到父仓，以及未提交的依赖改动。
func (p BuildProduct) BuildSourceCommit() (string, error) {
	if _, err := os.Stat(filepath.Join(p.SrcPath, ".git")); err != nil {
		return "", err
	}
	if err := exec.Command("git", "-C", p.SrcPath, "diff", "--quiet", "HEAD", "--", "requirements.txt").Run(); err != nil {
		return "", fmt.Errorf("%s/requirements.txt 有未提交改动或无法读取", p.SrcPath)
	}
	src, err := exec.Command("git", "-C", p.SrcPath, "rev-parse", "--verify", "HEAD").Output()
	return strings.TrimSpace(string(src)), err
}

// uv 负责解析版本和目标平台。这里只把 PEP 751 中的候选文件摘要写成 uv pip 可读的要求。
type buildLockFile struct {
	Hashes struct{ SHA256 string }
}

type buildLockPackage struct {
	Name, Version string
	Wheels        []buildLockFile
	Sdist         buildLockFile
	VCS           struct {
		Type, URL string
		Commit    string `toml:"commit-id"`
		Revision  string `toml:"requested-revision"`
	}
}

var buildLockGitRE = regexp.MustCompile(`^https://github\.com/[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+\.git$`)
var buildLockPinRE = regexp.MustCompile(`^[a-z0-9][a-z0-9.-]*==[0-9a-zA-Z.+!_-]+$`)

func buildLockRequirements(data []byte, build bool) ([]byte, error) {
	var lock struct{ Packages []buildLockPackage }
	if err := toml.Unmarshal(data, &lock); err != nil {
		return nil, err
	}
	if len(lock.Packages) == 0 {
		return nil, fmt.Errorf("uv 未返回依赖")
	}
	var out bytes.Buffer
	seen := make(map[string]bool)
	for _, p := range lock.Packages {
		pin := p.Name + "==" + p.Version
		if seen[p.Name] || !buildLockPinRE.MatchString(pin) {
			return nil, fmt.Errorf("依赖重复或版本无效 %q", pin)
		}
		seen[p.Name] = true
		if v := p.VCS; v.Type != "" {
			if build || v.Type != "git" || !buildLockGitRE.MatchString(v.URL) || len(v.Commit) != 40 || v.Commit != v.Revision {
				return nil, fmt.Errorf("%s 必须固定 Git 源和完整提交", p.Name)
			}
			if _, err := hex.DecodeString(v.Commit); err != nil {
				return nil, err
			}
			fmt.Fprintf(&out, "# git %s @ git+%s@%s\n", p.Name, v.URL, v.Commit)
			continue
		}
		if build {
			out.WriteString("# build ")
		}
		out.WriteString(pin)
		files := p.Wheels
		if len(files) == 0 {
			files = []buildLockFile{p.Sdist}
		}
		for _, f := range files {
			sum, err := hex.DecodeString(f.Hashes.SHA256)
			if err != nil || len(sum) != sha256.Size {
				return nil, fmt.Errorf("%s 缺少可核验的分发文件 SHA-256", p.Name)
			}
			fmt.Fprintf(&out, " --hash=sha256:%x", sum)
		}
		if len(p.Wheels) == 0 {
			out.WriteString("  # sdist")
		}
		out.WriteByte('\n')
	}
	return out.Bytes(), nil
}

func (cfg *BuildConfig) compileBuildLock(cpu string, inputs ...string) ([]byte, error) {
	args := []string{"--no-config", "pip", "compile", "--python-version", cfg.HostCapability.PythonVersion,
		"--python-platform", cpu + "-manylinux_2_39", "--generate-hashes", "--format", "pylock.toml",
		"--index-url", "https://pypi.org/simple"}
	build := len(inputs) == 0
	if build {
		inputs = []string{"bb_suites/build.txt"}
	} else {
		args = append(args, "--extra-index-url", "https://download.pytorch.org/whl/"+cfg.HostCapability.TorchCUDAInPrefix, "--index-strategy", "unsafe-best-match")
	}
	cmd := exec.Command("uv", append(args, inputs...)...)
	// --no-config 不屏蔽环境变量。排除开发机私有索引、覆盖文件和已激活的虚拟环境。
	for _, entry := range os.Environ() {
		key, _, _ := strings.Cut(entry, "=")
		switch key {
		case "VIRTUAL_ENV", "CONDA_PREFIX", "PYTHONPATH", "PYTHONHOME":
			continue
		case "UV_CACHE_DIR", "UV_OFFLINE", "UV_PYTHON_DOWNLOADS", "UV_NO_PROGRESS":
		default:
			if strings.HasPrefix(key, "UV_") {
				continue
			}
		}
		cmd.Env = append(cmd.Env, entry)
	}
	cmd.Stderr = os.Stderr
	data, err := cmd.Output()
	if err != nil {
		return nil, err
	}
	return buildLockRequirements(data, build)
}

// GenerateBuildLocks 仅在显式更新时解析。所有目标解析成功后再逐文件原子替换。
func (cfg *BuildConfig) GenerateBuildLocks() error {
	version, err := exec.Command("uv", "--version").Output()
	if err != nil || !strings.HasPrefix(strings.TrimSpace(string(version))+" ", "uv "+cfg.HostCapability.UVVersion+" ") {
		return fmt.Errorf("更新依赖清单需要 uv %s", cfg.HostCapability.UVVersion)
	}
	dir, err := os.MkdirTemp("tmp", "build-locks-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	pending := make(map[string]string)
	for _, target := range []struct{ arch, cpu string }{{"amd64", "x86_64"}, {"arm64", "aarch64"}} {
		build, err := cfg.compileBuildLock(target.cpu)
		if err != nil {
			return fmt.Errorf("%s 隔离构建依赖: %w", target.arch, err)
		}
		for _, p := range cfg.Products {
			source, err := p.BuildSourceCommit()
			if err != nil {
				return err
			}
			header, err := cfg.buildLockHeader(p, target.arch, source)
			if err != nil {
				return err
			}
			base := "bb_suites/" + p.Name + "/"
			deps, err := cfg.compileBuildLock(target.cpu, "--overrides", base+"deps.txt",
				"bb_suites/tools.txt", base+"deps.in", p.SrcPath+"/requirements.txt")
			if err != nil {
				return fmt.Errorf("%s %s: %w", p.Name, target.arch, err)
			}
			body := append(bytes.Clone(build), deps...)
			if p.TorchHint != "" && (!strings.HasSuffix(p.TorchHint, "+"+cfg.HostCapability.TorchCUDAInPrefix) ||
				!bytes.Contains(body, []byte("\ntorch=="+p.TorchHint+" "))) {
				return fmt.Errorf("%s %s 的 torch_hint、CUDA 索引与实际解析版本不一致", p.Name, target.arch)
			}
			header = fmt.Appendf(header, "# packages_sha256=%x\n", sha256.Sum256(body))
			path := p.BuildLockPath(target.arch)
			tmp := filepath.Join(dir, p.Name+"-"+target.arch)
			if err := os.WriteFile(tmp, append(header, body...), 0644); err != nil {
				return err
			}
			pending[path] = tmp
		}
	}
	for path, tmp := range pending {
		if err := os.MkdirAll(filepath.Dir(path), 0755); err != nil {
			return err
		}
		if err := os.Rename(tmp, path); err != nil {
			return err
		}
		fmt.Println("[gen_pre_build_config] wrote", path)
	}
	return nil
}
