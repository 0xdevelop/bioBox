package bb_resource

import (
	"bytes"
	"encoding/json"
	"io"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

// ResourcePartial 仅描述本机已有的分片。远端身份在管理员确认后的实际传输中复核。
type ResourcePartial struct {
	Path  string `json:"path"`
	State string `json:"state"`
	Bytes int64  `json:"bytes,string"`
	Total int64  `json:"total,string"`
}

func resourceSourceValid(f File) bool {
	source := f.URL
	if f.Archive != nil {
		if validateArchive(f) != nil {
			return false
		}
		source = f.Archive.URL
	}
	u, err := url.Parse(source)
	return err == nil && (u.Scheme == "https" || u.Scheme == "http") && u.Hostname() != ""
}

// ResourceTransferActive 判断集合持锁时可对外报告的准备阶段。
func ResourceTransferActive(state string) bool {
	switch state {
	case "preparing", "downloading", "verifying", "archive_downloading", "archive_verifying", "archive_ready", "extracting", "file_ready":
		return true
	}
	return false
}

// resourcePartialMetadata 按传输端的原文比对规则核对清单，远端 ETag 只能在确认后复核。
func resourcePartialMetadata(dir string, f File, options Options) (metadata, bool) {
	file, err := openStateFile(filepath.Join(dir, "manifest.json"), os.O_RDONLY)
	if err != nil {
		return metadata{}, false
	}
	defer file.Close()
	const maxMetadata = 64 << 10
	data, err := io.ReadAll(io.LimitReader(file, maxMetadata+1))
	var meta metadata
	if err != nil || len(data) > maxMetadata || json.Unmarshal(data, &meta) != nil {
		return metadata{}, false
	}
	if meta.Size <= 0 || meta.Chunk <= 0 || meta.Chunk != resourceChunkSize(options) ||
		meta.URL != f.URL || meta.SHA256 != strings.ToLower(f.SHA256) || (f.Size != 0 && meta.Size != f.Size) ||
		meta.ETag == "" || strings.HasPrefix(meta.ETag, "W/") {
		return metadata{}, false
	}
	canonical, _ := json.Marshal(meta)
	return meta, bytes.Equal(data, canonical)
}

// resourceLocalPartial 只读本地元数据与分片长度，不访问来源、不创建目录、不清理旧数据。
func resourceLocalPartial(f File, options Options) *ResourcePartial {
	item := &ResourcePartial{Path: f.Path, State: "restart"}
	if a := f.Archive; a != nil {
		blob := resourceArchivePath(f.Path, a)
		if info, err := os.Lstat(filepath.Dir(blob)); err != nil || !info.IsDir() {
			return nil
		}
		f = File{Path: blob, URL: a.URL, SHA256: a.SHA256, Size: a.Size}
	}
	dir := f.Path + ".prepare"
	if info, err := os.Lstat(dir); err != nil || !info.IsDir() {
		return nil
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	meta, compatible := resourcePartialMetadata(dir, f, options)
	var unusable bool
	for _, entry := range entries {
		if !strings.HasPrefix(entry.Name(), "part-") {
			continue
		}
		i, err := strconv.Atoi(strings.TrimPrefix(entry.Name(), "part-"))
		if err != nil || i < 0 || entry.Name() != filepath.Base(partPath(dir, i)) {
			continue
		}
		if !compatible {
			return item
		}
		if int64(i) > (meta.Size-1)/meta.Chunk {
			continue
		}
		part, err := openStateFile(partPath(dir, i), os.O_RDONLY)
		if err != nil {
			return nil
		}
		info, err := part.Stat()
		part.Close()
		if err != nil {
			return nil
		}
		if info.Size() > min(meta.Chunk, meta.Size-int64(i)*meta.Chunk) {
			unusable = true
			continue
		}
		item.Bytes += info.Size()
	}
	if item.Bytes == 0 {
		if unusable {
			return item
		}
		return nil
	}
	item.Total = meta.Size
	item.State = "pending_verification"
	return item
}
