package bb_ability_resource

import (
	"context"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_adapter_protenix"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_adapter_pxdesign"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_cli_proc"
	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_runtime_resource"
	"github.com/0xdevelop/xjbBox/xjb_log"
)

// ResourceAvailabilityItem 只包含成员可见字段，检查结果不含原始错误或文件清单。
type ResourceAvailabilityItem struct {
	Set                string `json:"set"`
	Available          bool   `json:"available"`
	RuntimeState       string `json:"runtime_state"`
	ResourceState      string `json:"resource_state"`
	MissingCount       string `json:"missing_count,omitempty"`
	MissingSourceCount string `json:"missing_source_count,omitempty"`
	Message            string `json:"message"`
}

func ResourceAvailability(ctx context.Context, input interface{}) (interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok || !bb_api_auth_common.HasNoUnknownKeys(params) {
		return nil, bb_api_error_code.ErrInvalidArguments
	}
	items := CheckResourceAvailability(ctx)
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	return map[string]interface{}{"sets": items}, nil
}

// CheckResourceAvailability 在服务启动和成员查看状态时按实际运行配置检查。
func CheckResourceAvailability(ctx context.Context) []ResourceAvailabilityItem {
	ids := []string{"protenix.v1", "pxdesign.preview"}
	if c := bb_config.GlobalConfig; c != nil && c.CliCfg != nil && c.CliCfg.Protenix != nil {
		if v2 := c.CliCfg.Protenix.VersionRuntimes["v2"]; v2 != nil && strings.TrimSpace(v2.Binary) != "" {
			ids = append(ids, "protenix.v2")
		}
	}
	items := make([]ResourceAvailabilityItem, 0, len(ids))
	for _, id := range ids {
		if ctx.Err() != nil {
			break
		}
		items = append(items, resourceCheckAvailability(ctx, id))
	}
	return items
}

// RequireResourceAvailability 只复查本次请求所选套件，失败时拒绝入队。
func RequireResourceAvailability(ctx context.Context, id string) error {
	item := resourceCheckAvailability(ctx, id)
	if err := ctx.Err(); err != nil {
		return err
	}
	if !item.Available {
		return &bb_api_error_code.Error{Code: bb_api_error_code.MethodNotSupported, Message: item.Message}
	}
	return nil
}

func resourceAvailabilitySpec(id string) (bb_cli_proc.Spec, error) {
	switch id {
	case "protenix.v1", "protenix.v2":
		rt, err := bb_ability_adapter_protenix.Resolve(strings.TrimPrefix(id, "protenix."))
		if err != nil {
			return bb_cli_proc.Spec{}, err
		}
		return bb_cli_proc.Spec{Name: "protenix", Path: rt.Binary, Host: rt.Host, Resources: rt.Resources, ResourceSet: rt.SetID}, nil
	case "pxdesign.preview":
		rt, err := bb_ability_adapter_pxdesign.Resolve()
		if err != nil {
			return bb_cli_proc.Spec{}, err
		}
		return bb_cli_proc.Spec{Name: "pxdesign", Path: rt.Binary, Host: rt.Host, Resources: rt.Resources, ResourceSet: rt.SetID}, nil
	}
	return bb_cli_proc.Spec{}, bb_resource.ErrSetUnavailable
}

// 同一集合串行检查，避免启动与首次查询并发重复计算大文件摘要。只保存上次日志。
type resourceObservation struct {
	mu      sync.Mutex
	lastLog string
}

var resourceObservations sync.Map

func resourceCheckAvailability(ctx context.Context, id string) ResourceAvailabilityItem {
	item := ResourceAvailabilityItem{Set: id, RuntimeState: "unknown", ResourceState: "misconfigured", Message: id + " 暂不可用，请管理员核对运行环境和资源配置"}
	value, _ := resourceObservations.LoadOrStore(id, &resourceObservation{})
	observation := value.(*resourceObservation)
	observation.mu.Lock()
	defer observation.mu.Unlock()
	if ctx.Err() != nil {
		return item
	}
	var missing []string
	spec, err := resourceAvailabilitySpec(id)
	if err == nil {
		root, rootErr := bb_app_path.ExecutableDir()
		spec.ResourceRoot = root
		_, binaryErr := exec.LookPath(spec.Path)
		item.RuntimeState = "unavailable"
		if spec.Host == "" && binaryErr == nil && rootErr == nil && bb_runtime_resource.ValidateInstalled(spec.Name, spec.Path, root) == nil {
			item.RuntimeState = "ready"
		}
		s, statusErr := bb_cli_proc.ResourceStatus(ctx, spec)
		switch s.State {
		case "ready", "download_disabled", "awaiting_confirmation", "source_missing", "interrupted", "invalid", "failed", "cancelled":
			item.ResourceState = s.State
		case "preparing", "downloading", "verifying", "archive_downloading", "archive_verifying", "archive_ready", "extracting":
			item.ResourceState = "preparing"
		}
		if statusErr != nil && item.ResourceState != "invalid" {
			item.ResourceState = "misconfigured"
		}
		if statusErr == nil {
			item.MissingCount = strconv.Itoa(len(s.Missing))
			item.MissingSourceCount = strconv.Itoa(len(s.MissingSources))
			for _, file := range s.Missing {
				missing = append(missing, filepath.Base(file))
			}
		}
		item.Available = item.RuntimeState == "ready" && item.ResourceState == "ready"
		item.Message = bb_resource.ResourceStatusSummary(bb_resource.Snapshot{
			Set: id, State: item.ResourceState, Missing: missing, MissingSources: s.MissingSources,
			CanPrepare: s.CanPrepare, Partials: s.Partials,
		})
		if item.RuntimeState != "ready" {
			item.Message += "。运行环境未就绪，暂不可提交，请管理员检查套件安装"
		}
	}
	if ctx.Err() == nil {
		line := item.Message
		if len(missing) > 0 {
			line += " [" + strings.Join(missing, ", ") + "]"
		}
		if observation.lastLog != line {
			observation.lastLog = line
			xjb_log.LogInfof("resource %q", line)
		}
	}
	return item
}
