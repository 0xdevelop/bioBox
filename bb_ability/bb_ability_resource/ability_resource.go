package bb_ability_resource

import (
	"context"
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
	"os"
	"sort"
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
	c, errs, err := controller()
	if err != nil {
		return nil, err
	}
	if bindErr := errs[id]; bindErr != nil {
		return bb_resource.MisconfiguredSnapshot(id, bindErr), bindErr
	}
	return c.Status(ctx, id)
}
func Prepare(ctx context.Context, input interface{}) (interface{}, error) {
	if err := requireAdminForPrepare(ctx); err != nil {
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
	token, ok := bb_api_auth_common.RequiredString(p, "confirmation_token")
	if !ok || len(token) != 64 {
		return nil, bb_resource.ErrConfirmationRequired
	}
	c, errs, err := controller()
	if err != nil {
		return nil, err
	}
	if bindErr := errs[id]; bindErr != nil {
		return bb_resource.MisconfiguredSnapshot(id, bindErr), bindErr
	}
	return c.Prepare(ctx, id, token)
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
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        "resource.availability",
		Description: "只读查询各套件运行环境、资源状态、缺项数及能否提交。沿用统一准入，不返回文件路径、凭据或确认指纹，不下载资源。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}),
		Execute:     ResourceAvailability,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.sets", Description: "列出当前实例已启用的资源配置集合 ID。仅 admin。", RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}), Execute: Sets})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.status", Description: "查询配置资源集合及最后下载字节快照（不是推理进度）；不下载。任务生命周期仍以 task.get 为准。仅 admin。", RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"set": bb_api_auth_common.StringSchema("", 1, 128)}, "set"), Execute: Status})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{Name: "resource.prepare", Description: "明确确认 status 返回的指纹，仅准备所指配置集合；沿用持久异步任务，不启动推理。仅 admin。", Async: true, RequireAdmin: true, InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"set": bb_api_auth_common.StringSchema("", 1, 128), "confirmation_token": bb_api_auth_common.StringSchema("", 64, 64)}, "set", "confirmation_token"), Execute: Prepare})
}
