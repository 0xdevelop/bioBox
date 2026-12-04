package bb_resource

import "strings"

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
		b.WriteString("download is disabled (the product default). Place already-pinned files at the paths below, or set cli_cfg.<app>.resources.download.download_enabled in conf/config.yaml and run: resource prepare ")
		b.WriteString(s.Set)
		b.WriteString(" --confirm <confirmation_token>")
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
