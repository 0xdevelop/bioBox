package bb_resource

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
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
	return fmt.Sprintf("%s  暂不可用，%s", s.Set, state)
}

// WriteResourceCLIStatus 将终端文字与重定向的 JSON 分开。安装摘要不输出路径和确认指纹。
func WriteResourceCLIStatus(out io.Writer, s Snapshot, summary bool) error {
	if !summary {
		if file, ok := out.(*os.File); !ok || !term.IsTerminal(int(file.Fd())) {
			return json.NewEncoder(out).Encode(s)
		}
	}
	message := ResourceStatusSummary(s)
	if !summary {
		for _, path := range s.Missing {
			message += "\n  " + path
		}
		if (s.State == "invalid" || s.State == "misconfigured") && s.Detail != "" {
			message += "\n  " + s.Detail
		}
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
		var b strings.Builder
		b.WriteString(s.Set)
		b.WriteString(": download is disabled. 请核对下列本地文件。")
		if len(s.Missing) > 0 {
			b.WriteString("\nmissing:")
			for _, p := range s.Missing {
				b.WriteString("\n  ")
				b.WriteString(p)
			}
		}
		return b.String()
	case "awaiting_confirmation":
		var b strings.Builder
		b.WriteString("files are missing and download is enabled; confirm this exact set with: resource prepare ")
		b.WriteString(s.Set)
		if s.Token != "" {
			b.WriteString(" --confirm ")
			b.WriteString(s.Token)
		}
		if len(s.Missing) > 0 {
			b.WriteString("\nmissing:")
			for _, p := range s.Missing {
				b.WriteString("\n  ")
				b.WriteString(p)
			}
		}
		return b.String()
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
