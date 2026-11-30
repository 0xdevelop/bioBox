// Package bb_ability_file 注册行业文件基础方法 file.upload/get/list/delete。
// 只接收 PDB/CIF/SDF/MOL/MOL2/A3M；其他业务输入一律走参数，不传文件。
// 业务参数用 "bbfile:<file_id>" 引用文件，引用只对上传者本人有效。
package bb_ability_file

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_file/bb_ability_file_model"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_task"
	"github.com/0xdevelop/bioBox/bb_ability/bb_ability_task/bb_ability_task_model"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_common"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_auth/bb_api_auth_session"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_error_code"
	"github.com/0xdevelop/bioBox/bb_api/bb_api_supported_methods"
	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
	"github.com/0xdevelop/bioBox/bb_storage"
	"github.com/google/uuid"
	"gorm.io/gorm"
)

const (
	MethodFileUpload = "file.upload"
	MethodFileGet    = "file.get"
	MethodFileList   = "file.list"
	MethodFileDelete = "file.delete"

	// RefPrefix 是业务参数里引用已上传文件的唯一写法。
	RefPrefix = "bbfile:"
	// MaxUploadBytes 是解码后原文上限：3 MiB 留 4 KiB 余量，
	// 使 base64 内容加请求外壳仍在 JSON-RPC/MCP/WS/gRPC 共同的 4 MiB 单帧上限内。
	MaxUploadBytes = 3<<20 - 4<<10
	// maxContentChars 是 MaxUploadBytes 对应的 base64 长度。
	maxContentChars = (MaxUploadBytes + 2) / 3 * 4

	filesRelRoot = "data/files"
	tmpRelRoot   = "tmp/uploads"
	listLimit    = 100
)

// Formats 是允许上传的行业文件格式。
var Formats = []string{"pdb", "cif", "sdf", "mol", "mol2", "a3m"}

// rootDir 返回二进制所在目录；测试可替换。数据位置一律相对二进制目录，不依赖 CWD。
var rootDir = bb_app_path.ExecutableDir

func LoadAPIMethods() {
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFileUpload,
		Description: "上传一个行业结构/分子文件（pdb/cif/sdf/mol/mol2/a3m，解码后 ≤ 3 MiB − 4 KiB = 3141632 字节，保证 base64 后在各协议 4 MiB 单帧内），返回 file_id；业务参数用 \"bbfile:<file_id>\" 引用。扩展名与内容双重校验，其他文件一律拒绝。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{
			"name":    describe(bb_api_auth_common.StringSchema("", 1, 255), "文件名，扩展名决定格式（如 5o45.cif）。"),
			"content": describe(bb_api_auth_common.StringSchema("", 1, maxContentChars), "文件内容 base64（标准编码）。"),
		}, "name", "content"),
		Execute: Upload,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFileGet,
		Description: "查询我上传的单个文件元数据（不含内容）。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"file_id": bb_api_auth_common.StringSchema("", 36, 36)}, "file_id"),
		Execute:     Get,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFileList,
		Description: "列出我上传的文件（新→旧，最多 100 条）。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{}),
		Execute:     List,
	})
	bb_api_supported_methods.AddMethod(&bb_api_supported_methods.SupportedMethod{
		Name:        MethodFileDelete,
		Description: "删除我上传的文件；被排队或运行中的任务引用时拒绝。",
		InputSchema: bb_api_auth_common.InputSchema(map[string]interface{}{"file_id": bb_api_auth_common.StringSchema("", 36, 36)}, "file_id"),
		Execute:     Delete,
	})
}

func describe(schema map[string]interface{}, description string) map[string]interface{} {
	schema["description"] = description
	return schema
}

func invalid(format string, args ...interface{}) error {
	return &bb_api_error_code.Error{Code: bb_api_error_code.InvalidArguments, Message: fmt.Sprintf(format, args...)}
}

// argumentsWithin 要求入参是对象且只含 allowed 中的键；未知键按名字报错。
func argumentsWithin(input interface{}, allowed ...string) (map[string]interface{}, error) {
	params, ok := bb_api_auth_common.InputObject(input)
	if !ok {
		return nil, invalid("arguments must be an object")
	}
	for key := range params {
		known := false
		for _, item := range allowed {
			known = known || item == key
		}
		if !known {
			return nil, invalid("unknown argument %q", key)
		}
	}
	return params, nil
}

var errFileNotFound = &bb_api_error_code.Error{Code: bb_api_error_code.InvalidArguments, Message: "file not found"}

// Upload 校验并落盘一个行业文件，返回元数据。
func Upload(ctx context.Context, input interface{}) (interface{}, error) {
	params, err := argumentsWithin(input, "name", "content")
	if err != nil {
		return nil, err
	}
	user, _, err := bb_api_auth_session.AuthenticatedUser(ctx)
	if err != nil {
		return nil, err
	}
	name, ok := bb_api_auth_common.RequiredString(params, "name")
	if !ok {
		return nil, invalid("name is required")
	}
	name = filepath.Base(name)
	if name == "." || name == ".." || strings.ContainsAny(name, `/\`) || len(name) > 255 {
		return nil, invalid("name is invalid")
	}
	format := strings.TrimPrefix(strings.ToLower(filepath.Ext(name)), ".")
	if format == "mmcif" {
		format = "cif"
	}
	if !allowedFormat(format) {
		return nil, invalid("file format %q is not accepted; allowed: %s", format, strings.Join(Formats, ", "))
	}
	encoded, ok := bb_api_auth_common.RequiredRawString(params, "content")
	if !ok {
		return nil, invalid("content is required")
	}
	if base64.StdEncoding.DecodedLen(len(encoded)) > MaxUploadBytes+3 {
		return nil, invalid("file exceeds %d bytes", MaxUploadBytes)
	}
	body, err := base64.StdEncoding.DecodeString(encoded)
	if err != nil {
		return nil, invalid("content is not valid base64")
	}
	if len(body) == 0 {
		return nil, invalid("file is empty")
	}
	if len(body) > MaxUploadBytes {
		return nil, invalid("file exceeds %d bytes", MaxUploadBytes)
	}
	if err = SniffFormat(format, body); err != nil {
		return nil, err
	}
	root, err := rootDir()
	if err != nil {
		return nil, err
	}
	fileID := uuid.NewString()
	rel := filepath.ToSlash(filepath.Join(filesRelRoot, user.UserID, fileID, fileID+"."+format))
	if err = writeAtomically(root, rel, body); err != nil {
		return nil, err
	}
	digest := sha256.Sum256(body)
	record := &bb_ability_file_model.UploadedFile{
		FileID: fileID, UserID: user.UserID, Name: name, Format: format,
		Size: int64(len(body)), SHA256: hex.EncodeToString(digest[:]), RelPath: rel,
	}
	db, err := bb_storage.GormDB(ctx)
	if err != nil {
		_ = os.RemoveAll(filepath.Dir(filepath.Join(root, filepath.FromSlash(rel))))
		return nil, err
	}
	if err = db.Create(record).Error; err != nil {
		_ = os.RemoveAll(filepath.Dir(filepath.Join(root, filepath.FromSlash(rel))))
		return nil, err
	}
	return fileView(record), nil
}

// writeAtomically 先写二进制目录下 tmp/uploads，再 rename 到 data/files 下的最终位置。
func writeAtomically(root, rel string, body []byte) error {
	final := filepath.Join(root, filepath.FromSlash(rel))
	tmpDir := filepath.Join(root, tmpRelRoot)
	if err := os.MkdirAll(tmpDir, 0o755); err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(final), 0o755); err != nil {
		return err
	}
	tmp, err := os.CreateTemp(tmpDir, "upload-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	_, err = io.Copy(tmp, bytes.NewReader(body))
	if err == nil {
		err = tmp.Sync()
	}
	if closeErr := tmp.Close(); err == nil {
		err = closeErr
	}
	if err == nil {
		err = os.Rename(tmpName, final)
	}
	if err != nil {
		_ = os.Remove(tmpName)
	}
	return err
}

func allowedFormat(format string) bool {
	for _, item := range Formats {
		if item == format {
			return true
		}
	}
	return false
}

// SniffFormat 按内容核对扩展名声明的格式；文本格式还拒绝 NUL 字节。
func SniffFormat(format string, body []byte) error {
	if bytes.IndexByte(body, 0) >= 0 {
		return invalid("%s content must be text", format)
	}
	text := string(body)
	lines := strings.Split(strings.ReplaceAll(text, "\r\n", "\n"), "\n")
	hasRecord := func(prefixes ...string) bool {
		for _, line := range lines {
			for _, prefix := range prefixes {
				if strings.HasPrefix(line, prefix) {
					return true
				}
			}
		}
		return false
	}
	ok := false
	switch format {
	case "pdb":
		ok = hasRecord("ATOM  ", "HETATM")
	case "cif":
		trimmed := strings.TrimLeft(text, " \t\r\n")
		ok = strings.HasPrefix(trimmed, "data_") && hasRecord("_atom_site.", "loop_")
	case "sdf":
		ok = hasRecord("M  END") && strings.Contains(text, "$$$$")
	case "mol":
		ok = hasRecord("M  END")
	case "mol2":
		ok = hasRecord("@<TRIPOS>MOLECULE") && hasRecord("@<TRIPOS>ATOM")
	case "a3m":
		ok = strings.HasPrefix(strings.TrimLeft(text, " \t\r\n"), ">")
	}
	if !ok {
		return invalid("file content does not look like %s", format)
	}
	return nil
}

func Get(ctx context.Context, input interface{}) (interface{}, error) {
	record, err := ownedFromParams(ctx, input)
	if err != nil {
		return nil, err
	}
	return fileView(record), nil
}

func List(ctx context.Context, input interface{}) (interface{}, error) {
	if _, err := argumentsWithin(input); err != nil {
		return nil, err
	}
	user, _, err := bb_api_auth_session.AuthenticatedUser(ctx)
	if err != nil {
		return nil, err
	}
	db, err := bb_storage.GormDB(ctx)
	if err != nil {
		return nil, err
	}
	var records []bb_ability_file_model.UploadedFile
	if err = db.Where("user_id = ?", user.UserID).Order("id DESC").Limit(listLimit).Find(&records).Error; err != nil {
		return nil, err
	}
	files := make([]map[string]interface{}, 0, len(records))
	for i := range records {
		files = append(files, fileView(&records[i]))
	}
	return map[string]interface{}{"files": files}, nil
}

func Delete(ctx context.Context, input interface{}) (interface{}, error) {
	record, err := ownedFromParams(ctx, input)
	if err != nil {
		return nil, err
	}
	db, err := bb_storage.GormDB(ctx)
	if err != nil {
		return nil, err
	}
	var inUse bb_ability_task_model.AsyncTask
	findErr := db.Select("task_id").
		Where("user_id = ? AND run_status <> ? AND input_payload LIKE ?", record.UserID, bb_ability_task.RunStatusDone, "%"+RefPrefix+record.FileID+"%").
		Take(&inUse).Error
	if findErr == nil {
		return nil, invalid("file in use by task %s", inUse.TaskID)
	}
	if !errors.Is(findErr, gorm.ErrRecordNotFound) {
		return nil, findErr
	}
	if err = db.Unscoped().Delete(record).Error; err != nil {
		return nil, err
	}
	if root, rootErr := rootDir(); rootErr == nil {
		_ = os.RemoveAll(filepath.Dir(filepath.Join(root, filepath.FromSlash(record.RelPath))))
	}
	return map[string]interface{}{"file_id": record.FileID, "deleted": true}, nil
}

func ownedFromParams(ctx context.Context, input interface{}) (*bb_ability_file_model.UploadedFile, error) {
	params, err := argumentsWithin(input, "file_id")
	if err != nil {
		return nil, err
	}
	fileID, ok := bb_api_auth_common.RequiredString(params, "file_id")
	if !ok {
		return nil, invalid("file_id is required")
	}
	userID, err := CallerUserID(ctx)
	if err != nil {
		return nil, err
	}
	return ownedFile(ctx, userID, fileID)
}

// CallerUserID 返回当前调用者：在线调用取门禁身份，Worker 执行取任务受理时的属主快照。
func CallerUserID(ctx context.Context) (string, error) {
	if info, ok := bb_ability_task.AsyncTaskInfoFromContext(ctx); ok {
		if info.UserID == nil || *info.UserID == "" {
			return "", bb_api_error_code.ErrPermissionDenied
		}
		return *info.UserID, nil
	}
	user, _, err := bb_api_auth_session.AuthenticatedUser(ctx)
	if err != nil {
		return "", err
	}
	return user.UserID, nil
}

func ownedFile(ctx context.Context, userID, fileID string) (*bb_ability_file_model.UploadedFile, error) {
	if uuid.Validate(fileID) != nil {
		return nil, errFileNotFound
	}
	db, err := bb_storage.GormDB(ctx)
	if err != nil {
		return nil, err
	}
	record := &bb_ability_file_model.UploadedFile{}
	err = db.Where("file_id = ? AND user_id = ?", fileID, userID).Take(record).Error
	if errors.Is(err, gorm.ErrRecordNotFound) {
		return nil, errFileNotFound
	}
	if err != nil {
		return nil, err
	}
	return record, nil
}

// ParseRef 解析 "bbfile:<file_id>"；不是该写法返回 false。
func ParseRef(value string) (string, bool) {
	if !strings.HasPrefix(value, RefPrefix) {
		return "", false
	}
	return strings.TrimPrefix(value, RefPrefix), true
}

// ResolveRef 校验引用属于当前调用者且格式在 allowed 内，返回元数据。
// file.get、*.input.validate 与 Worker 暂存共用此函数，同一归属与格式判定。
func ResolveRef(ctx context.Context, ref string, allowed ...string) (*bb_ability_file_model.UploadedFile, error) {
	fileID, ok := ParseRef(ref)
	if !ok {
		return nil, invalid("file reference must be %s<file_id>", RefPrefix)
	}
	userID, err := CallerUserID(ctx)
	if err != nil {
		return nil, err
	}
	record, err := ownedFile(ctx, userID, fileID)
	if err != nil {
		return nil, &bb_api_error_code.Error{Code: bb_api_error_code.InvalidArguments, Message: ref + ": " + err.Error()}
	}
	if len(allowed) > 0 {
		match := false
		for _, item := range allowed {
			if item == record.Format {
				match = true
			}
		}
		if !match {
			return nil, invalid("%s: format %s is not allowed here (want %s)", ref, record.Format, strings.Join(allowed, "/"))
		}
	}
	return record, nil
}

// Materialize 把引用文件拷入作业目录 dstDir，返回作业内绝对路径；不改原文件。
func Materialize(ctx context.Context, ref string, dstDir string, allowed ...string) (string, error) {
	record, err := ResolveRef(ctx, ref, allowed...)
	if err != nil {
		return "", err
	}
	root, err := rootDir()
	if err != nil {
		return "", err
	}
	src := filepath.Join(root, filepath.FromSlash(record.RelPath))
	body, err := os.ReadFile(src)
	if err != nil {
		return "", fmt.Errorf("uploaded file %s is missing on disk: %w", record.FileID, err)
	}
	if err = os.MkdirAll(dstDir, 0o755); err != nil {
		return "", err
	}
	dst, err := filepath.Abs(filepath.Join(dstDir, record.FileID+"."+record.Format))
	if err != nil {
		return "", err
	}
	if err = os.WriteFile(dst, body, 0o644); err != nil {
		return "", err
	}
	return dst, nil
}

func fileView(record *bb_ability_file_model.UploadedFile) map[string]interface{} {
	return map[string]interface{}{
		"file_id":    record.FileID,
		"ref":        RefPrefix + record.FileID,
		"name":       record.Name,
		"format":     record.Format,
		"size":       record.Size,
		"sha256":     record.SHA256,
		"created_at": record.CreatedAt.UTC().Format(time.RFC3339),
	}
}
