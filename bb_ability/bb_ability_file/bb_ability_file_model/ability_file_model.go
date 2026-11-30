// Package bb_ability_file_model stores uploaded industry file metadata.
package bb_ability_file_model

import "gorm.io/gorm"

// UploadedFile 是用户上传的行业结构/分子文件元数据；文件本体在二进制目录下的 data/files，不进任务载荷。
type UploadedFile struct {
	gorm.Model
	FileID  string `gorm:"type:char(36);not null;uniqueIndex" json:"file_id"`
	UserID  string `gorm:"type:char(36);not null;index;comment:上传者，file_id 只对其可见可引用" json:"-"`
	Name    string `gorm:"size:255;not null;comment:上传时的文件名（仅展示）" json:"name"`
	Format  string `gorm:"size:16;not null;comment:pdb cif sdf mol mol2 a3m" json:"format"`
	Size    int64  `gorm:"not null" json:"size"`
	SHA256  string `gorm:"size:64;not null" json:"sha256"`
	RelPath string `gorm:"size:512;not null;comment:相对二进制目录的存储路径" json:"-"`
}
