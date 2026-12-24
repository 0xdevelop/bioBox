package bb_resource

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"strings"
)

// RunCLI is a product entry point shared with the service, not a second server.
// --confirm TOKEN is explicit scoped consent; redirected stdin never prompts.
func RunCLI(ctx context.Context, c Controller, args []string, in io.Reader, out, stderr io.Writer, interactive bool) int {
	if len(args) < 2 {
		fmt.Fprintln(stderr, "usage: resource [--root DIR] [--env-file FILE] [--config FILE] status SET [--summary] | verify SET | prepare SET [--confirm TOKEN]")
		return 2
	}
	action, id := args[0], args[1]
	token := ""
	if action != "status" && action != "prepare" && action != "verify" {
		fmt.Fprintln(stderr, "unknown resource action")
		return 2
	}
	summary := action == "status" && len(args) == 3 && args[2] == "--summary"
	if len(args) > 2 && !summary {
		if len(args) != 4 || args[2] != "--confirm" {
			return 2
		}
		token = args[3]
	}
	status, err := c.Status(ctx, id)
	if action == "status" {
		if writeErr := WriteResourceCLIStatus(out, status, summary); writeErr != nil || err != nil {
			return 1
		}
		if summary && status.State != "ready" {
			return 3
		}
		return 0
	}
	if err != nil {
		if action == "prepare" && resourceOutputTerminal(out) {
			_ = WriteResourceCLIStatus(out, status, false)
			return 1
		}
		json.NewEncoder(out).Encode(status)
		fmt.Fprintln(stderr, FormatNotReady(status))
		return 1
	}
	if action == "verify" {
		if json.NewEncoder(out).Encode(status) != nil {
			return 1
		}
		if status.State != "ready" {
			return 3
		}
		return 0
	}
	if status.State == "ready" {
		if err = WriteResourceCLIStatus(out, status, false); err != nil {
			return 1
		}
		return 0
	}
	if !status.CanPrepare {
		if err = WriteResourceCLIStatus(out, status, false); err != nil {
			return 1
		}
		if !resourceOutputTerminal(out) {
			fmt.Fprintln(stderr, status.Message)
			if status.Guidance != "" {
				fmt.Fprintln(stderr, status.Guidance)
			}
		}
		return 3
	}
	if token == "" && interactive {
		fmt.Fprintf(stderr, "%s\n是否按当前清单准备缺失资源？[yes/no] ", resourceStatusText(status))
		line, e := readConsent(ctx, in)
		if e != nil && e != io.EOF {
			if ctx.Err() != nil {
				return 130
			}
			return 1
		}
		if strings.TrimSpace(line) == "yes" {
			token = status.Token
		}
	}
	if token == "" || token != status.Token {
		if !interactive || !resourceOutputTerminal(out) || token != "" {
			if err := WriteResourceCLIStatus(out, status, false); err != nil {
				return 1
			}
		}
		if token == "" {
			fmt.Fprintf(stderr, "资源集 %s 未获下载确认，未开始下载。\n", id)
		} else {
			fmt.Fprintln(stderr, "清单或确认指纹不匹配，请重新查看状态并确认。")
		}
		return 3
	}
	// Observable bytes are streamed on stderr, never inference task progress.
	original := c.Sets[id]
	cloned := *original
	cloned.Download.Progress = func(p Progress) { fmt.Fprintf(stderr, "download %d/%d bytes %s\n", p.Bytes, p.Total, p.Phase) }
	sets := make(map[string]*Config, len(c.Sets))
	for k, v := range c.Sets {
		sets[k] = v
	}
	sets[id] = &cloned
	c.Sets = sets
	status, err = c.Prepare(ctx, id, token)
	if e := WriteResourceCLIStatus(out, status, false); e != nil {
		return 1
	}
	if err != nil {
		if status.State == "download_disabled" || status.State == "misconfigured" {
			fmt.Fprintln(stderr, FormatNotReady(status))
		} else {
			fmt.Fprintln(stderr, "resource preparation did not complete; no inference started")
			if status.Detail != "" {
				fmt.Fprintln(stderr, status.Detail)
			}
		}
		return 1
	}
	return 0
}

func readConsent(ctx context.Context, in io.Reader) (string, error) {
	if err := ctx.Err(); err != nil {
		return "", err
	}
	type response struct {
		line string
		err  error
	}
	done := make(chan response, 1)
	go func() { line, err := bufio.NewReader(in).ReadString('\n'); done <- response{line, err} }()
	select {
	case <-ctx.Done():
		return "", ctx.Err()
	case r := <-done:
		return r.line, r.err
	}
}
