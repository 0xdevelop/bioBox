//go:build ignore

package main

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"debug/buildinfo"
	"debug/elf"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"reflect"
	"regexp"
	"runtime"
	"sort"
	"strings"
	"time"

	"github.com/0xdevelop/bioBox/bb_build"
	"github.com/0xdevelop/bioBox/bb_custom_cmd/bb_user_unit"
	"github.com/0xdevelop/bioBox/bb_runtime_resource"
	"gopkg.in/yaml.v3"
)

type asset struct {
	Name   string `json:"name"`
	Bytes  int64  `json:"bytes"`
	SHA256 string `json:"sha256"`
}
type manifest struct {
	Schema       int     `json:"schema"`
	Version      string  `json:"version"`
	Commit       string  `json:"commit"`
	Architecture string  `json:"architecture"`
	NativeHost   string  `json:"native_host,omitempty"`
	Assets       []asset `json:"assets"`
}

var arches = []string{"amd64", "arm64"}
var bbReleaseConfig *bb_build.BuildConfig
var bbReleaseModes = []string{"release", "test"}

const bbReleasePattern = "bioBox_*.zip"

var versionRE = regexp.MustCompile(`^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$`)
var shaRE = regexp.MustCompile(`^[a-f0-9]{40}$`)

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "[release-assets]", err)
		os.Exit(1)
	}
}
func run(args []string) error {
	if len(args) == 0 {
		return errors.New("usage: go run scripts/gen_release_assets.go version|unit-binary|check-upload|arch|aggregate|verify|complete|uploaded|self-test [flags]")
	}
	var err error
	bbReleaseConfig, err = bb_build.LoadBuildConfig(bb_build.BuildTemplate, false)
	if err != nil {
		return err
	}
	if args[0] == "self-test" {
		if len(args) != 1 {
			return errors.New("self-test takes no arguments")
		}
		return selfTest()
	}
	fs := flag.NewFlagSet(args[0], flag.ContinueOnError)
	dir := fs.String("dir", "", "input asset directory")
	out := fs.String("out", "", "new empty staging directory")
	arch := fs.String("arch", "", "native architecture")
	commit := fs.String("commit", "", "expected full source commit")
	tag := fs.String("tag", "", "tag must equal configured project.version")
	remote := fs.String("remote", "", "uploaded asset name/size JSON")
	docs := fs.Bool("docs", false, "also require generated api docs and changelog to equal project.version")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	if fs.NArg() != 0 {
		return errors.New("unexpected arguments")
	}
	v, err := configuredVersion(".")
	if err != nil {
		return err
	}
	switch args[0] {
	case "unit-binary":
		if *dir == "" {
			return errors.New("unit-binary requires --dir pointing to the service bundle")
		}
		program, err := fileAsset(*dir, bbReleaseConfig.Project.Name, bb_user_unit.BBUserUnitCheckPrefixTarget)
		if err != nil {
			return err
		}
		_, err = fmt.Printf("user_unit_by_prefix_binary_sha256=%s\n", program.SHA256)
		return err
	case "version":
		if *tag != "" && *tag != v {
			return errors.New("tag does not equal configured project.version")
		}
		for _, arch := range arches {
			if _, err := bbReleaseConfig.LoadBuildTarget("bb_build/gen_pre_build_config_linux_" + arch + ".yaml"); err != nil {
				return err
			}
		}
		if err := checkVersionCarriers(".", v, *docs); err != nil {
			return err
		}
		fmt.Println(v)
		return nil
	case "uploaded":
		err := uploaded(*dir, *remote, v)
		if err == nil {
			fmt.Println("[release-assets] all public asset names/sizes PASS (not a remote content re-download)")
		}
		return err
	case "check-upload", "arch", "aggregate", "verify", "complete":
		if !shaRE.MatchString(*commit) {
			return errors.New("full lowercase source commit required")
		}
	default:
		return errors.New("unknown command")
	}
	switch args[0] {
	case "check-upload":
		if runtime.GOOS != "linux" || runtime.GOARCH != *arch {
			return errors.New("check-upload requires the matching native Linux runner")
		}
		return bbReleaseCheckUpload(*dir, *arch, v, *commit)
	case "arch":
		if runtime.GOOS != "linux" || runtime.GOARCH != *arch {
			return errors.New("arch staging requires a matching native Linux Go host")
		}
		return prepareArch(*dir, *out, *arch, v, *commit)
	case "complete":
		return completePublic(*dir, v, *commit)
	case "aggregate":
		if err := exactFiles(*dir, archFileNames(v)); err != nil {
			return err
		}
		m, err := collected(*dir, v, *commit)
		if err != nil {
			return err
		}
		if err = inspectAssets(*dir, m); err != nil {
			return err
		}
		if err = freshDir(*out); err != nil {
			return err
		}
		for _, n := range publicZipNames(v) {
			if err = copyFile(*dir, *out, n); err != nil {
				return err
			}
		}
		return writeComplete(*out, m)
	default:
		return verifyComplete(*dir, v, *commit)
	}
}
func nodeField(n *yaml.Node, k string) (*yaml.Node, error) {
	if n.Kind == yaml.DocumentNode && len(n.Content) == 1 {
		n = n.Content[0]
	}
	if n.Kind != yaml.MappingNode {
		return nil, errors.New("configuration mapping required")
	}
	var found *yaml.Node
	for i := 0; i < len(n.Content); i += 2 {
		if n.Content[i].Value == k {
			if found != nil {
				return nil, errors.New("duplicate configuration field")
			}
			found = n.Content[i+1]
		}
	}
	if found == nil {
		return nil, fmt.Errorf("missing configuration field %s", k)
	}
	return found, nil
}

var (
	projectVersionRE = regexp.MustCompile(`(ProjectVersion[[:space:]]*=[[:space:]]*")([^"]+)"`)
	readmeReleaseRE  = regexp.MustCompile(`当前正式版是 \[(v[0-9]+\.[0-9]+\.[0-9]+)\]\(https://github\.com/0xdevelop/bioBox/releases/tag/(v[0-9]+\.[0-9]+\.[0-9]+)\)`)
	apiDocVersionRE  = regexp.MustCompile(`从方法注册表生成（(v[0-9]+\.[0-9]+\.[0-9]+)，`)
)

func configuredVersion(root string) (string, error) {
	version := ""
	for _, f := range []string{"bb_build/pre_build_config_template.yaml", "bb_build/gen_pre_build_config_linux_amd64.yaml", "bb_build/gen_pre_build_config_linux_arm64.yaml"} {
		b, err := os.ReadFile(filepath.Join(root, f))
		if err != nil {
			return "", err
		}
		var n yaml.Node
		if err = yaml.Unmarshal(b, &n); err != nil {
			return "", err
		}
		p, err := nodeField(&n, "project")
		if err != nil {
			return "", err
		}
		v, err := nodeField(p, "version")
		if err != nil {
			return "", err
		}
		if v.Kind != yaml.ScalarNode || v.Tag != "!!str" || !versionRE.MatchString(v.Value) {
			return "", fmt.Errorf("invalid project.version in %s; require vX.Y.Z string", f)
		}
		if version != "" && version != v.Value {
			return "", errors.New("project.version differs across template/generated configs")
		}
		version = v.Value
	}
	return version, nil
}
func checkVersionCarriers(root, version string, docs bool) error {
	b, err := os.ReadFile(filepath.Join(root, "bb_config/config.go"))
	if err != nil {
		return err
	}
	m := projectVersionRE.FindAllSubmatch(b, -1)
	if len(m) != 1 {
		return fmt.Errorf("bb_config/config.go must declare ProjectVersion once, found %d", len(m))
	}
	if got := string(m[0][2]); got != version {
		return fmt.Errorf("bb_config/config.go ProjectVersion %s differs from project.version %s", got, version)
	}
	readme, err := os.ReadFile(filepath.Join(root, "README.md"))
	if err != nil {
		return err
	}
	links := readmeReleaseRE.FindAllSubmatch(readme, -1)
	if len(links) != 1 {
		return fmt.Errorf("README.md must state the current release once, found %d", len(links))
	}
	if label, link := string(links[0][1]), string(links[0][2]); label != version || link != version {
		return fmt.Errorf("README.md current release %s (link %s) differs from project.version %s", label, link, version)
	}
	if !docs {
		return nil
	}
	apiDoc, err := os.ReadFile(filepath.Join(root, "bb_docs/api_methods.md"))
	if err != nil {
		return err
	}
	first, _, _ := strings.Cut(string(apiDoc), "\n")
	d := apiDocVersionRE.FindStringSubmatch(first)
	if d == nil {
		return errors.New("bb_docs/api_methods.md header has no generated version")
	}
	if d[1] != version {
		return fmt.Errorf("bb_docs/api_methods.md version %s differs from project.version %s", d[1], version)
	}
	cl := filepath.Join("changelog", version+".md")
	log, err := os.ReadFile(filepath.Join(root, cl))
	if err != nil {
		return err
	}
	head, _, _ := strings.Cut(string(log), "\n")
	if head != "## "+version+" ChangeLog" {
		return fmt.Errorf("%s heading %q differs from project.version %s", cl, head, version)
	}
	return nil
}

func bbReleaseSuites() []string {
	var names []string
	for _, p := range bbReleaseConfig.Products {
		names = append(names, p.Name)
	}
	return names
}
func zipNames(v, a string) []string {
	var ns []string
	for _, p := range append(bbReleaseSuites(), "bioBox") {
		ns = append(ns, p+"_linux_"+a+"_release_"+v+".zip")
	}
	sort.Strings(ns)
	return ns
}
func archManifest(a string) string { return "manifest-linux_" + a + ".json" }
func archSums(a string) string     { return "SHA256SUMS-linux_" + a + ".txt" }
func archFileNames(v string) []string {
	var ns []string
	for _, a := range arches {
		ns = append(ns, zipNames(v, a)...)
		ns = append(ns, archManifest(a), archSums(a))
	}
	sort.Strings(ns)
	return ns
}

// 旧的离线 complete/verify 命令只处理 release。实际上传按单台 runner 和两种模式核对。
func publicZipNames(v string) []string {
	var ns []string
	for _, a := range arches {
		ns = append(ns, bbReleaseZipNames(a, "release", v)...)
	}
	sort.Strings(ns)
	return ns
}

func bbReleaseZipNames(arch, mode, version string) []string {
	t := bbReleaseTarget{arch: arch, mode: mode, version: version}
	names := []string{t.zipName("bioBox")}
	for _, sdk := range bbReleaseConfig.SDKs {
		names = append(names, t.zipName("bioBox_sdk_"+sdk.Name))
	}
	return names
}

func (t bbReleaseTarget) zipName(product string) string {
	return product + "_linux_" + t.arch + "_" + t.mode + "_" + t.version + ".zip"
}

func sdkDirName(kind string) string { return "bb_sdk_" + kind }

func completeNames(v string) []string { return append(publicZipNames(v), "SHA256SUMS") }
func freshDir(d string) error {
	if d == "" {
		return errors.New("empty output directory")
	}
	if err := os.MkdirAll(d, 0755); err != nil {
		return err
	}
	es, err := os.ReadDir(d)
	if err != nil {
		return err
	}
	if len(es) != 0 {
		return errors.New("output directory must be empty; refuse stale assets")
	}
	return nil
}
func exactFiles(d string, want []string) error {
	return bbReleaseInventory(d, want, "")
}
func bbReleaseInventory(d string, want []string, pattern string) error {
	if d == "" {
		return errors.New("empty asset directory")
	}
	es, err := os.ReadDir(d)
	if err != nil {
		return err
	}
	got := make([]string, 0, len(es))
	for _, e := range es {
		if pattern != "" {
			match, err := path.Match(pattern, e.Name())
			if err != nil {
				return err
			}
			if !match {
				continue
			}
		}
		if !e.Type().IsRegular() {
			return fmt.Errorf("%s is not a regular asset file", e.Name())
		}
		got = append(got, e.Name())
	}
	want = append([]string(nil), want...)
	sort.Strings(want)
	sort.Strings(got)
	if !reflect.DeepEqual(got, want) {
		return fmt.Errorf("incomplete or unexpected asset inventory: expected %v, got %v", want, got)
	}
	return nil
}

// 校验回调只按偏移读取，随后从同一个已打开文件的起点计算摘要。
func fileAsset(d, n string, checks ...func(io.ReaderAt) error) (asset, error) {
	f, err := os.Open(filepath.Join(d, n))
	if err != nil {
		return asset{}, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return asset{}, err
	}
	if !st.Mode().IsRegular() {
		return asset{}, errors.New("asset must be regular file")
	}
	for _, check := range checks {
		if err := check(f); err != nil {
			return asset{}, fmt.Errorf("%s: %w", n, err)
		}
	}
	h := sha256.New()
	size, err := io.Copy(h, f)
	if err != nil {
		return asset{}, err
	}
	return asset{n, size, hex.EncodeToString(h.Sum(nil))}, nil
}
func copyFile(src, dst, n string) error {
	in, err := os.Open(filepath.Join(src, n))
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.OpenFile(filepath.Join(dst, n), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	_, e := io.Copy(out, in)
	closeErr := out.Close()
	if e != nil {
		return e
	}
	return closeErr
}
func jsonBytes(m manifest) []byte { b, _ := json.MarshalIndent(m, "", "  "); return append(b, '\n') }
func writeJSON(d, n string, m manifest) error {
	return os.WriteFile(filepath.Join(d, n), jsonBytes(m), 0644)
}
func checksumBytes(d string, ns []string) ([]byte, error) {
	ns = append([]string(nil), ns...)
	sort.Strings(ns)
	var b strings.Builder
	for _, n := range ns {
		a, err := fileAsset(d, n)
		if err != nil {
			return nil, err
		}
		fmt.Fprintf(&b, "%s  %s\n", a.SHA256, n)
	}
	return []byte(b.String()), nil
}
func writeSums(d, n string, ns []string) error {
	b, e := checksumBytes(d, ns)
	if e != nil {
		return e
	}
	return os.WriteFile(filepath.Join(d, n), b, 0644)
}
func readManifest(d, n string) (manifest, error) {
	b, err := os.ReadFile(filepath.Join(d, n))
	if err != nil {
		return manifest{}, err
	}
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.DisallowUnknownFields()
	var m manifest
	if err = dec.Decode(&m); err != nil {
		return m, err
	}
	if dec.Decode(new(json.RawMessage)) != io.EOF {
		return m, errors.New("trailing manifest data")
	}
	return m, nil
}
func prepareArch(d, out, a, v, commit string) error {
	if a != "amd64" && a != "arm64" {
		return errors.New("unsupported architecture")
	}
	m := manifest{Schema: 1, Version: v, Commit: commit, Architecture: a, NativeHost: "linux/" + a}
	for _, n := range zipNames(v, a) {
		x, err := fileAsset(d, n)
		if err != nil {
			return err
		}
		m.Assets = append(m.Assets, x)
	}
	if err := inspectAssets(d, m); err != nil {
		return err
	}
	if err := freshDir(out); err != nil {
		return err
	}
	for _, x := range m.Assets {
		if err := copyFile(d, out, x.Name); err != nil {
			return err
		}
	}
	if err := writeJSON(out, archManifest(a), m); err != nil {
		return err
	}
	if err := writeSums(out, archSums(a), append(zipNames(v, a), archManifest(a))); err != nil {
		return err
	}
	fmt.Printf("[release-assets] staged three native linux/%s packages, manifest and checksums\n", a)
	return nil
}
func collected(d, v, commit string) (manifest, error) {
	all := manifest{Schema: 1, Version: v, Commit: commit, Architecture: "amd64+arm64"}
	for _, a := range arches {
		m, err := readManifest(d, archManifest(a))
		if err != nil {
			return all, err
		}
		if m.Schema != 1 || m.Version != v || m.Commit != commit || m.Architecture != a || m.NativeHost != "linux/"+a {
			return all, errors.New("architecture manifest metadata mismatch")
		}
		var expected []asset
		for _, n := range zipNames(v, a) {
			x, err := fileAsset(d, n)
			if err != nil {
				return all, err
			}
			expected = append(expected, x)
		}
		if !reflect.DeepEqual(m.Assets, expected) {
			return all, errors.New("package inventory, size or checksum mismatch")
		}
		sums, err := checksumBytes(d, append(zipNames(v, a), archManifest(a)))
		if err != nil {
			return all, err
		}
		actual, err := os.ReadFile(filepath.Join(d, archSums(a)))
		if err != nil {
			return all, err
		}
		if !bytes.Equal(sums, actual) {
			return all, errors.New("architecture checksum file mismatch")
		}
		all.Assets = append(all.Assets, m.Assets...)
	}
	sort.Slice(all.Assets, func(i, j int) bool { return all.Assets[i].Name < all.Assets[j].Name })
	return all, nil
}
func inspectAssets(d string, m manifest) error {
	for _, x := range m.Assets {
		a := ""
		p := ""
		for _, arch := range arches {
			for _, product := range append(bbReleaseSuites(), "bioBox") {
				if x.Name == product+"_linux_"+arch+"_release_"+m.Version+".zip" {
					a = arch
					p = product
				}
			}
		}
		if p == "" {
			return errors.New("unexpected package name")
		}
		target := bbReleaseTarget{arch: a, mode: "release", version: m.Version, commit: m.Commit}
		if err := target.inspectZip(filepath.Join(d, x.Name), p); err != nil {
			return fmt.Errorf("%s: %w", x.Name, err)
		}
	}
	return nil
}
func readEntry(f *zip.File, limit int64) ([]byte, error) {
	if f == nil {
		return nil, errors.New("required package member missing")
	}
	if f.UncompressedSize64 > uint64(limit) {
		return nil, errors.New("package member too large")
	}
	r, err := f.Open()
	if err != nil {
		return nil, err
	}
	defer r.Close()
	b, err := io.ReadAll(io.LimitReader(r, limit+1))
	if int64(len(b)) > limit {
		return nil, errors.New("package member exceeds limit")
	}
	return b, err
}

type bbReleaseTarget struct {
	arch, mode, version, commit string
	gitlinks                    map[string]string
}

func (t bbReleaseTarget) checkBI(b []byte, p string, extra map[string]string) error {
	fields := map[string]string{}
	for _, line := range strings.Split(strings.TrimSpace(string(b)), "\n") {
		k, val, ok := strings.Cut(line, "=")
		if !ok {
			return errors.New("invalid BUILD_INFO record")
		}
		if _, ok = fields[k]; ok {
			return errors.New("duplicate BUILD_INFO key")
		}
		if p == "bioBox" && strings.HasPrefix(k, "check_set.") {
			if _, ok := extra[k]; !ok {
				return fmt.Errorf("unexpected runtime resource mapping %q", k)
			}
		}
		fields[k] = val
	}
	expected := map[string]string{"project": "bioBox", "product": p, "version": t.version, "goos": "linux", "goarch": t.arch, "run_mode": t.mode, "commit": t.commit, "commit_head": t.commit, "dirty": "0"}
	for k, v := range extra {
		expected[k] = v
	}
	for k, want := range expected {
		if val, ok := fields[k]; !ok || val != want {
			return fmt.Errorf("%s/BUILD_INFO.txt mismatch: %s expected %q, got %q", p, k, want, val)
		}
	}
	return nil
}
func checkBinary(b []byte, a, commit string) error {
	f, err := elf.NewFile(bytes.NewReader(b))
	if err != nil {
		return errors.New("service binary is not ELF")
	}
	defer f.Close()
	want := elf.EM_X86_64
	if a == "arm64" {
		want = elf.EM_AARCH64
	}
	if f.Class != elf.ELFCLASS64 || f.Machine != want {
		return errors.New("service ELF architecture mismatch")
	}
	bi, err := buildinfo.Read(bytes.NewReader(b))
	if err != nil {
		return errors.New("service Go build info missing")
	}
	settings := map[string]string{}
	for _, s := range bi.Settings {
		settings[s.Key] = s.Value
	}
	if settings["GOOS"] != "linux" || settings["GOARCH"] != a || settings["CGO_ENABLED"] != "1" {
		return errors.New("service requires matching linux architecture and CGo build info")
	}
	if bi.Path != "github.com/0xdevelop/bioBox" || settings["vcs.revision"] != commit || settings["vcs.modified"] != "false" {
		return errors.New("service Go build info must identify bioBox at the clean source commit")
	}
	return nil
}
func requiredPackageMaterials(p string) []string {
	root := p + "/"
	req := []string{root + "install_" + p + ".sh"}
	if p == "bioBox" {
		req = append(req, root+p+".service", root+"check_host_env.sh",
			root+"example_datas/README.md", root+"example_datas/bbcall.sh", root+"example_datas/INDEX.md",
			root+"UPDATE_LIST.txt", root+"UPDATE_NOTES.txt")
		for _, suite := range bbReleaseConfig.Products {
			for _, file := range requiredPackageMaterials(suite.Name) {
				req = append(req, root+"runtime/"+file)
			}
			for _, file := range suite.Patches {
				req = append(req, root+"runtime/"+suite.Name+"/patches/"+file)
			}
		}
		return req
	}
	return append(req, root+"README.md", root+"conf/"+p+".env", root+"bin/"+p+"-run", root+"scripts/install_common.sh", root+"scripts/check_host_env.sh",
		root+"scripts/runtime_env.sh", root+"scripts/prepare_runtime_tools.sh", root+"scripts/prepare_runtime_"+p+".sh", root+"deps/"+p+".txt", root+"src/SRC_SHA", root+"src/"+p+"/setup.py")
}

func writeSDKFixtureZip(file, kind string, info []byte, validArchive, validHeader bool) error {
	p := sdkDirName(kind)
	prefix := "BB_S_"
	if kind == "client" {
		prefix = "BB_C_"
	}
	archive := []byte("not-an-archive")
	if validArchive {
		archive = []byte("!<arch>\nfixture")
	}
	header := []byte("/* missing symbols */")
	if validHeader {
		header = []byte("extern int " + prefix + "Version(char **out);\nextern int " + prefix + "BuildInfo(char **out);\nextern void " + prefix + "Free(char *out);\n")
	}
	f, err := os.Create(file)
	if err != nil {
		return err
	}
	defer f.Close()
	w := zip.NewWriter(f)
	members := map[string][]byte{
		p + "/BUILD_INFO.txt": info,
		p + "/lib" + p + ".a": archive,
		p + "/lib" + p + ".h": header,
		p + "/README.md":      []byte("fixture"),
	}
	for name, body := range members {
		zw, err := w.Create(name)
		if err != nil {
			_ = w.Close()
			return err
		}
		if _, err = zw.Write(body); err != nil {
			_ = w.Close()
			return err
		}
	}
	return w.Close()
}

func fixturePackageMembers(p string, info []byte) map[string][]byte {
	members := map[string][]byte{p + "/BUILD_INFO.txt": info}
	for _, n := range requiredPackageMaterials(p) {
		members[n] = []byte("fixture")
	}
	return members
}

func bbReleaseZipMembers(z *zip.ReadCloser, product string) (map[string]*zip.File, error) {
	members := make(map[string]*zip.File, len(z.File))
	for _, f := range z.File {
		n := strings.TrimSuffix(f.Name, "/")
		if path.Clean(n) != n || strings.Contains(n, "\\") || (n != product && !strings.HasPrefix(n, product+"/")) ||
			(!f.Mode().IsRegular() && !f.Mode().IsDir()) || (n == product && !f.Mode().IsDir()) {
			return nil, fmt.Errorf("invalid package member %q", f.Name)
		}
		if members[n] != nil {
			return nil, fmt.Errorf("duplicate package member %q", f.Name)
		}
		members[n] = f
	}
	return members, nil
}

func (t bbReleaseTarget) inspectZip(file, p string) error {
	z, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer z.Close()
	members, err := bbReleaseZipMembers(z, p)
	if err != nil {
		return err
	}
	root := p + "/"
	bi, err := readEntry(members[root+"BUILD_INFO.txt"], 1<<20)
	if err != nil {
		return err
	}
	extra := map[string]string{
		"uv_version":     bbReleaseConfig.HostCapability.UVVersion,
		"python_version": bbReleaseConfig.HostCapability.PythonVersion,
	}
	if p == "bioBox" {
		if members[root+"prepare_runtime_tools.sh"] != nil {
			return errors.New("unexpected shared tool installer in bioBox package root")
		}
		extra["runtimes"] = strings.Join(bbReleaseSuites(), " ")
		for _, suite := range bbReleaseConfig.Products {
			extra["check_set."+suite.Name] = suite.CheckSet
		}
	} else {
		lock, err := readEntry(members[root+"deps/"+p+".txt"], 1<<20)
		if err != nil || len(lock) == 0 {
			return fmt.Errorf("%s: missing dependency lock", p)
		}
		extra["uv_scope"] = "release"
		extra["dependency_lock_sha256"] = fmt.Sprintf("%x", sha256.Sum256(lock))
	}
	if err = t.checkBI(bi, p, extra); err != nil {
		return err
	}
	if p == "bioBox" {
		if members[root+"conf/config.yaml"] != nil {
			return errors.New("unexpected preinstalled conf/config.yaml")
		}
		for _, suite := range bbReleaseConfig.Products {
			r := root + "runtime/" + suite.Name + "/"
			src, err := readEntry(members[r+"src/SRC_SHA"], 64)
			sha := strings.TrimSpace(string(src))
			if err != nil || !shaRE.MatchString(sha) || (t.gitlinks != nil && sha != t.gitlinks[suite.Name]) {
				return fmt.Errorf("%s source commit mismatch", r)
			}
			if err = bb_runtime_resource.ValidateBundledCode(suite.Name, func(name string) ([]byte, error) {
				return readEntry(members[r+"src/"+suite.Name+"/"+name], 1<<20)
			}); err != nil {
				return fmt.Errorf("%s@%s: %w", suite.Name, sha, err)
			}
			lock, err := readEntry(members[r+"deps/"+suite.Name+".txt"], 1<<20)
			if err != nil || len(lock) == 0 {
				return fmt.Errorf("%s: missing dependency lock", suite.Name)
			}
			if t.gitlinks != nil {
				want, err := bbReleaseConfig.LoadBuildLock(suite, t.arch, sha)
				if err != nil {
					return err
				}
				if !bytes.Equal(lock, want) {
					return fmt.Errorf("%s: packaged dependency lock differs from %s", suite.Name, suite.BuildLockPath(t.arch))
				}
				for _, patch := range suite.Patches {
					path := filepath.Join("bb_suites", suite.Name, "patches", patch)
					want, err := os.ReadFile(path)
					if err != nil {
						return err
					}
					got, err := readEntry(members[r+"patches/"+patch], 1<<20)
					if err != nil || !bytes.Equal(got, want) {
						return fmt.Errorf("%s: packaged patch differs from %s", suite.Name, path)
					}
				}
			}
			b, err := readEntry(members[r+"BUILD_INFO.txt"], 1<<20)
			if err != nil {
				return fmt.Errorf("%sBUILD_INFO.txt: %w", r, err)
			}
			if err = t.checkBI(b, suite.Name, map[string]string{
				"uv_scope":               "release",
				"dependency_lock_sha256": fmt.Sprintf("%x", sha256.Sum256(lock)),
				"uv_version":             extra["uv_version"], "python_version": extra["python_version"],
				"src_sha": sha, "source_ref": suite.SourceRef, "env_policy": suite.EnvPolicy, "pinned_protenix_ref": suite.PinnedProtenixRef,
			}); err != nil {
				return err
			}
		}
		for name := range members {
			if rest, ok := strings.CutPrefix(name, root+"runtime/"); ok && t.gitlinks != nil {
				suite, _, _ := strings.Cut(rest, "/")
				if _, known := t.gitlinks[suite]; !known {
					return fmt.Errorf("undeclared runtime %q", suite)
				}
			}
		}
		bin, e := readEntry(members[root+p], 512<<20)
		if e != nil {
			return e
		}
		if e = checkBinary(bin, t.arch, t.commit); e != nil {
			return e
		}
	}
	for _, n := range requiredPackageMaterials(p) {
		f := members[n]
		if f == nil || !f.Mode().IsRegular() || f.UncompressedSize64 == 0 {
			return fmt.Errorf("required nonempty package material missing: %s", n)
		}
	}
	return nil
}

func (t bbReleaseTarget) inspectSDKZip(file string, sdk bb_build.BuildSDK, link bool) error {
	p := sdkDirName(sdk.Name)
	z, err := zip.OpenReader(file)
	if err != nil {
		return err
	}
	defer z.Close()
	members, err := bbReleaseZipMembers(z, p)
	if err != nil {
		return err
	}
	root := p + "/"
	delete(members, p)
	files := []string{"BUILD_INFO.txt", "README.md", "lib" + p + ".a", "lib" + p + ".h"}
	for _, n := range files {
		f := members[root+n]
		if f == nil || !f.Mode().IsRegular() || f.UncompressedSize64 == 0 {
			return fmt.Errorf("missing or empty SDK file %s%s", root, n)
		}
	}
	if len(members) != len(files) {
		return errors.New("unexpected SDK package member")
	}
	if _, err = readEntry(members[root+"README.md"], 1<<20); err != nil {
		return err
	}
	bi, err := readEntry(members[root+"BUILD_INFO.txt"], 1<<20)
	if err != nil {
		return err
	}
	if err = t.checkBI(bi, p, nil); err != nil {
		return err
	}
	archive, err := readEntry(members[root+"lib"+p+".a"], 512<<20)
	if err != nil {
		return err
	}
	if !bytes.HasPrefix(archive, []byte("!<arch>\n")) {
		return errors.New("SDK archive is not a static .a")
	}
	header, err := readEntry(members[root+"lib"+p+".h"], 1<<20)
	if err != nil {
		return err
	}
	for _, suffix := range []string{"_Version", "_BuildInfo", "_Free"} {
		if !bytes.Contains(header, []byte(sdk.Prefix+suffix+"(")) {
			return fmt.Errorf("SDK header missing %s%s", sdk.Prefix, suffix)
		}
	}
	if link {
		return bbReleaseLinkSDK(sdk, t.version, archive, header, bi)
	}
	return nil
}

// 只用 ZIP 中的头文件和归档链接，核对版本号及归档内的构建记录。
func bbReleaseLinkSDK(sdk bb_build.BuildSDK, version string, archive, header, info []byte) error {
	dir, err := os.MkdirTemp("tmp", "sdk-link-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(dir)
	base := "lib" + sdkDirName(sdk.Name)
	if err = os.WriteFile(filepath.Join(dir, base+".a"), archive, 0600); err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(dir, base+".h"), header, 0600); err != nil {
		return err
	}
	source := fmt.Sprintf(`#include <stdio.h>
#include "%[1]s.h"
int main(void) {
    char *version = NULL;
    if (%[2]s_Version(&version) != 0 || !version) return 1;
    puts(version);
    %[2]s_Free(version);
    char *info = NULL;
    if (%[2]s_BuildInfo(&info) != 0 || !info) return 2;
    fputs(info, stdout);
    %[2]s_Free(info);
    return 0;
}
`, base, sdk.Prefix)
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	cc := exec.CommandContext(ctx, "gcc", "-Werror", "-x", "c", "-", "-x", "none", base+".a", "-pthread", "-lm", "-ldl", "-o", "check")
	cc.Dir, cc.Stdin, cc.Stderr = dir, strings.NewReader(source), os.Stderr
	if err := cc.Run(); err != nil {
		return fmt.Errorf("standalone C link: %w", err)
	}
	probe := exec.CommandContext(ctx, "./check")
	probe.Dir, probe.Stderr = dir, os.Stderr
	out, err := probe.Output()
	if err != nil {
		return fmt.Errorf("SDK version call: %w", err)
	}
	got, record, ok := bytes.Cut(out, []byte("\n"))
	if !ok || string(got) != version || !bytes.Equal(record, info) {
		return fmt.Errorf("%s SDK version or embedded build information mismatch", sdk.Name)
	}
	return nil
}

func (t bbReleaseTarget) inspectPackages(dir string, native bool) error {
	service := filepath.Join(dir, t.zipName("bioBox"))
	if err := t.inspectZip(service, "bioBox"); err != nil {
		return fmt.Errorf("%s: %w", service, err)
	}
	if native {
		cmd := exec.Command("bash", "scripts/check_bundle_resources.sh", service)
		cmd.Stdout, cmd.Stderr = os.Stdout, os.Stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("%s: %w", service, err)
		}
	}
	for _, sdk := range bbReleaseConfig.SDKs {
		file := filepath.Join(dir, t.zipName("bioBox_sdk_"+sdk.Name))
		if err := t.inspectSDKZip(file, sdk, native); err != nil {
			return fmt.Errorf("%s: %w", file, err)
		}
		if native {
			fmt.Printf("[release-assets] %s standalone C link + version %s PASS\n", file, t.version)
		}
	}
	return nil
}

func inspectPublicZips(d, v, c string) error {
	for _, a := range arches {
		t := bbReleaseTarget{arch: a, mode: "release", version: v, commit: c}
		if err := t.inspectPackages(d, false); err != nil {
			return err
		}
	}
	return nil
}

func bbReleaseUploadNames(arch, version string) []string {
	var names []string
	for _, mode := range bbReleaseModes {
		names = append(names, bbReleaseZipNames(arch, mode, version)...)
	}
	return names
}

func bbReleaseCheckUpload(dir, arch, version, commit string) error {
	cfg, err := bbReleaseConfig.LoadBuildTarget("bb_build/gen_pre_build_config_linux_" + arch + ".yaml")
	if err != nil {
		return err
	}
	if cfg.Target.Goarch != arch || cfg.Project != bbReleaseConfig.Project ||
		!reflect.DeepEqual(cfg.SDKs, bbReleaseConfig.SDKs) || !reflect.DeepEqual(cfg.Products, bbReleaseConfig.Products) {
		return fmt.Errorf("linux/%s: delivery config differs from template", arch)
	}
	names := bbReleaseUploadNames(arch, version)
	if err := bbReleaseInventory(dir, names, bbReleasePattern); err != nil {
		return err
	}
	links := map[string]string{}
	for _, p := range bbReleaseConfig.Products {
		out, err := exec.Command("git", "ls-tree", commit, "--", p.SrcPath).Output()
		fields := strings.Fields(string(out))
		if err != nil || len(fields) != 4 || fields[0] != "160000" || fields[1] != "commit" || fields[3] != p.SrcPath {
			return fmt.Errorf("missing submodule at %s:%s", commit, p.SrcPath)
		}
		links[p.Name] = fields[2]
	}
	if err := os.MkdirAll("tmp", 0755); err != nil {
		return err
	}
	for _, mode := range bbReleaseModes {
		t := bbReleaseTarget{arch: arch, mode: mode, version: version, commit: commit, gitlinks: links}
		if err := t.inspectPackages(dir, true); err != nil {
			return err
		}
	}
	fmt.Printf("[release-assets] linux/%s: %d upload ZIPs verified at %s\n", arch, len(names), commit)
	return nil
}

func writeComplete(d string, m manifest) error {
	return writeSums(d, "SHA256SUMS", publicZipNames(m.Version))
}
func completePublic(d, v, c string) error {
	if err := exactFiles(d, publicZipNames(v)); err != nil {
		return err
	}
	if err := inspectPublicZips(d, v, c); err != nil {
		return err
	}
	if err := writeComplete(d, manifest{Schema: 1, Version: v, Commit: c}); err != nil {
		return err
	}
	return verifyComplete(d, v, c)
}
func verifyComplete(d, v, c string) error {
	if err := exactFiles(d, completeNames(v)); err != nil {
		return err
	}
	if err := inspectPublicZips(d, v, c); err != nil {
		return err
	}
	sums, err := checksumBytes(d, publicZipNames(v))
	if err != nil {
		return err
	}
	actual, err := os.ReadFile(filepath.Join(d, "SHA256SUMS"))
	if err != nil {
		return err
	}
	if !bytes.Equal(actual, sums) {
		return errors.New("public release checksums mismatch")
	}
	fmt.Println("[release-assets] service and SDK packages, source commit, ELF/CGo and checksums PASS")
	return nil
}
func uploaded(d, remote, v string) error {
	if remote == "" {
		return errors.New("uploaded inventory required")
	}
	if err := exactFiles(d, completeNames(v)); err != nil {
		return err
	}
	type remoteAsset struct {
		Name string `json:"name"`
		Size int64  `json:"size"`
	}
	b, err := os.ReadFile(remote)
	if err != nil {
		return err
	}
	var got []remoteAsset
	dec := json.NewDecoder(bytes.NewReader(b))
	dec.DisallowUnknownFields()
	if err = dec.Decode(&got); err != nil {
		return err
	}
	if dec.Decode(new(json.RawMessage)) != io.EOF {
		return errors.New("trailing uploaded inventory data")
	}
	var want []remoteAsset
	for _, n := range completeNames(v) {
		a, err := fileAsset(d, n)
		if err != nil {
			return err
		}
		want = append(want, remoteAsset{n, a.Bytes})
	}
	sort.Slice(got, func(i, j int) bool { return got[i].Name < got[j].Name })
	sort.Slice(want, func(i, j int) bool { return want[i].Name < want[j].Name })
	if !reflect.DeepEqual(got, want) {
		return errors.New("uploaded public release asset names/counts/sizes mismatch")
	}
	return nil
}

// These are explicit fixture/static checks, NOT Actions/native runtime/GPU evidence.
func selfTest() error {
	if err := os.MkdirAll("tmp", 0755); err != nil {
		return err
	}
	root, err := os.MkdirTemp("tmp", "release-contract-check-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(root)
	checks := 0
	assert := func(name string, ok bool) error {
		checks++
		if !ok {
			return fmt.Errorf("self-test failed: %s", name)
		}
		return nil
	}
	must := func(err error) {
		if err != nil {
			panic(err)
		}
	}
	v := "v0.0.1"
	c := strings.Repeat("a", 40)
	target := bbReleaseTarget{arch: "arm64", mode: "release", version: v, commit: c}
	server := bb_build.BuildSDK{Name: "server", Prefix: "BB_S"}
	bi := func(p, a string) []byte {
		return []byte(fmt.Sprintf("project=bioBox\nproduct=%s\nversion=%s\ngoos=linux\ngoarch=%s\nrun_mode=release\ncommit=%s\ncommit_head=%s\ndirty=0\n", p, v, a, c, c))
	}
	for _, tc := range []struct {
		name, old, new string
		valid          bool
	}{
		{"valid", "", "", true}, {"dirty", "dirty=0", "dirty=1", false}, {"wrong-version", v, "v9.9.9", false},
		{"wrong-commit", c, strings.Repeat("b", 40), false}, {"wrong-arch", "goarch=arm64", "goarch=amd64", false},
		{"wrong-product", "product=protenix", "product=pxdesign", false}, {"wrong-mode", "run_mode=release", "run_mode=debug", false},
	} {
		b := bi("protenix", "arm64")
		if tc.old != "" {
			b = []byte(strings.ReplaceAll(string(b), tc.old, tc.new))
		}
		if err = assert("BUILD_INFO/"+tc.name, (target.checkBI(b, "protenix", nil) == nil) == tc.valid); err != nil {
			return err
		}
	}
	if err = assert("BUILD_INFO/duplicate", target.checkBI(append(bi("protenix", "arm64"), []byte("dirty=0\n")...), "protenix", nil) != nil); err != nil {
		return err
	}
	bundleFields := map[string]string{"runtimes": "reader reporter", "check_set.reader": "reader.files", "check_set.reporter": ""}
	bundleInfo := append(bi("bioBox", "arm64"), []byte("runtimes=reader reporter\ncheck_set.reader=reader.files\n")...)
	for _, tc := range []struct {
		name, fields string
		valid        bool
	}{
		{"no-resources", "check_set.reporter=\n", true},
		{"missing-mapping", "", false},
		{"wrong-mapping", "check_set.reporter=reader.files\n", false},
		{"unlisted-mapping", "check_set.reporter=\ncheck_set.other=\n", false},
	} {
		got := target.checkBI(append(bundleInfo, tc.fields...), "bioBox", bundleFields)
		if err = assert("BUILD_INFO/"+tc.name, (got == nil) == tc.valid); err != nil {
			return err
		}
	}
	sdkZip := filepath.Join(root, "sdk-server-arm64.zip")
	must(writeSDKFixtureZip(sdkZip, "server", bi("bb_sdk_server", "arm64"), true, true))
	if err = assert("sdk/valid-archive", target.inspectSDKZip(sdkZip, server, false) == nil); err != nil {
		return err
	}
	badHdr := filepath.Join(root, "sdk-server-bad-header.zip")
	must(writeSDKFixtureZip(badHdr, "server", bi("bb_sdk_server", "arm64"), true, false))
	if err = assert("sdk/missing-symbols", target.inspectSDKZip(badHdr, server, false) != nil); err != nil {
		return err
	}
	badAr := filepath.Join(root, "sdk-server-bad-archive.zip")
	must(writeSDKFixtureZip(badAr, "server", bi("bb_sdk_server", "arm64"), false, true))
	if err = assert("sdk/not-static-archive", target.inspectSDKZip(badAr, server, false) != nil); err != nil {
		return err
	}
	testTarget := target
	testTarget.mode = "test"
	if err = assert("sdk/release-in-test", testTarget.inspectSDKZip(sdkZip, server, false) != nil); err != nil {
		return err
	}
	testInfo := bytes.Replace(bi("bb_sdk_server", "arm64"), []byte("run_mode=release"), []byte("run_mode=test"), 1)
	must(writeSDKFixtureZip(sdkZip, "server", testInfo, true, true))
	if err = assert("sdk/test-mode", testTarget.inspectSDKZip(sdkZip, server, false) == nil); err != nil {
		return err
	}
	// 和 Actions 同一条通配符。独立套件 ZIP 不参与上传，其他匹配项必须逐个核对。
	for _, arch := range arches {
		dir := filepath.Join(root, "upload-"+arch)
		must(os.Mkdir(dir, 0755))
		want := bbReleaseUploadNames(arch, v)
		for _, mode := range []string{"release", "test"} {
			suffix := "_linux_" + arch + "_" + mode + "_" + v + ".zip"
			for _, product := range append(bbReleaseSuites(), "bioBox") {
				must(os.WriteFile(filepath.Join(dir, product+suffix), []byte("fixture"), 0644))
			}
			for _, sdk := range bbReleaseConfig.SDKs {
				must(os.WriteFile(filepath.Join(dir, "bioBox_sdk_"+sdk.Name+suffix), []byte("fixture"), 0644))
			}
		}
		if err = assert("upload/"+arch+"/exact", bbReleaseInventory(dir, want, bbReleasePattern) == nil); err != nil {
			return err
		}
		stale := filepath.Join(dir, "bioBox_old.zip")
		must(os.WriteFile(stale, []byte("fixture"), 0644))
		if err = assert("upload/"+arch+"/stale", bbReleaseInventory(dir, want, bbReleasePattern) != nil); err != nil {
			return err
		}
		must(os.Remove(stale))
		must(os.Remove(filepath.Join(dir, "bioBox_sdk_client_linux_"+arch+"_test_"+v+".zip")))
		if err = assert("upload/"+arch+"/missing-test-sdk", bbReleaseInventory(dir, want, bbReleasePattern) != nil); err != nil {
			return err
		}
	}

	for _, tc := range []struct {
		name, raw string
		valid     bool
	}{
		{"string", "v0.0.1", true}, {"numeric", "1.2", false}, {"boolean", "true", false}, {"mapping", "{}", false}, {"sequence", "[]", false},
		{"malformed", "v1", false}, {"leading-zero", "v01.2.3", false}, {"duplicate", "v0.0.1\n  version: v0.0.1", false},
	} {
		d := filepath.Join(root, "version-"+tc.name)
		must(os.MkdirAll(filepath.Join(d, "bb_build"), 0755))
		for _, f := range []string{"bb_build/pre_build_config_template.yaml", "bb_build/gen_pre_build_config_linux_amd64.yaml", "bb_build/gen_pre_build_config_linux_arm64.yaml"} {
			must(os.WriteFile(filepath.Join(d, f), []byte("project:\n  version: "+tc.raw+"\n"), 0644))
		}
		_, e := configuredVersion(d)
		if err = assert("version/"+tc.name, (e == nil) == tc.valid); err != nil {
			return err
		}
		if tc.valid {
			must(os.WriteFile(filepath.Join(d, "bb_build/gen_pre_build_config_linux_arm64.yaml"), []byte("project:\n  version: v0.0.2\n"), 0644))
			_, e = configuredVersion(d)
			if err = assert("version/cross-config-mismatch", e != nil); err != nil {
				return err
			}
		}
	}
	// Two-architecture manifest fixtures intentionally contain no inference code or ELF.
	// collected checks metadata/hashes only; inspectAssets must reject this fake set.
	d := filepath.Join(root, "inventory")
	must(os.MkdirAll(d, 0755))
	for _, a := range arches {
		m := manifest{Schema: 1, Version: v, Commit: c, Architecture: a, NativeHost: "linux/" + a}
		for _, n := range zipNames(v, a) {
			must(os.WriteFile(filepath.Join(d, n), []byte("manifest-contract-fixture-not-a-package"), 0644))
			x, e := fileAsset(d, n)
			must(e)
			m.Assets = append(m.Assets, x)
		}
		must(writeJSON(d, archManifest(a), m))
		must(writeSums(d, archSums(a), append(zipNames(v, a), archManifest(a))))
	}
	m, e := collected(d, v, c)
	if err = assert("manifest/complete-fixture", e == nil && len(m.Assets) == len(arches)*(1+len(bbReleaseConfig.Products))); err != nil {
		return err
	}
	if err = assert("package/fake-six-packages-rejected", inspectAssets(d, m) != nil); err != nil {
		return err
	}
	if err = assert("manifest/wrong-source-commit", func() bool { _, e := collected(d, v, strings.Repeat("b", 40)); return e != nil }()); err != nil {
		return err
	}
	n := zipNames(v, "amd64")[0]
	original, e := os.ReadFile(filepath.Join(d, n))
	must(e)
	must(os.WriteFile(filepath.Join(d, n), []byte("tampered"), 0644))
	_, e = collected(d, v, c)
	if err = assert("manifest/tampered-package", e != nil); err != nil {
		return err
	}
	must(os.WriteFile(filepath.Join(d, n), original, 0644))
	am, e := os.ReadFile(filepath.Join(d, archManifest("arm64")))
	must(e)
	must(os.Remove(filepath.Join(d, archManifest("arm64"))))
	_, e = collected(d, v, c)
	if err = assert("manifest/missing-architecture", e != nil); err != nil {
		return err
	}
	must(os.WriteFile(filepath.Join(d, archManifest("arm64")), am, 0644))
	for _, tc := range []string{"wrong-native-host", "wrong-arch", "duplicate-asset", "missing-asset", "unknown-schema"} {
		bad, e := readManifest(d, archManifest("arm64"))
		must(e)
		switch tc {
		case "wrong-native-host":
			bad.NativeHost = "linux/amd64"
		case "wrong-arch":
			bad.Architecture = "amd64"
		case "duplicate-asset":
			bad.Assets = append(bad.Assets, bad.Assets[0])
		case "missing-asset":
			bad.Assets = bad.Assets[1:]
		case "unknown-schema":
			bad.Schema = 2
		}
		must(writeJSON(d, archManifest("arm64"), bad))
		_, e = collected(d, v, c)
		if err = assert("manifest/"+tc, e != nil); err != nil {
			return err
		}
		must(os.WriteFile(filepath.Join(d, archManifest("arm64")), am, 0644))
	}
	must(os.WriteFile(filepath.Join(d, "unexpected.zip"), []byte("fixture"), 0644))
	if err = assert("inventory/extra-file", exactFiles(d, archFileNames(v)) != nil); err != nil {
		return err
	}
	must(os.Remove(filepath.Join(d, "unexpected.zip")))
	// 这些夹具覆盖独立的 complete、verify 和 uploaded 子命令。CI 发布范围由 checkWorkflow 校验。
	internalDir := d
	d = filepath.Join(root, "public")
	must(freshDir(d))
	for _, n := range publicZipNames(v) {
		if _, statErr := os.Stat(filepath.Join(internalDir, n)); statErr != nil {
			must(os.WriteFile(filepath.Join(internalDir, n), []byte("manifest-contract-fixture-not-a-package"), 0644))
		}
		must(copyFile(internalDir, d, n))
	}
	must(writeComplete(d, m))
	if err = assert("inventory/public-complete-files", exactFiles(d, completeNames(v)) == nil); err != nil {
		return err
	}
	wantPublic := append(publicZipNames(v), "SHA256SUMS")
	if err = assert("complete/release-only-inventory", reflect.DeepEqual(completeNames(v), wantPublic) && len(publicZipNames(v)) == len(arches)*(1+len(bbReleaseConfig.SDKs))); err != nil {
		return err
	}
	sums, sumErr := os.ReadFile(filepath.Join(d, "SHA256SUMS"))
	if err = assert("public/checksum-lines", sumErr == nil && len(strings.Split(strings.TrimSpace(string(sums)), "\n")) == len(publicZipNames(v)) && !bytes.Contains(sums, []byte("manifest"))); err != nil {
		return err
	}
	if err = assert("public/fake-packages-rejected", verifyComplete(d, v, c) != nil); err != nil {
		return err
	}
	fromRelease := filepath.Join(root, "from-release")
	must(freshDir(fromRelease))
	for _, n := range publicZipNames(v) {
		must(copyFile(internalDir, fromRelease, n))
	}
	if err = assert("complete/fake-packages-rejected", completePublic(fromRelease, v, c) != nil); err != nil {
		return err
	}
	_, sumStatErr := os.Stat(filepath.Join(fromRelease, "SHA256SUMS"))
	if err = assert("complete/inspect-fail-leaves-no-sums", os.IsNotExist(sumStatErr)); err != nil {
		return err
	}
	must(os.WriteFile(filepath.Join(fromRelease, "unexpected.zip"), []byte("fixture"), 0644))
	if err = assert("complete/extra-file-rejected", completePublic(fromRelease, v, c) != nil); err != nil {
		return err
	}
	must(os.Remove(filepath.Join(fromRelease, "unexpected.zip")))
	must(os.WriteFile(filepath.Join(d, "release-manifest.json"), []byte("stale"), 0644))
	if err = assert("public/stale-file-rejected", exactFiles(d, completeNames(v)) != nil); err != nil {
		return err
	}
	must(os.Remove(filepath.Join(d, "release-manifest.json")))
	if err = assert("staging/nonempty-refused", freshDir(d) != nil); err != nil {
		return err
	}
	type remoteAsset struct {
		Name string `json:"name"`
		Size int64  `json:"size"`
	}
	var remote []remoteAsset
	for _, n := range completeNames(v) {
		x, e := fileAsset(d, n)
		must(e)
		remote = append(remote, remoteAsset{n, x.Bytes})
	}
	remotePath := filepath.Join(root, "remote.json")
	for _, tc := range []string{"complete", "missing", "extra", "size", "duplicate"} {
		rs := append([]remoteAsset(nil), remote...)
		switch tc {
		case "missing":
			rs = rs[1:]
		case "extra":
			rs = append(rs, remoteAsset{"unexpected", 1})
		case "size":
			rs[0].Size++
		case "duplicate":
			rs[0] = rs[1]
		}
		b, e := json.Marshal(rs)
		must(e)
		must(os.WriteFile(remotePath, b, 0644))
		e = uploaded(d, remotePath, v)
		if err = assert("upload/"+tc, (e == nil) == (tc == "complete")); err != nil {
			return err
		}
	}
	// Standalone archive parser fixtures: real ZIP format, deliberately not runtime acceptance.
	zipPath := filepath.Join(root, "standalone.zip")
	for _, tc := range []string{"complete", "missing-setup", "wrong-arch", "missing-python", "wrong-uv", "missing-scope", "missing-lock", "modified-lock", "duplicate-member", "traversal"} {
		f, e := os.Create(zipPath)
		must(e)
		w := zip.NewWriter(f)
		members := fixturePackageMembers("protenix", append(bi("protenix", "arm64"), bbReleaseConfig.BuildToolVersions()...))
		if tc == "missing-setup" {
			setup := ""
			for _, n := range requiredPackageMaterials("protenix") {
				if strings.HasSuffix(n, "/setup.py") {
					setup = n
					break
				}
			}
			if setup == "" {
				return errors.New("missing-setup fixture: requiredPackageMaterials omitted setup.py")
			}
			if _, ok := members[setup]; !ok {
				return errors.New("missing-setup fixture: complete members omitted setup.py")
			}
			delete(members, setup)
		}
		if tc == "wrong-arch" {
			members["protenix/BUILD_INFO.txt"] = append(bi("protenix", "amd64"), bbReleaseConfig.BuildToolVersions()...)
		}
		if tc == "missing-python" {
			members["protenix/BUILD_INFO.txt"] = append(bi("protenix", "arm64"), "uv_version="+bbReleaseConfig.HostCapability.UVVersion+"\n"...)
		}
		if tc == "wrong-uv" {
			members["protenix/BUILD_INFO.txt"] = append(bi("protenix", "arm64"), "uv_version=wrong\npython_version="+bbReleaseConfig.HostCapability.PythonVersion+"\n"...)
		}
		const lockPath = "protenix/deps/protenix.txt"
		if tc != "missing-scope" {
			members["protenix/BUILD_INFO.txt"] = append(members["protenix/BUILD_INFO.txt"], "uv_scope=release\n"...)
		}
		members["protenix/BUILD_INFO.txt"] = fmt.Appendf(members["protenix/BUILD_INFO.txt"], "dependency_lock_sha256=%x\n", sha256.Sum256(members[lockPath]))
		if tc == "missing-lock" {
			delete(members, lockPath)
		}
		if tc == "modified-lock" {
			members[lockPath] = []byte("changed")
		}
		if tc == "traversal" {
			members["protenix/../outside"] = []byte("fixture")
		}
		for n, b := range members {
			fw, e := w.Create(n)
			must(e)
			_, e = fw.Write(b)
			must(e)
		}
		if tc == "duplicate-member" {
			fw, e := w.Create("protenix/BUILD_INFO.txt")
			must(e)
			_, e = fw.Write(bi("protenix", "arm64"))
			must(e)
		}
		must(w.Close())
		must(f.Close())
		e = target.inspectZip(zipPath, "protenix")
		if err = assert("zip/"+tc, (e == nil) == (tc == "complete")); err != nil {
			return err
		}
	}
	if err = assert("binary/non-ELF-rejected", checkBinary([]byte("fixture"), "arm64", c) != nil); err != nil {
		return err
	}
	unitProgram := []byte("fixture\x00" + bb_user_unit.BBUserUnitCapability + "\x00tail")
	must(os.WriteFile(filepath.Join(root, "bioBox"), unitProgram, 0644))
	checked, e := fileAsset(root, "bioBox", bb_user_unit.BBUserUnitCheckPrefixTarget)
	if err = assert("binary/unit-program-digest", e == nil && checked.SHA256 == fmt.Sprintf("%x", sha256.Sum256(unitProgram))); err != nil {
		return err
	}
	must(os.WriteFile(filepath.Join(root, "bioBox"), []byte(bb_user_unit.BBUserUnitCapability), 0644))
	checked, e = fileAsset(root, "bioBox", bb_user_unit.BBUserUnitCheckPrefixTarget)
	if err = assert("binary/unit-plain-text-rejected", e != nil && checked.SHA256 == ""); err != nil {
		return err
	}
	self, e := os.Executable()
	must(e)
	binary, e := os.ReadFile(self)
	must(e)
	if runtime.GOOS == "linux" && (runtime.GOARCH == "amd64" || runtime.GOARCH == "arm64") {
		// Parser test on this helper's ELF; not a claim that it is the service or uses SQLite.
		wrong := "arm64"
		if runtime.GOARCH == "arm64" {
			wrong = "amd64"
		}
		if err = assert("binary/wrong-ELF-arch-rejected", checkBinary(binary, wrong, c) != nil); err != nil {
			return err
		}
	}
	if err = checkWorkflow(); err != nil {
		return err
	}
	checks++
	if err = checkGitTagEntry(); err != nil {
		return err
	}
	checks++
	scripts := []string{
		"git_tag.sh", "build.sh", "bb_build/build_common.sh", "prepare_runtime.sh", "bb_binarys/build_bb_binarys.sh",
		"scripts/linux_release_pack.sh", "scripts/check_native_build.sh", "scripts/gen_pre_build_config.sh", "scripts/check_bundle_resources.sh",
		"scripts/repo_src_defaults.sh", "scripts/update_upstreams.sh",
		"scripts/check_host_env.sh", "scripts/prepare_runtime_tools.sh", "scripts/install_common.sh", "scripts/runtime_env.sh",
	}
	for _, p := range bbReleaseConfig.Products {
		scripts = append(scripts, p.RuntimePrepareScript)
	}
	for _, script := range scripts {
		if e := exec.Command("bash", "-n", script).Run(); e != nil {
			return fmt.Errorf("shell syntax: %s", script)
		}
		checks++
	}
	if err = checkNativeFixtures(root); err != nil {
		return err
	}
	checks += 5
	buildScript, readErr := os.ReadFile("scripts/linux_release_pack.sh")
	if err = assert("build/full-main-package", readErr == nil &&
		bytes.Contains(buildScript, []byte(`bb_build_ldflags Linux "$info" "${digest%% *}"`)) &&
		bytes.Contains(buildScript, []byte(`go build -o "${out}" -trimpath -ldflags "$BB_BUILD_LDFLAGS" . )`))); err != nil {
		return err
	}
	fmt.Printf("[release-assets] %d fixture/static contract checks PASS; NOT an Actions run or GPU/install acceptance\n", checks)
	return nil
}
func checkWorkflow() error {
	b, err := os.ReadFile(".github/workflows/release.yml")
	if err != nil {
		return err
	}
	type step struct {
		Name string            `yaml:"name"`
		If   string            `yaml:"if"`
		Uses string            `yaml:"uses"`
		Run  string            `yaml:"run"`
		Env  map[string]string `yaml:"env"`
		With map[string]string `yaml:"with"`
	}
	type job struct {
		If       string `yaml:"if"`
		Needs    string `yaml:"needs"`
		RunsOn   string `yaml:"runs-on"`
		Strategy struct {
			FailFast bool `yaml:"fail-fast"`
			Matrix   struct {
				Include []struct {
					Arch   string `yaml:"arch"`
					Runner string `yaml:"runner"`
				} `yaml:"include"`
			} `yaml:"matrix"`
		} `yaml:"strategy"`
		Steps []step `yaml:"steps"`
	}
	var wf struct {
		On   map[string]yaml.Node `yaml:"on"`
		Jobs map[string]job       `yaml:"jobs"`
	}
	if err = yaml.Unmarshal(b, &wf); err != nil {
		return err
	}
	if _, ok := wf.Jobs["build_native"]; ok {
		return errors.New("native packaging must live inside Build, not a parallel job")
	}
	release := wf.Jobs["release"]
	build := wf.Jobs["Build"]
	prune := wf.Jobs["RemoveOldRelease"]
	if release.If != "" || build.If != "" || prune.If != "" {
		return errors.New("workflow must not carry candidate conditional bypasses")
	}
	if len(wf.Jobs) != 3 || release.Needs != "" || build.Needs != "release" || prune.Needs != "Build" {
		return errors.New("workflow must keep release → Build → RemoveOldRelease, with native packaging inside Build")
	}
	if release.RunsOn != "ubuntu-latest" || prune.RunsOn != "ubuntu-latest" {
		return errors.New("template stage runners mismatch")
	}
	if build.RunsOn != "${{ matrix.runner }}" || build.Strategy.FailFast || len(build.Strategy.Matrix.Include) != 2 {
		return errors.New("native matrix contract mismatch")
	}
	want := map[string]string{"amd64": "ubuntu-24.04", "arm64": "ubuntu-24.04-arm"}
	for _, m := range build.Strategy.Matrix.Include {
		if want[m.Arch] != m.Runner {
			return errors.New("workflow runner mismatch")
		}
		delete(want, m.Arch)
	}
	if len(want) != 0 {
		return errors.New("workflow runner mismatch")
	}
	if _, ok := wf.On["workflow_dispatch"]; !ok {
		return errors.New("missing workflow_dispatch")
	}
	pushNode, ok := wf.On["push"]
	if !ok {
		return errors.New("missing tag trigger")
	}
	var pushCfg struct {
		Tags     []string `yaml:"tags"`
		Branches []string `yaml:"branches"`
	}
	if err = pushNode.Decode(&pushCfg); err != nil {
		return err
	}
	if len(pushCfg.Tags) == 0 || len(pushCfg.Branches) != 0 {
		return errors.New("workflow push trigger must match template tags-only (no branch candidate trigger)")
	}
	const bbReleaseUploadAction = "0xdevelop/actions_upload_file_to_release_assets@"
	const bbReleaseUploadPath = "./build/upload_tmp_dir/" + bbReleasePattern
	forbiddenRuns := []string{
		"gen_release_assets.go self-test", "./build.sh test",
		"collect_public_release_assets.sh", "gen_release_assets.go complete",
		"SHA256SUMS", "gh release download", "gh release upload",
	}
	majorTag := regexp.MustCompile(`^v[1-9][0-9]*$`)
	var hasTagAction bool
	var buildSteps []string
	for name, j := range wf.Jobs {
		for _, s := range j.Steps {
			action, ref, _ := strings.Cut(s.Uses, "@")
			switch action {
			case "mathieudutour/github-tag-action":
				if name != "release" || !majorTag.MatchString(ref) {
					return errors.New("release must use a major tag of github-tag-action")
				}
				hasTagAction = true
			case "actions/setup-go":
				if name != "Build" || s.If != "" || !majorTag.MatchString(ref) || s.With["go-version-file"] != "go.mod" || s.With["go-version"] != "" {
					return errors.New("Build must use a major tag of setup-go and read the Go version from go.mod")
				}
				buildSteps = append(buildSteps, action)
			}
			if strings.HasPrefix(s.Uses, bbReleaseUploadAction) {
				if name != "Build" || s.If != "" || s.Uses != bbReleaseUploadAction+"latest" || s.With["path"] != bbReleaseUploadPath {
					return fmt.Errorf("each Build runner must use Upload to Assets for %s", bbReleaseUploadPath)
				}
				buildSteps = append(buildSteps, s.Name)
			}
			if s.Run == "" {
				continue
			}
			cmd := exec.Command("bash", "-n")
			cmd.Stdin = strings.NewReader(s.Run)
			if err = cmd.Run(); err != nil {
				return fmt.Errorf("workflow run shell syntax in %s", name)
			}
			for _, line := range strings.Split(s.Run, "\n") {
				line = strings.TrimSpace(line)
				if strings.HasPrefix(line, "#") {
					continue
				}
				for _, forbidden := range forbiddenRuns {
					if strings.Contains(line, forbidden) {
						return fmt.Errorf("workflow %s must not run %q", name, forbidden)
					}
				}
				// 兼容 Build 里用反斜杠续行的 && 命令链。
				line = strings.TrimSpace(strings.TrimSuffix(strings.TrimPrefix(line, "&&"), `\`))
				pack := strings.HasPrefix(line, "bash ./build.sh pack ")
				if !pack && !strings.HasPrefix(line, "go run scripts/gen_release_assets.go check-upload ") {
					continue
				}
				if name != "Build" || s.If != "" || s.Env["TARGET_ARCH"] != "${{ matrix.arch }}" || (pack && s.Env["FORCE_PACK"] != "1") {
					return errors.New("each Build runner must force both packs and check its own upload ZIPs")
				}
				buildSteps = append(buildSteps, line)
			}
		}
	}
	if !hasTagAction {
		return errors.New("release must use github-tag-action")
	}
	if !reflect.DeepEqual(buildSteps, []string{
		"actions/setup-go",
		`bash ./build.sh pack release "linux_$TARGET_ARCH"`,
		`bash ./build.sh pack test "linux_$TARGET_ARCH"`,
		`go run scripts/gen_release_assets.go check-upload --dir ./build/upload_tmp_dir --arch "$TARGET_ARCH" --commit "$(git rev-parse HEAD)"`,
		"Upload to Assets",
	}) {
		return fmt.Errorf("Build must set up Go, pack release then test, check the upload ZIPs and upload once, got %q", buildSteps)
	}
	text := string(b)
	for _, required := range []string{
		"ncipollo/release-action@v1",
		"bodyFile: changelog/${{ env.LATEST_TAG }}.md",
		"check_native_build.sh",
		"release_remove_old_if_present \"$APP_OLD_VERSION\" \"$GITHUB_REPOSITORY\"",
		"v0.0.2 is preserved; no-op",
		"if: runner.os == 'Linux'",
	} {
		if !strings.Contains(text, required) {
			return errors.New("workflow template or necessary packaging contract missing")
		}
	}
	for _, forbidden := range []string{"actions/upload-artifact@", "actions/download-artifact@", "release-packages-linux-", "artifacts?per_page"} {
		if strings.Contains(text, forbidden) {
			return errors.New("workflow must not transfer packages through Actions artifacts")
		}
	}
	if strings.Contains(text, "--clobber") || strings.Contains(text, "gcc-aarch64-linux-gnu") || strings.Contains(text, "gh release create") || strings.Contains(text, "--draft") || strings.Contains(text, "candidate-") || strings.Contains(text, "stage_candidate_assets") || strings.Contains(text, "refs/heads/main") {
		return errors.New("workflow must not reintroduce cross-compile or the previous draft-publish redesign")
	}
	if strings.Contains(text, "bash ./scripts/build.sh") || strings.Contains(text, "bash ./scripts/linux_release_pack.sh") || strings.Contains(text, "bash ./build.sh all") {
		return errors.New("Actions must call root build.sh pack for each mode")
	}
	return nil
}

func checkGitTagEntry() error {
	b, err := os.ReadFile("git_tag.sh")
	if err != nil {
		return err
	}
	text := string(b)
	for _, required := range []string{
		`if [ -z "$1" ]; then`,
		`NEXT_VERSION="v${base}.${major}.${minor}"`,
		`elif [ "$1" == "custom" ]; then`,
		`git tag v${next_version_no}`,
		`git tag -f latest v${next_version_no}`,
		`for remote in $(git remote)`,
		`git push --delete ${remote} latest`,
		`git push ${remote} v${next_version_no}`,
		`release_delete_local_tag_if_present "v${pre_del_version_no}"`,
		`handle_input "$@"`,
		`./gen_api_docs.sh "${NEXT_VERSION}"`,
		`bb_build/pre_build_config_template.yaml`,
		`bash ./scripts/gen_pre_build_config.sh all`,
	} {
		if !strings.Contains(text, required) {
			return errors.New("git_tag.sh lost a template or necessary path adaptation")
		}
	}
	for _, forbidden := range []string{"--publish", "--check", "git tag -a"} {
		if strings.Contains(text, forbidden) {
			return errors.New("git_tag.sh must not keep the unauthorized flag/annotated-tag interface")
		}
	}
	return checkGitTagNoArgFixture()
}

func checkGitTagNoArgFixture() error {
	// Isolated git repository only. This does not tag or push the product checkout.
	base, err := os.MkdirTemp("tmp", "git-tag-contract-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(base)
	root, err := filepath.Abs(base)
	if err != nil {
		return err
	}
	repo := filepath.Join(root, "work")
	remote := filepath.Join(root, "remote.git")
	for _, d := range []string{repo, filepath.Join(repo, "bb_config"), filepath.Join(repo, "bb_docs"), filepath.Join(repo, "bb_build"), filepath.Join(repo, "scripts"), filepath.Join(repo, "bin")} {
		if err = os.MkdirAll(d, 0755); err != nil {
			return err
		}
	}
	write := func(path, body string, mode os.FileMode) {
		if err = os.WriteFile(filepath.Join(repo, path), []byte(body), mode); err != nil {
			panic(err)
		}
	}
	src, err := os.ReadFile("git_tag.sh")
	if err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(repo, "git_tag.sh"), src, 0755); err != nil {
		return err
	}
	cleanupSource, err := os.ReadFile("scripts/release_cleanup.sh")
	if err != nil {
		return err
	}
	write("scripts/release_cleanup.sh", string(cleanupSource), 0644)
	write("bb_build/pre_build_config_template.yaml", "project:\n  name: bioBox\n  version: v0.0.1\n", 0644)
	write("bb_build/gen_pre_build_config_linux_amd64.yaml", "project:\n  version: v0.0.1\n", 0644)
	write("bb_build/gen_pre_build_config_linux_arm64.yaml", "project:\n  version: v0.0.1\n", 0644)
	write("bb_config/config.go", "package bb_config\nconst (\n\tProjectVersion  = \"v0.0.1\"\n)\n", 0644)
	write("README.md", "当前正式版是 [v0.0.1](https://github.com/0xdevelop/bioBox/releases/tag/v0.0.1)。\n", 0644)
	write("scripts/gen_pre_build_config.sh", "#!/bin/bash\nset -e\nsed -i -e 's/^\\(  version: \\)v0.0.1$/\\1v0.0.2/' bb_build/gen_pre_build_config_linux_amd64.yaml bb_build/gen_pre_build_config_linux_arm64.yaml\n", 0755)
	write("gen_api_docs.sh", "#!/bin/bash\nset -e\nprintf 'methods for %s\\n' \"$1\" > bb_docs/api_methods.md\n", 0755)
	write("bin/go", `#!/bin/bash
set -euo pipefail
if [[ "$1" != run || "$2" != scripts/gen_release_assets.go ]]; then
  echo "unexpected go invocation: $*" >&2
  exit 1
fi
shift 2
case "$1" in
  version)
    current=$(sed -n 's/^  version: //p' bb_build/pre_build_config_template.yaml | head -n1)
    if [[ "${2:-}" == --tag=* ]]; then
      tag="${2#--tag=}"
      test "$current" = "$tag"
      exit 0
    fi
    printf '%s\n' "$current"
    ;;
  *)
    echo "unexpected gen_release_assets command: $*" >&2
    exit 1
    ;;
esac
`, 0755)
	run := func(dir string, extraEnv []string, args ...string) ([]byte, error) {
		cmd := exec.Command(args[0], args[1:]...)
		cmd.Dir = dir
		cmd.Env = append(append([]string{}, os.Environ()...), extraEnv...)
		return cmd.CombinedOutput()
	}
	if _, err = run(root, nil, "git", "init", "--bare", remote); err != nil {
		return err
	}
	setup := [][]string{
		{"git", "init", "-b", "main", repo},
		{"git", "-C", repo, "config", "user.name", "yerikokay"},
		{"git", "-C", repo, "config", "user.email", "yerikokay@users.noreply.github.com"},
		{"git", "-C", repo, "add", "."},
		{"git", "-C", repo, "commit", "-m", "fixture base"},
		{"git", "-C", repo, "tag", "v0.0.0"},
		{"git", "-C", repo, "tag", "latest"},
		{"git", "-C", repo, "remote", "add", "origin", remote},
		{"git", "-C", repo, "push", "-u", "origin", "HEAD:main", "v0.0.0", "latest"},
	}
	for _, args := range setup {
		if out, e := run("", nil, args...); e != nil {
			return fmt.Errorf("fixture setup failed: %s: %s: %w", strings.Join(args, " "), out, e)
		}
	}
	pathEnv := "PATH=" + filepath.Join(repo, "bin") + string(os.PathListSeparator) + os.Getenv("PATH")
	out, err := run(repo, []string{pathEnv}, "bash", "./git_tag.sh", "--publish", "v0.0.1")
	if err != nil {
		return fmt.Errorf("unexpected failure on invalid flag: %s", out)
	}
	if !strings.Contains(string(out), "Invalid argument") {
		return errors.New("unauthorized --publish flag must fall through to the template invalid-argument path")
	}
	if out, err = run(repo, nil, "git", "rev-parse", "HEAD"); err != nil {
		return err
	}
	before := strings.TrimSpace(string(out))
	if out, err = run(repo, []string{pathEnv}, "bash", "./git_tag.sh", "-get_pre_del_tag_name"); err != nil {
		return fmt.Errorf("pre-delete name failed: %s", out)
	}
	if !strings.Contains(string(out), "0.0.0") {
		return fmt.Errorf("pre-delete name mismatch: %s", out)
	}
	out, err = run(repo, []string{pathEnv}, "bash", "./git_tag.sh")
	if err != nil {
		return fmt.Errorf("no-arg git_tag.sh fixture failed: %s", out)
	}
	if !strings.Contains(string(out), "Complated") {
		return fmt.Errorf("no-arg flow did not complete: %s", out)
	}
	checks := map[string][]string{
		"service-version": {"grep", "-q", `ProjectVersion  = "v0.0.2"`, "bb_config/config.go"},
		"yaml-version":    {"grep", "-qx", "  version: v0.0.2", "bb_build/pre_build_config_template.yaml", "bb_build/gen_pre_build_config_linux_amd64.yaml", "bb_build/gen_pre_build_config_linux_arm64.yaml"},
		"lightweight-tag": {"bash", "-c", "test $(git cat-file -t v0.0.2) = commit"},
		"latest-move":     {"bash", "-c", "test $(git rev-parse latest) = $(git rev-parse v0.0.2)"},
		"old-local-tag":   {"bash", "-c", "! git show-ref --verify --quiet refs/tags/v0.0.0"},
		"release-commit":  {"bash", "-c", "git log -1 --format=%s | grep -q '^Release:--: v0.0.2_'"},
		"changelog":       {"test", "-s", "changelog/v0.0.2.md"},
		"api-docs":        {"test", "-s", "bb_docs/api_methods.md"},
	}
	for name, args := range checks {
		if _, e := run(repo, nil, args...); e != nil {
			return fmt.Errorf("no-arg result failed: %s", name)
		}
	}
	if out, err = run(repo, nil, "git", "rev-parse", "HEAD"); err != nil {
		return err
	}
	if strings.TrimSpace(string(out)) == before {
		return errors.New("no-arg flow did not create the template release commit")
	}
	// Confirm the fixture remote received main and the version tag, and that latest was replaced.
	if _, err = run(remote, nil, "git", "rev-parse", "refs/heads/main", "refs/tags/v0.0.2", "refs/tags/latest"); err != nil {
		return errors.New("fixture remote did not receive the template main/tag/latest pushes")
	}
	return nil
}

func checkNativeFixtures(root string) error {
	// Stub executables exercise preflight branches only; no install and no real compiler run.
	dir := filepath.Join(root, "native-bin")
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	stubs := map[string]string{
		"uname": "if [[ $1 == -s ]]; then echo Linux; else echo \"${FIX_HOST:-aarch64}\"; fi",
		"go":    "case $2 in GOHOSTOS|GOOS) echo linux ;; GOHOSTARCH) echo arm64 ;; GOARCH) echo \"${FIX_GOARCH:-arm64}\" ;; CGO_ENABLED) echo \"${FIX_CGO:-1}\" ;; *) exit 1 ;; esac",
		"gcc":   "echo \"${FIX_GCC:-aarch64-linux-gnu}\"", "bun": ":", "zip": ":", "unzip": ":",
	}
	for n, s := range stubs {
		if err := os.WriteFile(filepath.Join(dir, n), []byte("#!/bin/bash\nset -eu\n"+s+"\n"), 0755); err != nil {
			return err
		}
	}
	abs, err := filepath.Abs(dir)
	if err != nil {
		return err
	}
	for _, tc := range []struct {
		name, env string
		pass      bool
	}{{"native", "FIX_CGO=1", true}, {"host", "FIX_HOST=x86_64", false}, {"goarch", "FIX_GOARCH=amd64", false}, {"cgo", "FIX_CGO=0", false}, {"compiler", "FIX_GCC=x86_64-linux-gnu", false}} {
		cmd := exec.Command("/bin/bash", "scripts/check_native_build.sh", "arm64")
		cmd.Env = []string{"PATH=" + abs, tc.env}
		e := cmd.Run()
		if (e == nil) != tc.pass {
			return fmt.Errorf("native preflight fixture failed: %s", tc.name)
		}
	}
	return nil
}
