package bb_resource

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"time"
)

// Controller 只暴露运营方已配置的资源集合，不接受调用方传入的 URL 或路径。异步工作交给已有 task worker，本包不另起 goroutine。
type Controller struct {
	Root string
	Sets map[string]*Config
}
type Snapshot struct {
	Set            string            `json:"set"`
	Token          string            `json:"confirmation_token,omitempty"`
	State          string            `json:"state"`
	File           int               `json:"file"`
	FileName       string            `json:"file_name,omitempty"`
	FileCount      int               `json:"file_count,string,omitempty"`
	Bytes          int64             `json:"downloaded_bytes"`
	Total          int64             `json:"total_bytes"`
	BytesPerSecond int64             `json:"bytes_per_second,string,omitempty"`
	ProgressText   string            `json:"progress_text,omitempty"`
	UpdatedAt      time.Time         `json:"updated_at"`
	Detail         string            `json:"detail,omitempty"`
	InvalidFile    string            `json:"invalid_file,omitempty"`
	Missing        []string          `json:"missing,omitempty"`
	CanPrepare     bool              `json:"can_prepare"`
	Message        string            `json:"message,omitempty"`
	Guidance       string            `json:"guidance,omitempty"`
	MissingSources []string          `json:"missing_sources,omitempty"`
	Partials       []ResourcePartial `json:"partials,omitempty"`
}

var ErrPreparationFailed = errors.New("resource preparation failed; inspect source availability and local IO permissions")
var ErrSetUnavailable = errors.New("resource set unavailable or disabled; configure an enabled trusted manifest")
var ErrResourceSourceMissing = errors.New("missing resource has no valid source")
var ErrResourceBusy = errors.New("resource preparation already in progress")

func (c Controller) selected(id string) (*Config, string, error) {
	cfg := c.Sets[id]
	if cfg == nil || !cfg.Enabled || len(cfg.Files) == 0 {
		return nil, "", ErrSetUnavailable
	}
	copyCfg := *cfg
	copyCfg.Files = append([]File(nil), cfg.Files...)
	for i, f := range copyCfg.Files {
		digest, err := hex.DecodeString(f.SHA256)
		if err != nil || len(digest) != sha256.Size {
			return nil, "", fmt.Errorf("%w: trusted sha256 required", ErrIntegrity)
		}
		path, err := Resolve(c.Root, f.Path)
		if err != nil {
			return nil, "", err
		}
		path, err = canonicalDestination(path)
		if err != nil {
			return nil, "", err
		}
		copyCfg.Files[i].Path = path
	}
	raw, err := json.Marshal(struct {
		Set    string
		Config Config
	}{id, copyCfg})
	if err != nil {
		return nil, "", err
	}
	sum := sha256.Sum256(raw)
	return &copyCfg, hex.EncodeToString(sum[:]), nil
}
func (c Controller) statePath(token string) string {
	return filepath.Join(c.Root, "data", "resource_state", token+".json")
}
func (c Controller) persist(s Snapshot) error {
	path := c.statePath(s.Token)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return err
	}
	buf, err := json.Marshal(s)
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".snapshot-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err = tmp.Write(buf); err != nil {
		tmp.Close()
		return err
	}
	if err = tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err = tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// Status 按当前清单核实本机状态。集合锁只能证明有准备进程，任务生命周期仍以 task.get 为准。
func (c Controller) Status(ctx context.Context, id string) (Snapshot, error) {
	cfg, token, err := c.selected(id)
	if err != nil {
		return Snapshot{Set: id, State: "unsupported", UpdatedAt: time.Now().UTC(), Detail: err.Error()}, err
	}
	s, err := c.resourceStatus(ctx, id, cfg, token)
	s.ProgressText = resourceProgressText(s)
	s.Message = ResourceStatusSummary(s)
	s.Guidance = resourceStatusGuidance(s)
	return s, err
}

func (c Controller) resourceStatus(ctx context.Context, id string, cfg *Config, token string) (Snapshot, error) {
	s := Snapshot{Set: id, Token: token, State: "misconfigured", FileCount: len(cfg.Files), UpdatedAt: time.Now().UTC()}
	var saved Snapshot
	path := c.statePath(token)
	if data, err := os.ReadFile(path); err == nil {
		if json.Unmarshal(data, &saved) != nil || saved.Token != token {
			return s, errors.New("invalid resource status snapshot")
		}
	} else if !os.IsNotExist(err) {
		return s, err
	}
	active := false
	if cfg.Download.DownloadEnabled {
		var err error
		active, err = resourceLockHeld(path + ".lock")
		if err != nil {
			return s, err
		}
	}
	for i, f := range cfg.Files {
		if err := ctx.Err(); err != nil {
			return s, err
		}
		var err error
		if active {
			// 传输方持锁时只列缺项，避免轮询期间重复计算大文件摘要。
			_, err = os.Stat(f.Path)
		} else {
			err = verifyWithIdentity(ctx, f.Path, f, identityStampLoc{Root: c.Root, Token: token})
		}
		if err == nil {
			continue
		}
		if !os.IsNotExist(err) {
			s.State, s.Detail, s.File, s.InvalidFile = "invalid", err.Error(), i, f.Path
			return s, err
		}
		s.File = i
		s.Missing = append(s.Missing, f.Path)
		if !resourceSourceValid(f) {
			s.MissingSources = append(s.MissingSources, f.Path)
		} else if !active {
			if partial := resourceLocalPartial(f, cfg.Download); partial != nil {
				s.Partials = append(s.Partials, *partial)
			}
		}
	}
	if active {
		s.State = "preparing"
		if ResourceTransferActive(saved.State) {
			s.State = saved.State
			s.resourceRestoreTransfer(saved, cfg.Files)
			if age := time.Since(saved.UpdatedAt); age >= 0 && age < 3*time.Second {
				s.BytesPerSecond = saved.BytesPerSecond
			}
		}
		return s, nil
	}
	switch {
	case len(s.Missing) == 0:
		s.State = "ready"
	case !cfg.Download.DownloadEnabled:
		s.State = "download_disabled"
		s.Detail = FormatNotReady(s)
	case len(s.MissingSources) != 0:
		s.State = "source_missing"
	default:
		for _, f := range cfg.Files {
			if err := resourceValidateOptions(f, cfg.Download); err != nil {
				s.Detail = err.Error()
				return s, err
			}
		}
		s.CanPrepare = true
		s.State = "awaiting_confirmation"
		if ResourceTransferActive(saved.State) || saved.State == "failed" || saved.State == "cancelled" {
			s.State = saved.State
			if ResourceTransferActive(saved.State) {
				s.State = "interrupted"
			}
			s.resourceRestoreTransfer(saved, cfg.Files)
		}
	}
	return s, nil
}

func (s *Snapshot) resourceRestoreTransfer(saved Snapshot, files []File) {
	s.File, s.Bytes, s.Total, s.UpdatedAt = saved.File, saved.Bytes, saved.Total, saved.UpdatedAt
	if saved.File >= 0 && saved.File < len(files) && (saved.FileName != "" || saved.Total > 0) {
		s.FileName = filepath.Base(files[saved.File].Path)
	}
}

// Prepare only confirms this exact configured set fingerprint. A changed URL,
// digest, destination (including symlink target) or options requires reconfirmation.
func (c Controller) Prepare(ctx context.Context, id, confirmation string) (Snapshot, error) {
	return c.resourcePrepare(ctx, id, confirmation, nil)
}

func (c Controller) resourcePrepare(ctx context.Context, id, confirmation string, observe func(Snapshot)) (Snapshot, error) {
	cfg, token, err := c.selected(id)
	s := Snapshot{Set: id, Token: token, State: "awaiting_confirmation", UpdatedAt: time.Now().UTC()}
	if err != nil {
		return s, err
	}
	if confirmation == "" || confirmation != token {
		return s, ErrConfirmationRequired
	}
	s.FileCount = len(cfg.Files)
	// 在第一个网络请求前复核整个集合。状态查询与实际准备共用判断。
	status, err := c.resourceStatus(ctx, id, cfg, token)
	if err != nil {
		return status, err
	}
	if !status.CanPrepare {
		switch status.State {
		case "ready":
			return status, nil
		case "download_disabled":
			return status, ErrDownloadDisabled
		case "source_missing":
			return status, ErrResourceSourceMissing
		default:
			return status, ErrResourceBusy
		}
	}
	// Serialize snapshot ownership per set; file locks still coordinate aliases,
	// other sets and other executables that share a physical destination.
	if err = os.MkdirAll(filepath.Dir(c.statePath(token)), 0700); err != nil {
		return s, err
	}
	unlock, err := lock(ctx, c.statePath(token)+".lock")
	if err != nil {
		return s, err
	}
	defer unlock()
	// A preceding owner may already have completed the exact set.
	ready := true
	for _, f := range cfg.Files {
		if e := verifyWithIdentity(ctx, f.Path, f, identityStampLoc{Root: c.Root, Token: token}); e != nil {
			ready = false
			break
		}
	}
	if ready {
		s.State = "ready"
		s.UpdatedAt = time.Now().UTC()
		return s, c.persist(s)
	}
	workCtx, cancel := context.WithCancel(ctx)
	defer cancel()
	o := cfg.Download
	o.Confirmed = true
	var writeErr error
	var last, rateAt time.Time
	var rateBytes int64
	o.Progress = func(p Progress) {
		if writeErr != nil {
			return
		}
		now := time.Now()
		phase := p.Phase
		if phase == "ready" {
			phase = "file_ready"
		}
		sameTransfer := !last.IsZero() && phase == s.State && p.Bytes >= s.Bytes
		if sameTransfer && now.Sub(last) < 100*time.Millisecond && (s.Bytes > 0 || p.Bytes == 0) && p.Bytes != p.Total {
			return
		}
		if !sameTransfer || (phase != "downloading" && phase != "archive_downloading") {
			rateAt, rateBytes, s.BytesPerSecond = now, p.Bytes, 0
		} else if elapsed := now.Sub(rateAt); elapsed >= time.Second {
			s.BytesPerSecond = int64(float64(p.Bytes-rateBytes) / elapsed.Seconds())
			rateAt, rateBytes = now, p.Bytes
		}
		last = now
		s.State = phase
		s.Bytes = p.Bytes
		s.Total = p.Total
		s.UpdatedAt = now.UTC()
		writeErr = c.persist(s)
		if writeErr != nil {
			cancel()
			return
		}
		if observe != nil {
			observe(s)
		}
		if cfg.Download.Progress != nil && p.Phase != "preparing" {
			cfg.Download.Progress(p)
		}
	}
	s.State = "preparing"
	if err = c.persist(s); err != nil {
		return s, err
	}
	p := Preparer{Root: c.Root}
	for i, f := range cfg.Files {
		s.File = i
		s.FileName = filepath.Base(f.Path)
		last = time.Time{}
		o.Progress(Progress{Phase: "preparing"})
		if writeErr != nil {
			err = writeErr
			break
		}
		if err = p.Prepare(workCtx, f, o); err != nil {
			break
		}
	}
	if writeErr != nil {
		err = writeErr
	}
	s.UpdatedAt = time.Now().UTC()
	s.BytesPerSecond = 0
	if err != nil {
		s.State = "failed"
		if ctx.Err() != nil {
			s.State = "cancelled"
		}
	} else {
		s.State = "ready"
	}
	if err != nil && !errors.Is(err, ErrIntegrity) && !errors.Is(err, context.Canceled) && !errors.Is(err, context.DeadlineExceeded) {
		err = ErrPreparationFailed
	}
	if e := c.persist(s); e != nil {
		return s, errors.Join(err, e)
	}
	return s, err
}
