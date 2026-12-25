package bb_runtime_resource

import (
	"bufio"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strings"
)

type runtimeCodeFile struct{ kind, location, path, digest string }

// 同一份源码摘要用于发布和安装后复核。source 保留在源码目录，site 随包交付后
// 安装到 site-packages，dependency 仅在安装外部依赖后出现。摘要不代表资源文件。
var inspectedCode = []runtimeCodeFile{
	{"protenix", "site", "runner/inference.py", "9cf94eb80124056e827ad839fdc78c432955d9108c3ad08dfe813a420fde25e3"},
	{"protenix", "site", "runner/batch_inference.py", "c28ae66131f97d7bcdd16c71ab55f4f2afd3f05fecccd0b152754459efba268c"},
	{"protenix", "site", "protenix/web_service/colab_request_parser.py", "cc22484679a3a95e20af30f2154f64a974faae7ef375de2f7801f076596acb6d"},
	{"pxdesign", "source", "pxdesign/utils/infer.py", "de07913dfdc266bdca6b9641ec1617536567064f401a031e078200caac9a44ff"},
	{"pxdesign", "source", "pxdesign/runner/pipeline.py", "ab7916051254fdc1915440c187b3a8d74c900387df01a4e8f8e08970a73e9a82"},
	{"pxdesign", "source", "pxdesign/runner/cli.py", "274f816bb6b21346a9085c15af8b6b2d64fffccee5d39c64b79e0b2c9207d74c"},
	{"pxdesign", "source", "pxdesign/configs/configs_infer.py", "5b082f9e3ceacdaf31c8b28d81234213a264148b75fc0c50dffb719489a50bb2"},
	{"pxdesign", "source", "pxdesign/configs/configs_data.py", "335bb3f0e15776d94259c6cc1c8968db7b2626a573450caae476d7f09d3d9e3b"},
	{"pxdesign", "dependency", "pxdbench/tools/ptx/ptx_utils.py", "8f9b53b3b85a3f0394a90fa575048c4f1a638be6d63414cf7909c9904b2c57d0"},
	{"pxdesign", "dependency", "pxdbench/pxd_configs/eval.py", "9a07e3c4c1b5cc39d061ccaf23b344abc664df9b1e1ae42291df8262bf843184"},
	{"pxdesign", "dependency", "pxdbench/globals.py", "845c381e398059afcc4faf29b483889c0afcce079d4a59d4357d8add0c993fb8"},
	{"pxdesign", "dependency", "colabdesign/mpnn/model.py", "301fb7186c3f5c5a2914a0cd57ef4aea64d5d47b9d2e8be6a9a82e8c5842a8dd"},
	{"pxdesign", "dependency", "colabdesign/af/model.py", "d0e7aa65e491f6744e4e8ef26f01a88bc731855f773e68bc3a0ca46cc29e1758"},
	{"pxdesign", "dependency", "colabdesign/af/alphafold/model/data.py", "e532dab64bff98280611f1dc152ee72c556a992abebc778db1c881560cc70936"},
}

func runtimeBuildInfoValue(release, name string) (string, bool, error) {
	file, err := os.Open(filepath.Join(release, "BUILD_INFO.txt"))
	if os.IsNotExist(err) {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	defer file.Close()
	var result string
	var found bool
	scanner := bufio.NewScanner(file)
	for scanner.Scan() {
		key, value, ok := strings.Cut(strings.TrimSpace(scanner.Text()), "=")
		if ok && strings.TrimSpace(key) == name {
			if found {
				return "", false, fmt.Errorf("%w: duplicate %s in BUILD_INFO.txt", ErrUnsupported, name)
			}
			result, found = strings.TrimSpace(value), true
		}
	}
	if err := scanner.Err(); err != nil {
		return "", false, err
	}
	return result, found, nil
}

var runtimePythonVersionRE = regexp.MustCompile(`^(3\.(?:0|[1-9][0-9]*))\.(?:0|[1-9][0-9]*)$`)
var runtimePythonDirRE = regexp.MustCompile(`^python3\.(?:0|[1-9][0-9]*)$`)

// runtimePythonSite 只读目标版本目录。旧安装无版本记录时只接受唯一的 Python 库目录。
func runtimePythonSite(release string) (string, error) {
	version, found, err := runtimeBuildInfoValue(release, "python_version")
	if err != nil {
		return "", err
	}
	lib := filepath.Join(release, "venv", "lib")
	var dir string
	if found {
		parts := runtimePythonVersionRE.FindStringSubmatch(version)
		if parts == nil {
			return "", fmt.Errorf("%w: invalid python_version in BUILD_INFO.txt", ErrUnsupported)
		}
		dir = "python" + parts[1]
	} else {
		if _, recorded, err := runtimeBuildInfoValue(release, "uv_version"); err != nil {
			return "", err
		} else if recorded {
			return "", fmt.Errorf("%w: missing python_version in BUILD_INFO.txt", ErrUnsupported)
		}
		entries, err := os.ReadDir(lib)
		if err != nil {
			return "", fmt.Errorf("%w: cannot read Python library directory", ErrUnsupported)
		}
		for _, entry := range entries {
			if !entry.IsDir() || !runtimePythonDirRE.MatchString(entry.Name()) {
				continue
			}
			if dir != "" {
				return "", fmt.Errorf("%w: multiple Python versions without python_version", ErrUnsupported)
			}
			dir = entry.Name()
		}
		if dir == "" {
			return "", fmt.Errorf("%w: Python library directory missing", ErrUnsupported)
		}
	}
	site := filepath.Join(lib, dir, "site-packages")
	if info, err := os.Stat(site); err != nil || !info.IsDir() {
		return "", fmt.Errorf("%w: %s/site-packages missing", ErrUnsupported, dir)
	}
	return site, nil
}

func isFullCommitSHA(value string) bool {
	return isHex(value, 40)
}

func isHex(value string, length int) bool {
	if len(value) != length {
		return false
	}
	for _, r := range value {
		if !(r >= '0' && r <= '9') && !(r >= 'a' && r <= 'f') && !(r >= 'A' && r <= 'F') {
			return false
		}
	}
	return true
}

// pxdesignSourceRoot follows the source revision recorded with the installed
// runtime. A legacy install without BUILD_INFO is accepted only when exactly
// one revision directory exists, so validation never guesses between versions.
func pxdesignSourceRoot(release string) (string, error) {
	sha, found, err := runtimeBuildInfoValue(release, "src_sha")
	if err != nil {
		return "", err
	}
	sourceParent := filepath.Join(release, "src")
	if found {
		if !isFullCommitSHA(sha) {
			return "", fmt.Errorf("%w: invalid PXDesign src_sha in BUILD_INFO.txt", ErrUnsupported)
		}
		candidate := filepath.Join(sourceParent, "pxdesign-"+strings.ToLower(sha[:12]))
		info, statErr := os.Stat(candidate)
		if statErr != nil {
			return "", fmt.Errorf("%w: PXDesign source for src_sha %s is missing", ErrUnsupported, sha)
		}
		if !info.IsDir() {
			return "", fmt.Errorf("%w: PXDesign source for src_sha %s is not a directory", ErrUnsupported, sha)
		}
		return candidate, nil
	}

	entries, readErr := os.ReadDir(sourceParent)
	if os.IsNotExist(readErr) {
		return "", fmt.Errorf("%w: PXDesign source directory and BUILD_INFO.txt are missing", ErrUnsupported)
	}
	if readErr != nil {
		return "", readErr
	}
	var candidates []string
	for _, entry := range entries {
		name := entry.Name()
		if !entry.IsDir() || !strings.HasPrefix(name, "pxdesign-") || !isHex(name[len("pxdesign-"):], 12) {
			continue
		}
		candidates = append(candidates, filepath.Join(sourceParent, name))
	}
	if len(candidates) == 1 {
		return candidates[0], nil
	}
	if len(candidates) == 0 {
		return "", fmt.Errorf("%w: PXDesign source revision is not recorded", ErrUnsupported)
	}
	return "", fmt.Errorf("%w: multiple PXDesign source revisions exist without BUILD_INFO.txt", ErrUnsupported)
}

func (file runtimeCodeFile) matches(data []byte) bool {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:]) == file.digest
}

// ValidateBundledCode 从套件源码根目录按相对路径读包内文件，缺失或摘要变化时拒绝交付。
func ValidateBundledCode(kind string, readFile func(string) ([]byte, error)) error {
	for _, file := range inspectedCode {
		if file.kind != kind || file.location == "dependency" {
			continue
		}
		data, err := readFile(file.path)
		if err != nil {
			return fmt.Errorf("%s: %w", file.path, err)
		}
		if !file.matches(data) {
			return fmt.Errorf("bundled source differs from inspected runtime code: %s", file.path)
		}
	}
	return nil
}

// runtimeInstalledRelease 只在没有安装标记和 current 的开发目录使用平铺布局。
func runtimeInstalledRelease(kind, prefix, root string) (string, error) {
	marker := filepath.Join(prefix, ".installed_by")
	target, err := os.Readlink(filepath.Join(prefix, "current"))
	if os.IsNotExist(err) {
		if _, markErr := os.Lstat(marker); os.IsNotExist(markErr) {
			return prefix, nil
		}
	}
	name := filepath.Base(target)
	if err != nil || strings.HasPrefix(name, ".") || target != filepath.Join("releases", name) {
		return "", fmt.Errorf("%w: invalid current release", ErrUnsupported)
	}
	if fi, err := os.Lstat(marker); err != nil || !fi.Mode().IsRegular() {
		return "", fmt.Errorf("%w: missing runtime marker", ErrUnsupported)
	}
	if owner, err := os.ReadFile(marker); err != nil || strings.TrimRight(string(owner), "\n") != kind {
		return "", fmt.Errorf("%w: runtime marker mismatch", ErrUnsupported)
	}
	release := filepath.Join(prefix, target)
	for _, dir := range []string{filepath.Dir(release), release} {
		if fi, err := os.Lstat(dir); err != nil || !fi.IsDir() {
			return "", fmt.Errorf("%w: missing or redirected release directory", ErrUnsupported)
		}
	}
	meta := filepath.Join(release, "BUILD_INFO.txt")
	if fi, err := os.Lstat(meta); !os.IsNotExist(err) && (err != nil || !fi.Mode().IsRegular()) {
		return "", fmt.Errorf("%w: invalid runtime metadata", ErrUnsupported)
	}
	scope, recorded, err := runtimeBuildInfoValue(release, "uv_scope")
	if err != nil || (recorded && scope != "release") {
		return "", fmt.Errorf("%w: invalid uv_scope", ErrUnsupported)
	}
	// 仅旧整合安装可使用本实例的共享工具。新版缺工具时禁止降级。
	tools := filepath.Join(release, "runtime", "uv")
	if _, err := os.Lstat(filepath.Dir(tools)); !recorded && os.IsNotExist(err) {
		if app, err := filepath.EvalSymlinks(root); err == nil && prefix == filepath.Join(app, "runtime", kind) {
			tools = filepath.Join(app, "runtime", "uv")
		}
	}
	bin := filepath.Join(release, "venv", "bin")
	managed := filepath.Join(tools, "python")
	for _, dir := range []string{filepath.Dir(bin), bin, filepath.Dir(tools), tools, managed} {
		if fi, err := os.Lstat(dir); err != nil || !fi.IsDir() {
			return "", fmt.Errorf("%w: missing or redirected Python directory", ErrUnsupported)
		}
	}
	// 与 bb_host_check_tool_paths 一致，查询时无需补装工具或创建缓存。
	for _, entry := range []string{"uv", "bin", "bin/uv", "cache"} {
		fi, err := os.Lstat(filepath.Join(tools, entry))
		if !os.IsNotExist(err) && (err != nil || fi.Mode()&os.ModeSymlink != 0) {
			return "", fmt.Errorf("%w: invalid runtime tool path", ErrUnsupported)
		}
	}
	python, err := filepath.EvalSymlinks(filepath.Join(bin, "python"))
	if err != nil || !strings.HasPrefix(python, managed+string(filepath.Separator)) {
		return "", fmt.Errorf("%w: interpreter outside managed Python directory", ErrUnsupported)
	}
	return release, nil
}

func ValidateInstalled(kind, binary, root string) error {
	if filepath.Base(binary) != kind+"-run" {
		return nil
	}
	prefix, err := RuntimeRoot(binary, root)
	if err != nil {
		return err
	}
	release, err := runtimeInstalledRelease(kind, prefix, root)
	if err != nil {
		return err
	}
	for _, entry := range []string{"python", kind} {
		if _, err := exec.LookPath(filepath.Join(release, "venv/bin", entry)); err != nil {
			return fmt.Errorf("%w: missing or non-executable runtime entry: %s", ErrUnsupported, entry)
		}
	}
	site, err := runtimePythonSite(release)
	if err != nil {
		return err
	}
	source := ""
	if kind == "pxdesign" {
		source, err = pxdesignSourceRoot(release)
		if err != nil {
			return err
		}
	}
	for _, f := range inspectedCode {
		if f.kind != kind {
			continue
		}
		base := site
		if f.location == "source" {
			base = source
		}
		data, err := os.ReadFile(filepath.Join(base, f.path))
		if err != nil {
			return fmt.Errorf("%w: inspected runtime code missing: %s", ErrUnsupported, f.path)
		}
		if !f.matches(data) {
			return fmt.Errorf("%w: runtime revision differs: %s", ErrUnsupported, f.path)
		}
	}
	return nil
}
