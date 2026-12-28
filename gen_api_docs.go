//go:build ignore

package main

import (
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"

	"github.com/0xdevelop/bioBox/bb_ability"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_supported_methods"
	"github.com/0xdevelop/bioBox/bb_config"
)

const methodsDocPath = "bb_docs/api_methods.md"

func main() {
	version := bb_config.ProjectVersion
	if len(os.Args) > 1 && os.Args[1] != "" {
		version = os.Args[1]
	}

	bb_ability.LoadAbilityAPIMethods()
	methods := bb_api_supported_methods.Methods()
	if len(methods) == 0 {
		fail("method registry is empty")
	}

	if err := writeMethodsDoc(methods, version); err != nil {
		fail(err.Error())
	}
	fmt.Printf(
		"[gen_api_docs] wrote %s (%s, %d methods)\n",
		methodsDocPath, version, len(methods),
	)
}

func fail(message string) {
	fmt.Fprintf(os.Stderr, "[gen_api_docs] FAIL: %s\n", message)
	os.Exit(1)
}

// docSection 是生成文档的一个 H1 编号节：固定说明节、独立方法节（如 test）或功能域分组节。
type docSection struct {
	title        string
	fixedBody    string
	singleMethod *bb_api_supported_methods.SupportedMethod
	methods      []bb_api_supported_methods.SupportedMethod
}

func writeMethodsDoc(methods []bb_api_supported_methods.SupportedMethod, version string) error {
	errorCodeTable, err := renderErrorCodeTable()
	if err != nil {
		return err
	}
	sections := []*docSection{
		{title: "统一调用方式", fixedBody: unifiedCallBody},
		{title: "业务错误码", fixedBody: errorCodeTable},
	}
	// 方法按名字前缀归组（auth.* → Auth）；无点方法（test）独立成节。分组顺序 = 注册表首次出现顺序。
	groupsByTitle := map[string]*docSection{}
	for _, method := range methods {
		prefix, _, hasGroup := strings.Cut(method.Name, ".")
		if !hasGroup {
			sections = append(sections, &docSection{title: method.Name, singleMethod: &method})
			continue
		}
		groupTitle := strings.ToUpper(prefix[:1]) + prefix[1:]
		group, exists := groupsByTitle[groupTitle]
		if !exists {
			group = &docSection{title: groupTitle}
			groupsByTitle[groupTitle] = group
			sections = append(sections, group)
		}
		group.methods = append(group.methods, method)
	}

	// 不生成 TOC 块：目录职责在渲染端（IDE 大纲 / docs_api 页左侧分类树），编号 H1/H2 承担结构。
	var doc strings.Builder
	fmt.Fprintf(
		&doc,
		"> 本文件由 `gen_api_docs.sh` 从方法注册表生成（%s，共 %d 个方法），禁止手改；新增方法后重新执行生成。\n",
		version, len(methods),
	)

	for sectionIndex, section := range sections {
		fmt.Fprintf(&doc, "\n# %d. %s\n", sectionIndex+1, section.title)
		doc.WriteString(section.fixedBody)
		if section.singleMethod != nil {
			if err = renderMethodBody(&doc, section.singleMethod); err != nil {
				return err
			}
		}
		for methodIndex, method := range section.methods {
			fmt.Fprintf(&doc, "\n## %d.%d. %s\n", sectionIndex+1, methodIndex+1, method.Name)
			if err = renderMethodBody(&doc, &method); err != nil {
				return err
			}
		}
	}
	return os.WriteFile(methodsDocPath, []byte(doc.String()), 0644)
}

func renderMethodBody(doc *strings.Builder, method *bb_api_supported_methods.SupportedMethod) error {
	access := "需要凭证"
	switch {
	case method.Public:
		access = "免统一鉴权"
	case method.RequireAdmin:
		access = "需要管理员身份"
	}
	fmt.Fprintf(doc, "\n**默认准入**　%s。\n", access)
	if method.Description != "" {
		doc.WriteString("\n")
		doc.WriteString(method.Description)
		doc.WriteString("\n")
	}
	if method.Async {
		doc.WriteString("\n异步方法：受理后返回 `task_id`，进度与结果经任务查询方法读取。\n")
	}
	if method.InputSchema != nil {
		if err := renderArgumentsExample(doc, method); err != nil {
			return err
		}
		schema, err := json.MarshalIndent(method.InputSchema, "", "  ")
		if err != nil {
			return fmt.Errorf("encode InputSchema of %s: %w", method.Name, err)
		}
		doc.WriteString("\n`arguments` JSON Schema（约束说明，非请求体；`required` 数组 = 必填字段清单）：\n\n```json\n")
		doc.Write(schema)
		doc.WriteString("\n```\n")
	}
	return nil
}

// renderArgumentsExample 从 InputSchema 生成 arguments 传参举例：只展开必填字段
// （enum 取首值、date-time 给样例、其余用 <字段名> 占位），可选字段单独列名。
func renderArgumentsExample(doc *strings.Builder, method *bb_api_supported_methods.SupportedMethod) error {
	properties, _ := method.InputSchema["properties"].(map[string]interface{})
	var required []string
	if rawRequired, exists := method.InputSchema["required"]; exists {
		typedRequired, typedOK := rawRequired.([]string)
		if !typedOK {
			return fmt.Errorf("malformed required list in InputSchema of %s", method.Name)
		}
		required = typedRequired
	}
	example := map[string]interface{}{}
	for _, name := range required {
		example[name] = examplePlaceholder(name, properties[name])
	}
	optionalNames := make([]string, 0)
	for name := range properties {
		if example[name] == nil {
			optionalNames = append(optionalNames, "`"+name+"`")
		}
	}
	sort.Strings(optionalNames)

	var exampleBuffer bytes.Buffer
	exampleEncoder := json.NewEncoder(&exampleBuffer)
	exampleEncoder.SetEscapeHTML(false)
	exampleEncoder.SetIndent("", "  ")
	if err := exampleEncoder.Encode(example); err != nil {
		return fmt.Errorf("encode arguments example of %s: %w", method.Name, err)
	}
	doc.WriteString("\n`arguments` 传参举例（仅含必填字段）：\n\n```json\n")
	doc.WriteString(strings.TrimRight(exampleBuffer.String(), "\n"))
	doc.WriteString("\n```\n")
	if len(optionalNames) > 0 {
		fmt.Fprintf(doc, "\n可选字段：%s。\n", strings.Join(optionalNames, "、"))
	}
	return nil
}

// examplePlaceholder 按字段 schema 造举例值：enum 取首值、date-time 给固定样例、其余 <字段名> 占位。
func examplePlaceholder(name string, rawPropertySchema interface{}) interface{} {
	propertySchema, ok := rawPropertySchema.(map[string]interface{})
	if !ok {
		return "<" + name + ">"
	}
	if enumValues, exists := propertySchema["enum"].([]interface{}); exists && len(enumValues) > 0 {
		return enumValues[0]
	}
	if enumValues, exists := propertySchema["enum"].([]string); exists && len(enumValues) > 0 {
		return enumValues[0]
	}
	if format, exists := propertySchema["format"].(string); exists && format == "date-time" {
		return "2026-01-02T15:04:05Z"
	}
	return "<" + name + ">"
}

func renderErrorCodeTable() (string, error) {
	var table strings.Builder
	table.WriteString(`
| error_code | error_msg |
| ---------- | --------- |
| 0 | 成功 |
`)
	for _, definedError := range []error{
		bb_api_error_code.ErrMethodNotFound,
		bb_api_error_code.ErrMethodNotSupported,
		bb_api_error_code.ErrInvalidArguments,
		bb_api_error_code.ErrPermissionDenied,
		bb_api_error_code.ErrVerifyCodeDeliveryFailed,
	} {
		businessError, ok := bb_api_error_code.As(definedError)
		if !ok {
			return "", fmt.Errorf("business error is not an api_error_code.Error: %v", definedError)
		}
		fmt.Fprintf(&table, "| %d | %s |\n", businessError.Code, businessError.Message)
	}
	return table.String(), nil
}

const unifiedCallBody = `
所有方法共用一个业务调用入口。下面用 JSON-RPC 演示，MCP、WebSocket、gRPC 也使用相同的方法名和业务参数。
在运行 bioBox 的主机上执行，端口按实例配置调整。

**检查本机服务**。公开方法 ` + "`test`" + ` 的参数为空对象。

` + "```" + `bash
curl -q -sS --noproxy '*' http://127.0.0.1:17168/ \
  -H 'Content-Type: application/json' \
  --data-binary '{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"test","arguments":{}}}'
` + "```" + `

**查询自己的任务**。在当前终端设置 ` + "`BIOBOX_TOKEN`" + ` 后执行。调用其他方法时，保留 ` + "`tools/call`" + `，
替换 ` + "`params.name`" + ` 和 ` + "`params.arguments`" + `。各方法的参数示例只包含必填字段。

` + "```" + `bash
printf 'Authorization: Bearer %s\n' "${BIOBOX_TOKEN:?请先设置 BIOBOX_TOKEN}" |
  curl -q -sS --noproxy '*' http://127.0.0.1:17168/ \
    -H @- -H 'Content-Type: application/json' \
    --data-binary '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"task.list","arguments":{}}}'
` + "```" + `

**判断结果**。先查 JSON-RPC 顶层 ` + "`error`" + `。成功收到 ` + "`result`" + ` 后，按 MCP ` + "`CallToolResult`" + ` 读取返回值。

- ` + "`result.isError=false`" + ` 时，` + "`result.content[0].text`" + ` 对 ` + "`test`" + ` 是纯文本，对 ` + "`task.list`" + ` 是包含 ` + "`tasks`" + ` 数组的 JSON 字符串。
- ` + "`result.isError=true`" + ` 时，HTTP 仍可为 200。解析 ` + "`text`" + ` 中的 ` + "`error_code`" + ` 和 ` + "`error_msg`" + `，参见业务错误码。

**默认准入** 取自方法注册表，表示统一鉴权开启时的要求。业务还会检查凭证种类、数据归属等条件。
HTTP 使用 ` + "`Authorization: Bearer <凭证>`" + ` 头，gRPC 使用 ` + "`authorization`" + ` metadata，
WebSocket 可在握手请求头中携带。一次调用只带一种凭证。` + "`auth_type`" + ` 一次只开一种。
` + "`jwt`" + ` 时，` + "`ptxk_`" + ` 前缀单独校验 API key（sha256 查库、对上用户、未吊销，不是 JWT 校验），其余校验自签 JWT 与未撤销 session；两边通过后才加载同一个 DB 用户。身份是 UserID，` + "`api_key_id`" + ` 只是 key 行句柄。
` + "`bridge`" + ` 时校验外部 IdP 令牌（本地公钥验签），身份是 claims，没有本地用户行；不接受本地 API key，也没有拿外部系统的 api key 在本地当凭证的入口。
JSON-RPC、WebSocket、gRPC 也可显式使用兼容字段 ` + "`arguments.jwt_token`" + `（优先于头，门禁验证后移除，业务方法不可见；字段名不表示 API key 走 JWT 校验）。
浏览器原生 WebSocket 无法自行设置 Authorization 头，使用该兼容字段。
MCP 凭证使用 HTTP 头，` + "`tools/list`" + ` 只暴露业务入参，不含 ` + "`jwt_token`" + `。

**方法节怎么读**：每个方法节给出方法语义、` + "`arguments`" + ` **传参举例**（必填字段的
实际请求形态，占位值按真实值替换）与 ` + "`arguments`" + ` **JSON Schema**（机器可校验的
约束说明——` + "`required`" + ` 数组表示「哪些字段必填」，` + "`properties`" + ` 内是各字段
类型与长度约束；**schema 本身不是请求体的一部分，不要照抄进请求**）。
`
