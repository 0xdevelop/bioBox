package bb_ability_resource

import (
	"context"
	"errors"
	"os"
	"sort"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_task"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_user"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_session"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_supported_methods"
	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_storage"
)

func controller() (bb_resource.Controller, map[string]error, error) {
	root, err := bb_app_path.ExecutableDir()
	if err != nil {
		return bb_resource.Controller{}, nil, err
	}
	sess := bb_config.ResourceSession{Root: root, EnvFiles: map[string]string{}}
	if v := os.Getenv("PROTENIX_ENV_FILE"); v != "" {
		sess.EnvFiles["protenix"] = v
	}
	if v := os.Getenv("PXDESIGN_ENV_FILE"); v != "" {
		sess.EnvFiles["pxdesign"] = v
	}
	sets, errs := bb_config.BindResourceSets(sess)
	return bb_resource.Controller{Root: root, Sets: sets}, errs, nil
}

// requireAdminForPrepare：Worker 按任务属主当前库内 role 复核，属主已被降权则拒绝；同步直调仍用在线身份。
func requireAdminForPrepare(ctx context.Context) error {
	info, ok := bb_ability_task.AsyncTaskInfoFromContext(ctx)
	if !ok {
		_, err := bb_api_auth_session.RequireAdmin(ctx)
		return err
	}
	if info.UserID == nil || *info.UserID == "" {
		return bb_api_error_code.ErrPermissionDenied
	}
	db, err := bb_storage.GormDB(ctx)
	if err != nil {
		return err
	}
	owner, err := bb_ability_user.FindByUserID(db, *info.UserID)
	if err != nil || !bb_ability_user.IsAdmin(owner) {
		return bb_api_error_code.ErrPermissionDenied
	}
	return nil
}
func Status(ctx context.Context, input interface{}) (interface{}, error) {
	if _, err := bb_api_auth_session.RequireAdmin(ctx); err != nil {
		return nil, err
	}
	p, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, bb_api_error_code.ErrInvalidArguments
	}
	id, ok := bb_api_auth_common.RequiredString(p, "set")
	if !ok {
		return nil, bb_api_error_code.ErrInvalidArguments
	}
	return resourceAdminStatus(ctx, id)
}

func resourceAdminStatus(ctx context.Context, id string) (bb_resource.Snapshot, error) {
	c, errs, err := controller()
	if err != nil {
		return bb_resource.Snapshot{}, err
	}
	if errs[id] != nil || c.Sets[id] == nil {
		return bb_resource.Snapshot{}, &bb_api_error_code.Error{Code: bb_api_error_code.MethodNotSupported, Message: "资源集合不存在或配置不可用"}
	}
	s, err := c.Status(ctx, id)
	if err != nil && !(s.State == "invalid" && errors.Is(err, bb_resource.ErrIntegrity)) {
		return bb_resource.Snapshot{}, &bb_api_error_code.Error{Code: bb_api_error_code.MethodNotSupported, Message: "无法核实资源状态，请检查清单和本机文件权限"}
	}
	return s, nil
}

func resourcePrepareArguments(input interface{}) (string, string, error) {
	p, ok := bb_api_auth_common.InputObject(input)
	if !ok || !bb_api_auth_common.HasNoUnknownKeys(p, "set", "confirmation_token") {
		return "", "", bb_api_error_code.ErrInvalidArguments
	}
	id, ok := bb_api_auth_common.RequiredString(p, "set")
	if !ok {
		return "", "", bb_api_error_code.ErrInvalidArguments
	}
	token, ok := bb_api_auth_common.RequiredString(p, "confirmation_token")
	if !ok || len(token) != 64 {
		return "", "", bb_api_error_code.ErrInvalidArguments
	}
	return id, token, nil
}

var errResourceConfirmationChanged = &bb_api_error_code.Error{
	Code:    bb_api_error_code.InvalidArguments,
	Message: "清单或确认指纹不匹配，请刷新后重新确认",
}

func resourceCheckPrepare(ctx context.Context, input interface{}) error {
	id, token, err := resourcePrepareArguments(input)
	if err != nil {
		return err
	}
	s, err := resourceAdminStatus(ctx, id)
	if err != nil {
		return err
	}
	if !s.CanPrepare {
		return &bb_api_error_code.Error{Code: bb_api_error_code.MethodNotSupported, Message: bb_resource.ResourceStatusSummary(s)}
	}
	if token != s.Token {
		return errResourceConfirmationChanged
	}
	return nil
}

func Prepare(ctx context.Context, input interface{}) (interface{}, error) {
	if err := requireAdminForPrepare(ctx); err != nil {
		return nil, err
	}
	id, token, err := resourcePrepareArguments(input)
	if err != nil {
		return nil, err
	}
	c, errs, err := controller()
	if err != nil {
		return nil, err
	}
	if bindErr := errs[id]; bindErr != nil {
		return bb_resource.MisconfiguredSnapshot(id, bindErr), bindErr
	}
	s, err := c.Prepare(ctx, id, token)
	if errors.Is(err, bb_resource.ErrConfirmationRequired) {
		return nil, errResourceConfirmationChanged
	}
	if errors.Is(err, bb_resource.ErrDownloadDisabled) || errors.Is(err, bb_resource.ErrResourceSourceMissing) || errors.Is(err, bb_resource.ErrResourceBusy) {
		return nil, &bb_api_error_code.Error{Code: bb_api_error_code.MethodNotSupported, Message: bb_resource.ResourceStatusSummary(s)}
	}
	return s, err
}
func Sets(ctx context.Context, input interface{}) (interface{}, error) {
	if _, err := bb_api_auth_session.RequireAdmin(ctx); err != nil {
		return nil, err
	}
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok || !bb_api_auth_common.HasNoUnknownKeys(params) {
		return nil, bb_api_error_code.ErrInvalidArguments
	}
	c, _, err := controller()
	if err != nil {
		return nil, err
	}
	configured := c.Sets
	ids := make([]string, 0, len(configured))
	for id, cfg := range configured {
		if cfg != nil && cfg.Enabled {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	return map[string]interface{}{"sets": ids}, nil
}

func LoadAPIMethods() {
	bb_ability_task.RegisterTaskResourceCheck("resource.prepare", resourceCheckPrepare)
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        "resource.availability",
		Description: "只读查询各套件运行环境、资源状态及能否提交。可确定时返回缺项数 missing_count 和其中缺少有效来源的项数 missing_source_count，均为十进制字符串。沿用统一准入，不返回文件路径、凭据或确认指纹，不下载资源。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}),
		Execute:     ResourceAvailability,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.sets", Description: "列出当前实例已启用的资源配置集合 ID。仅 admin。", RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}), Execute: Sets})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.status", Description: "管理员只读检查配置集合，返回状态、缺项、缺来源项、本地分片及确认条件 can_prepare。下载关闭或缺来源时返回 guidance。准备期间可读取当前文件、已传和总字节数、采样速率及可读进度 progress_text。准备任务的排队和终态见 task.get。", RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"set": bb_api_auth_common.StringSchema("", 1, 128)}, "set"), Execute: Status})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.prepare", Description: "仅管理员可确认当前清单。resource.status 的 can_prepare 为 true 且确认指纹匹配时才受理。缺项未配置有效来源、下载已关闭或集合正在准备时拒绝入队。", Async: true, RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"set": bb_api_auth_common.StringSchema("", 1, 128), "confirmation_token": bb_api_auth_common.StringSchema("", 64, 64)}, "set", "confirmation_token"), Execute: Prepare})
}
