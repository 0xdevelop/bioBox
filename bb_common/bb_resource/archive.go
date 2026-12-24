package bb_resource

import (
	"archive/tar"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"
)

func validateArchive(f File) error {
	a := f.Archive
	if a == nil {
		return nil
	}
	digest, err := hex.DecodeString(a.SHA256)
	if err != nil || len(digest) != sha256.Size || strings.EqualFold(a.SHA256, f.SHA256) {
		return fmt.Errorf("%w: trusted archive sha256 required separately from member", ErrIntegrity)
	}
	entry := path.Clean(a.Entry)
	if a.Size < 0 || a.URL == "" || entry == "." || path.IsAbs(entry) || entry == ".." || strings.HasPrefix(entry, "../") || strings.Contains(a.Entry, "\\") {
		return errors.New("invalid plain-tar source descriptor")
	}
	return nil
}

func resourceArchivePath(dest string, a *TarSource) string {
	return filepath.Join(filepath.Dir(dest), ".resource-archives", strings.ToLower(a.SHA256)+".tar")
}

// prepareTar 在目标路径锁内执行。已校验的归档缓存在目标族目录旁；同一份 payload 的多个成员共用一把 blob 锁。
func (p Preparer) prepareTar(ctx context.Context, dest string, f File, o Options) error {
	a := f.Archive
	if err := validateArchive(f); err != nil {
		return err
	}
	blob := resourceArchivePath(dest, a)
	cache := filepath.Dir(blob)
	if info, e := os.Lstat(cache); e == nil && (!info.IsDir() || info.Mode()&os.ModeSymlink != 0) {
		return errors.New("unsafe archive cache directory")
	} else if e != nil && !os.IsNotExist(e) {
		return e
	}
	if err := os.MkdirAll(cache, 0700); err != nil {
		return err
	}
	var transferred, total int64
	report := func(phase string) {
		if o.Progress != nil {
			o.Progress(Progress{transferred, total, phase})
		}
	}
	blobOptions := o
	blobOptions.Progress = func(progress Progress) {
		transferred, total = progress.Bytes, progress.Total
		report("archive_" + progress.Phase)
	}
	if err := p.Prepare(ctx, File{Path: blob, URL: a.URL, SHA256: a.SHA256, Size: a.Size}, blobOptions); err != nil {
		return err
	}
	archive, err := os.Open(blob)
	if err != nil {
		return err
	}
	defer archive.Close()
	st, err := archive.Stat()
	if err != nil {
		return err
	}
	if total == 0 {
		total = st.Size()
	}
	report("extracting")
	tr := tar.NewReader(contextReader{ctx, archive})
	var header *tar.Header
	for {
		h, e := tr.Next()
		if e == io.EOF {
			return fmt.Errorf("%w: tar member absent", ErrIntegrity)
		}
		if e != nil {
			return e
		}
		if path.Clean(h.Name) != path.Clean(a.Entry) {
			continue
		}
		if h.Typeflag != tar.TypeReg && h.Typeflag != tar.TypeRegA {
			return fmt.Errorf("%w: tar member must be regular", ErrIntegrity)
		}
		if h.Size < 0 || h.Size > st.Size() || (f.Size > 0 && h.Size != f.Size) {
			return fmt.Errorf("%w: tar member length", ErrIntegrity)
		}
		header = h
		break
	}
	state := dest + ".prepare"
	if info, e := os.Lstat(state); e == nil && (!info.IsDir() || info.Mode()&os.ModeSymlink != 0) {
		return errors.New("unsafe resource staging directory")
	}
	if err = os.MkdirAll(state, 0700); err != nil {
		return err
	}
	if err = clearParts(state); err != nil {
		return err
	}
	complete := filepath.Join(state, "complete")
	out, err := os.OpenFile(complete, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return err
	}
	defer os.Remove(complete)
	copied, copyErr := io.CopyN(out, contextReader{ctx, tr}, header.Size)
	syncErr := out.Sync()
	closeErr := out.Close()
	if copyErr != nil {
		return copyErr
	}
	if copied != header.Size {
		return io.ErrUnexpectedEOF
	}
	if syncErr != nil {
		return syncErr
	}
	if closeErr != nil {
		return closeErr
	}
	report("verifying")
	f.Size = header.Size
	if err = verifyContext(ctx, complete, f); err != nil {
		return err
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	// No-replace publication cannot overwrite configured existing files/symlinks.
	if err = os.Link(complete, dest); err != nil {
		return err
	}
	directory, err := os.Open(filepath.Dir(dest))
	if err != nil {
		return err
	}
	err = directory.Sync()
	directory.Close()
	if err != nil {
		return err
	}
	report("ready")
	return nil
}
