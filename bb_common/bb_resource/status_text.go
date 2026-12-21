package bb_resource

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"

	"golang.org/x/term"
)

// ResourceStatusSummary 只报告配置清单的检查结果，不把资源齐全等同于功能可用。
func ResourceStatusSummary(s Snapshot) string {
	var state string
	switch s.State {
	case "ready":
		return s.Set + "  资源校验通过"
	case "download_disabled":
		state = "下载已关闭"
		if len(s.MissingSources) > 0 {
			state += fmt.Sprintf("，其中 %d 项没有有效来源", len(s.MissingSources))
		}
	case "source_missing":
		state = fmt.Sprintf("其中 %d 项没有有效来源，请管理员核对清单", len(s.MissingSources))
	case "interrupted":
		state = "上次资源准备已中断"
	case "awaiting_confirmation":
		state = "等待下载确认"
	case "preparing", "downloading", "verifying", "archive_downloading", "archive_verifying", "archive_ready", "extracting":
		state = "资源准备中"
	case "misconfigured", "unsupported":
		state = "资源配置不可用"
	case "invalid":
		state = "文件校验失败"
	case "failed":
		state = "上次资源准备失败"
	case "cancelled":
		state = "上次资源准备已取消"
	default:
		state = "资源未就绪"
	}
	if len(s.Missing) != 0 {
		state = fmt.Sprintf("缺少 %d 项资源，%s", len(s.Missing), state)
	}
	if s.CanPrepare {
		switch {
		case slices.ContainsFunc(s.Partials, func(p ResourcePartial) bool { return p.State == "pending_verification" }):
			state += "，已有本地分片，确认后复核来源再决定能否续传"
		case len(s.Partials) > 0 || s.State == "interrupted" || s.State == "failed" || s.State == "cancelled":
			state += "，未找到可复用的分片，需重新开始"
		}
	}
	return fmt.Sprintf("%s  暂不可用，%s", s.Set, state)
}

func resourceStatusText(s Snapshot) string {
	var b strings.Builder
	b.WriteString(ResourceStatusSummary(s))
	if s.InvalidFile != "" {
		fmt.Fprintf(&b, "\n  [校验失败] %s", s.InvalidFile)
	}
	for _, path := range s.Missing {
		fmt.Fprintf(&b, "\n  %s", path)
		if slices.Contains(s.MissingSources, path) {
			b.WriteString("  [缺少有效来源]")
		}
	}
	for _, part := range s.Partials {
		if part.State == "pending_verification" {
			fmt.Fprintf(&b, "\n  本地分片 %s  %d / %d 字节，等待来源复核", part.Path, part.Bytes, part.Total)
		} else {
			fmt.Fprintf(&b, "\n  分片不匹配或来源不支持续传，需重新开始  %s", part.Path)
		}
	}
	if s.Total > 0 && (resourceTransferActive(s.State) || s.State == "interrupted" || s.State == "failed" || s.State == "cancelled") {
		fmt.Fprintf(&b, "\n  最近一次记录  文件 %d  %d / %d 字节", s.File+1, s.Bytes, s.Total)
	}
	if (s.State == "invalid" || s.State == "misconfigured") && s.Detail != "" {
		b.WriteString("\n  " + s.Detail)
	}
	switch s.State {
	case "download_disabled":
		fmt.Fprintf(&b, "\n  下载已关闭。确认当前清单来源和 SHA256 后，在 %s 中显式开启 download_enabled，再重新运行 status。", resourceDownloadConfigPath(s.Set))
	case "source_missing":
		b.WriteString("\n  标记为 [缺少有效来源] 的文件不能开始下载。请先补齐可信 URL 与 SHA256，或提供已通过校验的本地文件，再重新运行 status。")
	}
	if s.CanPrepare {
		fmt.Fprintf(&b, "\n  管理员可在管理页或本机 resource prepare %s 确认。", s.Set)
	}
	return b.String()
}

func resourceDownloadConfigPath(set string) string {
	switch {
	case strings.HasPrefix(set, "protenix."):
		return "cli_cfg.protenix.resources.download.download_enabled"
	case strings.HasPrefix(set, "pxdesign."):
		return "cli_cfg.pxdesign.resources.download.download_enabled"
	default:
		return "对应套件的 resources.download.download_enabled"
	}
}

func resourceOutputTerminal(out io.Writer) bool {
	file, ok := out.(*os.File)
	return ok && term.IsTerminal(int(file.Fd()))
}

// WriteResourceCLIStatus 将终端文字与重定向的 JSON 分开。安装摘要不输出路径和确认指纹。
func WriteResourceCLIStatus(out io.Writer, s Snapshot, summary bool) error {
	if !summary && !resourceOutputTerminal(out) {
		return json.NewEncoder(out).Encode(s)
	}
	message := ResourceStatusSummary(s)
	if !summary {
		message = resourceStatusText(s)
	}
	_, err := fmt.Fprintln(out, message)
	return err
}

// MisconfiguredSnapshot is used when a set cannot be compiled (wrong env,
// unresolved @PREFIX@, incomplete manifest). This is not "unsupported".
func MisconfiguredSnapshot(id string, err error) Snapshot {
	s := Snapshot{Set: id, State: "misconfigured"}
	if err != nil {
		s.Detail = err.Error()
	}
	return s
}

// FormatNotReady is the operator-facing explanation for a non-ready set.
// JSON status stays on stdout; this text is written to stderr.
func FormatNotReady(s Snapshot) string {
	switch s.State {
	case "misconfigured":
		if s.Detail != "" {
			return s.Detail
		}
		return "resource set is misconfigured; inspect the runtime env and manifest"
	case "download_disabled":
		return resourceStatusText(s)
	case "awaiting_confirmation", "source_missing", "interrupted", "failed", "cancelled":
		return resourceStatusText(s)
	case "unsupported":
		if s.Detail != "" {
			return s.Detail
		}
		return "resource set unavailable or disabled; configure an enabled trusted manifest"
	case "invalid":
		if s.Detail != "" {
			return s.Detail
		}
		return "resource files are present but failed integrity verification"
	default:
		if s.Detail != "" {
			return s.Detail
		}
		return "resource set is not ready"
	}
}
