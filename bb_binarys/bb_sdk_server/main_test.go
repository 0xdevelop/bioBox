package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestBB_S_VersionAndTestMethod(t *testing.T) {
	if err := bb_s_init(); err != nil {
		t.Fatal(err)
	}
	if got := bb_s_version(); got == "" || !strings.HasPrefix(got, "v") {
		t.Fatalf("unexpected version %q", got)
	}
	body, err := bb_s_call("test", "{}")
	if err != nil {
		t.Fatalf("test method: %v", err)
	}
	if !strings.Contains(body, "request is success") {
		t.Fatalf("unexpected result %s", body)
	}
	var wire map[string]interface{}
	if err = json.Unmarshal([]byte(body), &wire); err != nil {
		t.Fatal(err)
	}
}

func TestBB_S_CallRejectsBadParams(t *testing.T) {
	if _, err := bb_s_call("", "{}"); err == nil {
		t.Fatal("expected empty method to fail")
	}
	if _, err := bb_s_call("test", "[1]"); err == nil {
		t.Fatal("expected non-object params to fail")
	}
}
