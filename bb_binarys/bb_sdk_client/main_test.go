package main

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestBB_C_CallPostsToolsCall(t *testing.T) {
	var gotAuth string
	var gotBody map[string]interface{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotAuth = r.Header.Get("Authorization")
		raw, _ := io.ReadAll(r.Body)
		_ = json.Unmarshal(raw, &gotBody)
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte(`{"jsonrpc":"2.0","id":1,"result":{"ok":true}}`))
	}))
	defer srv.Close()

	if err := bb_c_init(srv.URL); err != nil {
		t.Fatal(err)
	}
	bb_c_set_auth("placeholder-token")
	body, err := bb_c_call("test", `{"x":1}`)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(body, `"ok":true`) {
		t.Fatalf("unexpected body %s", body)
	}
	if gotAuth != "Bearer placeholder-token" {
		t.Fatalf("auth header %q", gotAuth)
	}
	if gotBody["method"] != "tools/call" {
		t.Fatalf("method %v", gotBody["method"])
	}
	params, _ := gotBody["params"].(map[string]interface{})
	if params["name"] != "test" {
		t.Fatalf("params %v", params)
	}
}

func TestBB_C_InitAndParams(t *testing.T) {
	if err := bb_c_init(""); err == nil {
		t.Fatal("expected empty endpoint to fail")
	}
	if err := bb_c_init("/tmp/not-a-url"); err == nil {
		t.Fatal("expected non-http endpoint to fail")
	}
	if _, err := bb_c_call("test", "{}"); err == nil {
		t.Fatal("expected uninitialized call to fail")
	}
}
