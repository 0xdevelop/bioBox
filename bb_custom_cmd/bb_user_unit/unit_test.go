package bb_user_unit

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestBBUserUnitReloadChecksOwnershipBeforeRestart(t *testing.T) {
	dir := t.TempDir()
	exe := filepath.Join(dir, "bioBox")
	unit := filepath.Join(dir, "bioBox.service")
	text := "ExecStart=" + exe + "\nWorkingDirectory=" + dir + "\n"
	if err := os.WriteFile(unit, []byte(text), 0600); err != nil {
		t.Fatal(err)
	}
	var calls []string
	loaded := exe
	run := func(action string, args ...string) ([]byte, error) {
		calls = append(calls, action)
		switch action {
		case "show":
			if args[len(args)-1] != filepath.Base(unit) {
				t.Fatalf("unexpected unit: %q", args)
			}
			return fmt.Appendf(nil, "LoadState=loaded\nActiveState=active\nNeedDaemonReload=no\nFragmentPath=%s\nWorkingDirectory=%s\nExecStart={ path=%s ; }\n", unit, dir, loaded), nil
		case "daemon-reload":
			loaded = "/other/bioBox"
			return nil, nil
		}
		t.Fatalf("unexpected service action: %s %q", action, args)
		return nil, nil
	}
	owner, err := BBUserUnitResolve(dir, exe, run)
	if err != nil {
		t.Fatal(err)
	}
	if err := owner.Sync(); err == nil || !slices.Equal(calls, []string{"show", "daemon-reload", "show"}) {
		t.Fatalf("unit changed on reload: %v %v", calls, err)
	}
}

func TestBBUserUnitTargetRecord(t *testing.T) {
	// 声明跨越读取边界，且提到能力名的普通文字不能视为声明。
	for _, tc := range []struct {
		data string
		want bool
	}{
		{strings.Repeat("x", bbUserUnitReadSize-1) + bbUserUnitRecord, true},
		{BBUserUnitCapability, false},
		{strings.TrimSuffix(bbUserUnitRecord, "\x00"), false},
	} {
		if err := BBUserUnitCheckPrefixTarget(strings.NewReader(tc.data)); (err == nil) != tc.want {
			t.Fatalf("record length=%d: want compatible=%t, error %v", len(tc.data), tc.want, err)
		}
	}
	file, err := os.CreateTemp(t.TempDir(), "unreadable")
	if err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	if err := BBUserUnitCheckPrefixTarget(file); !errors.Is(err, os.ErrClosed) {
		t.Fatalf("read failure lost: %v", err)
	}
}
