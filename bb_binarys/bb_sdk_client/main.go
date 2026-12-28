package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"strings"
	"sync"
	"time"
	"unsafe"

	"github.com/0xdevelop/bioBox/bb_config"
)

var (
	mGitCommitHash string
	mGitCommitTime string
	mGoVersion     string
	mPackageOS     string
	mPackageTime   string
	mRunMode       string
	mBuildInfo     string
)

var (
	bb_c_mu       sync.RWMutex
	bb_c_endpoint string
	bb_c_auth_tok string
	bb_c_client   = &http.Client{Timeout: 120 * time.Second}
	bb_c_id       uint64
)

func bb_c_version() string {
	return bb_config.ProjectVersion
}

func bb_c_init(endpoint string) error {
	endpoint = strings.TrimSpace(endpoint)
	if endpoint == "" {
		return errSDK("endpoint is required")
	}
	if !strings.HasPrefix(endpoint, "http://") && !strings.HasPrefix(endpoint, "https://") {
		return errSDK("endpoint must be an http or https URL")
	}
	bb_c_mu.Lock()
	bb_c_endpoint = strings.TrimRight(endpoint, "/")
	bb_c_mu.Unlock()
	return nil
}

func bb_c_set_auth(token string) {
	bb_c_mu.Lock()
	bb_c_auth_tok = token
	bb_c_mu.Unlock()
}

func bb_c_state() (endpoint, token string) {
	bb_c_mu.RLock()
	defer bb_c_mu.RUnlock()
	return bb_c_endpoint, bb_c_auth_tok
}

func bb_c_next_id() uint64 {
	bb_c_mu.Lock()
	defer bb_c_mu.Unlock()
	bb_c_id++
	return bb_c_id
}

func bb_c_call(method, paramsJSON string) (string, error) {
	method = strings.TrimSpace(method)
	if method == "" {
		return "", errSDK("method is required")
	}
	arguments, err := bb_c_parse_params(paramsJSON)
	if err != nil {
		return "", err
	}
	endpoint, token := bb_c_state()
	if endpoint == "" {
		return "", errSDK("client is not initialized")
	}
	reqID := bb_c_next_id()
	payload, err := json.Marshal(map[string]interface{}{
		"jsonrpc": "2.0",
		"id":      reqID,
		"method":  "tools/call",
		"params": map[string]interface{}{
			"name":      method,
			"arguments": arguments,
		},
	})
	if err != nil {
		return "", err
	}
	req, err := http.NewRequest(http.MethodPost, endpoint+"/", bytes.NewReader(payload))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := bb_c_client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	if err != nil {
		return "", err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return "", errSDK(fmt.Sprintf("http %d: %s", resp.StatusCode, strings.TrimSpace(string(body))))
	}
	return string(body), nil
}

func bb_c_parse_params(paramsJSON string) (map[string]interface{}, error) {
	paramsJSON = strings.TrimSpace(paramsJSON)
	if paramsJSON == "" {
		return map[string]interface{}{}, nil
	}
	var arguments map[string]interface{}
	if err := json.Unmarshal([]byte(paramsJSON), &arguments); err != nil {
		return nil, errSDK("params must be a JSON object")
	}
	if arguments == nil {
		arguments = map[string]interface{}{}
	}
	return arguments, nil
}

type sdkError struct{ msg string }

func errSDK(msg string) error { return sdkError{msg: msg} }

func (e sdkError) Error() string { return e.msg }

func bb_c_c_out(out **C.char, value string) C.int {
	if out == nil {
		return 1
	}
	*out = C.CString(value)
	return 0
}

func bb_c_c_err(outErr **C.char, err error) C.int {
	if outErr != nil && err != nil {
		*outErr = C.CString(err.Error())
	}
	return 1
}

//export BB_C_Init
func BB_C_Init(endpoint *C.char) C.int {
	if err := bb_c_init(C.GoString(endpoint)); err != nil {
		return 1
	}
	return 0
}

//export BB_C_SetAuth
func BB_C_SetAuth(token *C.char) C.int {
	bb_c_set_auth(C.GoString(token))
	return 0
}

//export BB_C_Version
func BB_C_Version(out **C.char) C.int {
	return bb_c_c_out(out, bb_c_version())
}

//export BB_C_BuildInfo
func BB_C_BuildInfo(out **C.char) C.int {
	if mBuildInfo == "" {
		return 1
	}
	return bb_c_c_out(out, mBuildInfo+"\n")
}

//export BB_C_Call
func BB_C_Call(method, paramsJSON *C.char, outJSON, outErr **C.char) C.int {
	body, err := bb_c_call(C.GoString(method), C.GoString(paramsJSON))
	if err != nil {
		return bb_c_c_err(outErr, err)
	}
	return bb_c_c_out(outJSON, body)
}

//export BB_C_Free
func BB_C_Free(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func main() {}
