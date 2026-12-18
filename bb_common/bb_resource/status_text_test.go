package bb_resource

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
)

func TestFormatNotReadyDistinguishesStates(t *testing.T) {
	s := MisconfiguredSnapshot("protenix.v1", errors.New("unresolved runtime prefix placeholder: /tmp/protenix.env still contains @PREFIX@"))
	msg := FormatNotReady(s)
	if s.State != "misconfigured" || !strings.Contains(msg, "@PREFIX@") || strings.Contains(msg, "inspect configured manifest/integrity") {
		t.Fatalf("misconfigured message=%q", msg)
	}
	s = Snapshot{Set: "protenix.v1", State: "download_disabled", Missing: []string{"/prefix/data/checkpoint/model.pt"}}
	msg = FormatNotReady(s)
	if !strings.Contains(msg, "download is disabled") || !strings.Contains(msg, "/prefix/data/checkpoint/model.pt") {
		t.Fatalf("download_disabled message=%q", msg)
	}
}

func TestResourceStatusTracksManifest(t *testing.T) {
	root, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	body := []byte("fixture")
	a, b := spec("a.dat", "", body), spec("b.dat", "", body)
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
	check("download_disabled", pathA, pathB)
	if err := os.WriteFile(pathA, body, 0600); err != nil {
		t.Fatal(err)
	}
	check("download_disabled", pathB)
	cfg.Files = []File{a}
	check("ready")
	cfg.Files = append(cfg.Files, b)
	cfg.Download.DownloadEnabled = true
	s := check("awaiting_confirmation", pathB)
	if err := os.Remove(pathA); err != nil {
		t.Fatal(err)
	}
	for _, state := range []string{"downloading", "failed"} {
		s.State = state
		if err := c.persist(s); err != nil {
			t.Fatal(err)
		}
		check(state, pathA, pathB)
	}
	if err := os.WriteFile(pathA, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	if s, err := c.Status(context.Background(), "fixture"); !errors.Is(err, ErrIntegrity) || s.State != "invalid" {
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
	if rc != 3 || !strings.Contains(out.String(), "缺少 1 项") || strings.Contains(out.String(), snapshot.Token) ||
		strings.Contains(out.String(), "private-file") || stderr.Len() != 0 {
		t.Fatal("expected a redacted, non-ready installation summary")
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
			cfg := &Config{Enabled: true, Files: []File{spec("missing.dat", "", []byte("fixture"))}}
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
