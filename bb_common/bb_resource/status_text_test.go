package bb_resource

import (
	"archive/tar"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"
	"testing"
)

func TestFormatNotReadyDistinguishesStates(t *testing.T) {
	s := MisconfiguredSnapshot("protenix.v1", errors.New("unresolved runtime prefix placeholder: /tmp/protenix.env still contains @PREFIX@"))
	msg := FormatNotReady(s)
	if s.State != "misconfigured" || !strings.Contains(msg, "@PREFIX@") || strings.Contains(msg, "inspect configured manifest/integrity") {
		t.Fatalf("misconfigured message=%q", msg)
	}
	s = Snapshot{
		Set:            "protenix.v1",
		State:          "download_disabled",
		Missing:        []string{"/prefix/data/checkpoint/model.pt", "/prefix/data/common/components.cif"},
		MissingSources: []string{"/prefix/data/common/components.cif"},
	}
	msg = FormatNotReady(s)
	if !strings.Contains(msg, "下载已关闭") || !strings.Contains(msg, "cli_cfg.protenix.resources.download.download_enabled") ||
		!strings.Contains(msg, "/prefix/data/checkpoint/model.pt") ||
		!strings.Contains(msg, "/prefix/data/common/components.cif  [缺少有效来源]") {
		t.Fatalf("download_disabled message=%q", msg)
	}
}

func TestResourceStatusTracksManifest(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	body := []byte("fixture")
	a, b := spec("a.dat", "https://fixture.invalid/a", body), spec("b.dat", "https://fixture.invalid/b", body)
	cfg := &Config{Enabled: true, Files: []File{a, b}}
	c := Controller{Root: root, Sets: map[string]*Config{"fixture": cfg}}
	check := func(state string, missing ...string) Snapshot {
		t.Helper()
		s, err := c.Status(context.Background(), "fixture")
		if err != nil || s.State != state || !slices.Equal(s.Missing, missing) {
			t.Fatalf("state=%s missing=%v want %s %v err=%v", s.State, s.Missing, state, missing, err)
		}
		return s
	}
	pathA, pathB := filepath.Join(root, a.Path), filepath.Join(root, b.Path)
	disabled := check("download_disabled", pathA, pathB)
	if len(disabled.MissingSources) != 0 || !strings.Contains(disabled.Message, "核对下载策略") ||
		!strings.Contains(disabled.Guidance, "重启对应的用户服务") || strings.Contains(disabled.Message, "整组无法下载") {
		t.Fatal("policy-only diagnostic should distinguish file refresh from a config change")
	}
	if err := os.WriteFile(pathA, body, 0600); err != nil {
		t.Fatal(err)
	}
	check("download_disabled", pathB)
	cfg.Files = []File{a}
	if ready := check("ready"); ready.Guidance != "" || len(ready.MissingSources) != 0 {
		t.Fatal("verified local files should not show a download policy warning")
	}
	cfg.Files = append(cfg.Files, b)
	cfg.Download.DownloadEnabled = true
	s := check("awaiting_confirmation", pathB)
	if err := os.Remove(pathA); err != nil {
		t.Fatal(err)
	}
	for _, state := range []string{"downloading", "failed", "cancelled"} {
		s.State = state
		if err := c.persist(s); err != nil {
			t.Fatal(err)
		}
		if state == "downloading" {
			release, err := lock(context.Background(), c.statePath(s.Token)+".lock")
			if err != nil {
				t.Fatal(err)
			}
			func() {
				defer release()
				if current := check(state, pathA, pathB); current.CanPrepare {
					t.Fatal("active transfer must not accept another preparation")
				}
			}()
			state = "interrupted"
		}
		if current := check(state, pathA, pathB); !current.CanPrepare {
			t.Fatalf("inactive %s did not permit a new confirmation", state)
		}
	}
	if err := os.WriteFile(pathA, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	if s, err := c.Status(context.Background(), "fixture"); !errors.Is(err, ErrIntegrity) || s.State != "invalid" ||
		s.InvalidFile != pathA || !strings.Contains(resourceStatusText(s), pathA) || strings.Contains(s.Message, pathA) || s.CanPrepare {
		t.Fatalf("corrupted file reported as %s, err=%v", s.State, err)
	}
}

func TestResourceStatusOutput(t *testing.T) {
	cfg := &Config{Enabled: true, Files: []File{spec("private-file", "", []byte("fixture"))}}
	c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
	var out, stderr bytes.Buffer
	rc := RunCLI(context.Background(), c, []string{"status", "fixture"}, nil, &out, &stderr, true)
	var snapshot Snapshot
	if rc != 0 || json.Unmarshal(out.Bytes(), &snapshot) != nil || len(snapshot.Missing) != 1 || snapshot.Token == "" || stderr.Len() != 0 {
		t.Fatal("redirected status must produce one JSON response without duplicate diagnostics")
	}
	out.Reset()
	rc = RunCLI(context.Background(), c, []string{"status", "fixture", "--summary"}, nil, &out, &stderr, false)
	if rc != 3 || out.String() != snapshot.Message+"\n" || !strings.Contains(out.String(), "缺少 1 项") || strings.Contains(out.String(), snapshot.Token) ||
		strings.Contains(out.String(), "private-file") || stderr.Len() != 0 {
		t.Fatal("expected a redacted, non-ready installation summary")
	}
}

func TestResourceMissingSourceBlocksWholeSet(t *testing.T) {
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		hits.Add(1)
		w.WriteHeader(http.StatusServiceUnavailable)
	}))
	defer srv.Close()
	body := []byte("fixture")
	cfg := &Config{Enabled: true, Files: []File{spec("first", srv.URL, body), spec("local", "", body)}}
	c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
	ctx := context.Background()
	for _, enabled := range []bool{false, true} {
		cfg.Download.DownloadEnabled = enabled
		s, err := c.Status(ctx, "fixture")
		if err != nil || s.CanPrepare || len(s.MissingSources) != 1 || len(s.Missing) != 2 || !strings.Contains(resourceStatusText(s), "缺少有效来源") {
			t.Fatalf("wrong source diagnostics: %s, %v", s.State, err)
		}
		if !strings.Contains(s.Message, "缺少 2 项资源，其中 1 项没有有效来源") || !strings.Contains(s.Message, "整组无法下载") ||
			strings.Contains(s.Message, "下载已关闭") == enabled || !strings.Contains(s.Guidance, "可信 URL 与 SHA256") ||
			!strings.Contains(resourceStatusText(s), s.Guidance) || strings.Contains(s.Guidance, "显式开启") {
			t.Fatal("source and policy diagnostics disagree")
		}
		if enabled && s.State != "source_missing" || !enabled && s.State != "download_disabled" {
			t.Fatalf("state %s for enabled=%t", s.State, enabled)
		}
		in := strings.NewReader("yes\n")
		var out, stderr bytes.Buffer
		if rc := RunCLI(ctx, c, []string{"prepare", "fixture"}, in, &out, &stderr, true); rc != 3 || in.Len() == 0 || strings.Contains(stderr.String(), "[yes/no]") {
			t.Fatal("blocked CLI asked for consent")
		}
		if !strings.Contains(stderr.String(), s.Guidance) || strings.Contains(stderr.String(), s.Token) || strings.Contains(stderr.String(), c.Root) {
			t.Fatal("non-interactive preparation should expose only safe guidance on stderr")
		}
		if _, err := c.Prepare(ctx, "fixture", s.Token); err == nil || hits.Load() != 0 {
			t.Fatal("started a transfer before checking the complete set")
		}
	}
	if err := os.WriteFile(filepath.Join(c.Root, "local"), body, 0600); err != nil {
		t.Fatal(err)
	}
	if s, err := c.Status(ctx, "fixture"); err != nil || !s.CanPrepare || len(s.MissingSources) != 0 || hits.Load() != 0 {
		t.Fatal("valid local file should not require a network source")
	}
	cfg.Download.Parallelism = 17
	if s, err := c.Status(ctx, "fixture"); err == nil || s.CanPrepare || s.State != "misconfigured" || hits.Load() != 0 {
		t.Fatal("invalid transfer settings offered confirmation")
	}
}

func TestResourceArchiveRejectsMemberDigest(t *testing.T) {
	body := []byte("fixture")
	file := spec("member", "", body)
	file.Archive = &TarSource{URL: "https://example.invalid/fixture.tar", Entry: "member"}
	cfg := &Config{Enabled: true, Files: []File{file}, Download: Options{DownloadEnabled: true}}
	c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
	for _, digest := range []string{"", file.SHA256, strings.ToUpper(file.SHA256)} {
		file.Archive.SHA256 = digest
		s, err := c.Status(t.Context(), "fixture")
		if err != nil || s.State != "source_missing" || s.CanPrepare || len(s.MissingSources) != 1 ||
			!strings.Contains(s.Guidance, "整包与包内文件") {
			t.Fatalf("incomplete archive evidence: state=%s err=%v", s.State, err)
		}
		if _, err := c.Prepare(t.Context(), "fixture", s.Token); !errors.Is(err, ErrResourceSourceMissing) {
			t.Fatalf("incomplete archive accepted: %v", err)
		}
	}
	file.Archive.SHA256 = strings.Repeat("a", 64)
	if err := validateArchive(file); err != nil {
		t.Fatalf("independent archive digest rejected: %v", err)
	}
	file.Archive.SHA256 = ""
	if err := os.WriteFile(filepath.Join(c.Root, file.Path), body, 0600); err != nil {
		t.Fatal(err)
	}
	if s, err := c.Status(t.Context(), "fixture"); err != nil || s.State != "ready" || len(s.MissingSources) != 0 {
		t.Fatalf("local file should only need its own digest: state=%s err=%v", s.State, err)
	}
}

func TestResourcePartialStatusIsReadOnly(t *testing.T) {
	o := &origin{body: bytes.Repeat([]byte("a"), 4096), etag: `"v1"`}
	o.broken.Store(true)
	var hits atomic.Int64
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hits.Add(1)
		o.serve(w, r)
	}))
	defer srv.Close()
	cfg := &Config{Enabled: true, Files: []File{spec("file", srv.URL, o.body)}, Download: opts()}
	cfg.Download.Parallelism = 1
	c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
	ctx := context.Background()
	s, err := c.Status(ctx, "fixture")
	if err != nil || !s.CanPrepare || hits.Load() != 0 {
		t.Fatal("status contacted origin or denied a valid set")
	}
	if _, err := c.Prepare(ctx, "fixture", s.Token); err == nil {
		t.Fatal("expected interrupted fixture")
	}
	count := hits.Load()
	s, err = c.Status(ctx, "fixture")
	if err != nil || s.State != "failed" || !s.CanPrepare || len(s.Partials) != 1 || s.Partials[0].State != "pending_verification" || s.Partials[0].Bytes != 100 || s.Partials[0].Total != 4096 {
		t.Fatalf("wrong local observation: %s %v, %v", s.State, s.Partials, err)
	}
	if strings.Contains(resourceStatusText(s), s.Token) || strings.Contains(resourceStatusText(s), srv.URL) {
		t.Fatal("terminal exposed confirmation or source")
	}
	cfg.Files[0].URL += "/changed"
	s, err = c.Status(ctx, "fixture")
	if err != nil || len(s.Partials) != 1 || s.Partials[0].State != "restart" || !strings.Contains(resourceStatusText(s), "需重新开始") {
		t.Fatal("changed source was treated as resumable")
	}
	cfg.Files[0].URL = srv.URL
	if s, err = c.Status(ctx, "fixture"); err != nil || len(s.Partials) != 1 || s.Partials[0].Bytes != 100 || hits.Load() != count {
		t.Fatal("status discarded parts or contacted the origin")
	}
	dir := filepath.Join(c.Root, "file.prepare")
	if err := os.WriteFile(partPath(dir, 1), make([]byte, cfg.Download.ChunkSize+1), 0600); err != nil {
		t.Fatal(err)
	}
	if s, err = c.Status(ctx, "fixture"); err != nil || len(s.Partials) != 1 || s.Partials[0].Bytes != 100 || s.Partials[0].State != "pending_verification" {
		t.Fatal("one oversized part must not invalidate other parts")
	}
	manifest := filepath.Join(dir, "manifest.json")
	data, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(manifest, append(data, '\n'), 0600); err != nil {
		t.Fatal(err)
	}
	if s, err = c.Status(ctx, "fixture"); err != nil || len(s.Partials) != 1 || s.Partials[0].State != "restart" || hits.Load() != count {
		t.Fatal("status disagrees with the transfer's byte-for-byte manifest check")
	}
}

func TestResourcePrepareConsent(t *testing.T) {
	for _, tc := range []struct {
		name, input, state string
		enabled, tty, ask  bool
	}{
		{"disabled", "yes\n", "download_disabled", false, true, false},
		{"redirected", "yes\n", "awaiting_confirmation", true, false, false},
		{"declined", "no\n", "awaiting_confirmation", true, true, true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			cfg := &Config{Enabled: true, Files: []File{spec("missing.dat", "https://fixture.invalid/file", []byte("fixture"))}}
			cfg.Download.DownloadEnabled = tc.enabled
			c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
			in := strings.NewReader(tc.input)
			var stdout, stderr bytes.Buffer
			rc := RunCLI(context.Background(), c, []string{"prepare", "fixture"}, in, &stdout, &stderr, tc.tty)
			var snapshot Snapshot
			if err := json.Unmarshal(stdout.Bytes(), &snapshot); err != nil {
				t.Fatal(err)
			}
			if rc != 3 || snapshot.State != tc.state || len(snapshot.Missing) != 1 || snapshot.Token == "" {
				t.Fatalf("prepare rc=%d state=%s missing=%d", rc, snapshot.State, len(snapshot.Missing))
			}
			if strings.Contains(stderr.String(), "[yes/no]") != tc.ask || (in.Len() == 0) != tc.ask {
				t.Fatalf("unexpected prompt or stdin consumption, remaining=%d", in.Len())
			}
			if stderr.Len() == 0 || strings.Contains(stderr.String(), snapshot.Token) {
				t.Fatal("expected a human-readable explanation without the confirmation fingerprint")
			}
		})
	}
}

func TestResourceTransferTerminalAndRedirect(t *testing.T) {
	s := Snapshot{FileCount: 5, FileName: "components.cif", State: "downloading", Bytes: 49152, Total: 490777362}
	var tty, log bytes.Buffer
	terminal := resourceCLIProgress{out: &tty, terminal: true}
	redirect := resourceCLIProgress{out: &log}
	for _, writer := range []*resourceCLIProgress{&terminal, &redirect} {
		writer.write(s)
		next := s
		next.Bytes, next.BytesPerSecond = 1<<20, 1<<20
		writer.write(next)
		next.State, next.Bytes, next.BytesPerSecond = "verifying", s.Total, 0
		writer.write(next)
	}
	if strings.Count(tty.String(), "\r") != 3 || strings.Contains(tty.String(), "\n") ||
		!strings.Contains(tty.String(), "[1/5] 下载中  48 KiB / 468 MiB  0.01%") ||
		!strings.Contains(tty.String(), "1 MiB/s") || !strings.Contains(tty.String(), "components.cif") {
		t.Fatal("终端应在同一行显示当前文件、单位、比例和采样速率")
	}
	if strings.ContainsAny(log.String(), "\x1b\r") || strings.Count(log.String(), "\n") != 2 || !strings.Contains(log.String(), "校验文件") {
		t.Fatal("重定向仅应输出文件和阶段变化")
	}
}

func TestResourceArchiveSharesTransferAndReportsEachMember(t *testing.T) {
	var archive bytes.Buffer
	tw := tar.NewWriter(&archive)
	files := []File{}
	for _, name := range []string{"one.bin", "two.bin"} {
		body := bytes.Repeat([]byte(name), 8192)
		if err := tw.WriteHeader(&tar.Header{Name: name, Size: int64(len(body)), Mode: 0600}); err != nil {
			t.Fatal(err)
		}
		if _, err := tw.Write(body); err != nil {
			t.Fatal(err)
		}
		files = append(files, spec(name, "", body))
	}
	if err := tw.Close(); err != nil {
		t.Fatal(err)
	}
	o := &origin{body: archive.Bytes(), etag: `"archive-v1"`}
	srv := httptest.NewServer(http.HandlerFunc(o.serve))
	defer srv.Close()
	blob := spec("fixture.tar", srv.URL, o.body)
	for i, f := range files {
		files[i].Archive = &TarSource{Entry: f.Path, URL: blob.URL, SHA256: blob.SHA256, Size: blob.Size}
	}
	cfg := &Config{Enabled: true, Files: files, Download: Options{DownloadEnabled: true}}
	c := Controller{Root: t.TempDir(), Sets: map[string]*Config{"fixture": cfg}}
	start, err := c.Status(t.Context(), "fixture")
	if err != nil || !start.CanPrepare {
		t.Fatalf("准备前状态 %s: %v", start.State, err)
	}
	seen := make(map[string]bool)
	done, err := c.resourcePrepare(t.Context(), "fixture", start.Token, func(s Snapshot) {
		observed, e := c.Status(t.Context(), "fixture")
		if e != nil || observed.State != s.State || observed.FileName != s.FileName || observed.FileCount != 2 ||
			observed.Bytes != s.Bytes || observed.Total != s.Total || observed.ProgressText != resourceProgressText(s) {
			t.Fatalf("资源查询与终端观测不一致: %s/%s %s/%s: %v", observed.State, s.State, observed.FileName, s.FileName, e)
		}
		if s.State == "archive_downloading" && (s.File != 0 || s.Total != blob.Size) {
			t.Fatal("归档应由第一个成员获取，按归档长度报告")
		}
		if s.State == "extracting" && s.Total != files[s.File].Size {
			t.Fatal("提取进度必须按当前成员长度报告")
		}
		if s.State == "file_ready" && (s.Total != files[s.File].Size || s.Bytes != s.Total || observed.CanPrepare) {
			t.Fatal("单个文件通过校验时集合仍持锁")
		}
		seen[s.State+":"+s.FileName] = true
	})
	if err != nil || done.State != "ready" || o.gets.Load() != 1 || !seen["archive_downloading:one.bin"] || !seen["archive_verifying:two.bin"] ||
		!seen["extracting:two.bin"] || !seen["file_ready:one.bin"] || !seen["file_ready:two.bin"] {
		t.Fatalf("归档复用或阶段不符: %s GET=%d phases=%v err=%v", done.State, o.gets.Load(), seen, err)
	}
}
