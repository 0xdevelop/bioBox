package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"unsafe"

	"github.com/0xdevelop/bioBox/bb_ability"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_executer"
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
	bb_s_once     sync.Once
	bb_s_init_err error
	bb_s_ready    bool
	bb_s_auth_mu  sync.RWMutex
	bb_s_auth_tok string
)

func bb_s_version() string {
	return bb_config.ProjectVersion
}

func bb_s_set_auth(token string) {
	bb_s_auth_mu.Lock()
	bb_s_auth_tok = token
	bb_s_auth_mu.Unlock()
}

func bb_s_auth() string {
	bb_s_auth_mu.RLock()
	defer bb_s_auth_mu.RUnlock()
	return bb_s_auth_tok
}

func bb_s_init() error {
	bb_s_once.Do(func() {
		bb_ability.LoadAbilityAPIMethods()
		bb_s_ready = true
	})
	return bb_s_init_err
}

func bb_s_call(method, paramsJSON string) (string, error) {
	if err := bb_s_init(); err != nil {
		return "", err
	}
	method = strings.TrimSpace(method)
	if method == "" {
		return "", errSDK("method is required")
	}
	arguments, err := bb_s_parse_params(paramsJSON)
	if err != nil {
		return "", err
	}
	if token := bb_s_auth(); token != "" {
		if _, exists := arguments["jwt_token"]; !exists {
			arguments["jwt_token"] = token
		}
	}
	params := map[string]interface{}{
		"name":      method,
		"arguments": arguments,
	}
	result, err := bb_api_executer.APIExecuter(context.Background(), bb_api_executer.ToolsCallMethod, params, "")
	if err != nil {
		return "", err
	}
	body, err := json.Marshal(result)
	if err != nil {
		return "", err
	}
	return string(body), nil
}

func bb_s_parse_params(paramsJSON string) (map[string]interface{}, error) {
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

func bb_s_c_out(out **C.char, value string) C.int {
	if out == nil {
		return 1
	}
	*out = C.CString(value)
	return 0
}

func bb_s_c_err(outErr **C.char, err error) C.int {
	if outErr != nil && err != nil {
		*outErr = C.CString(err.Error())
	}
	return 1
}

//export BB_S_Init
func BB_S_Init() C.int {
	if err := bb_s_init(); err != nil {
		return 1
	}
	return 0
}

//export BB_S_SetAuth
func BB_S_SetAuth(token *C.char) C.int {
	bb_s_set_auth(C.GoString(token))
	return 0
}

//export BB_S_Version
func BB_S_Version(out **C.char) C.int {
	return bb_s_c_out(out, bb_s_version())
}

//export BB_S_BuildInfo
func BB_S_BuildInfo(out **C.char) C.int {
	if mBuildInfo == "" {
		return 1
	}
	return bb_s_c_out(out, mBuildInfo+"\n")
}

//export BB_S_Call
func BB_S_Call(method, paramsJSON *C.char, outJSON, outErr **C.char) C.int {
	body, err := bb_s_call(C.GoString(method), C.GoString(paramsJSON))
	if err != nil {
		return bb_s_c_err(outErr, err)
	}
	return bb_s_c_out(outJSON, body)
}

//export BB_S_Free
func BB_S_Free(p *C.char) {
	if p != nil {
		C.free(unsafe.Pointer(p))
	}
}

func main() {}
