package bb_user_unit

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
)

// BBUserUnitCapability 由 version 展示，零字节边界使二进制内的声明可精确匹配。
// 声明只表示兼容性，不能代替发布包的来源和摘要校验。
const BBUserUnitCapability = "bioBox.user-unit.by-prefix.v1"

const (
	bbUserUnitRecord   = "\x00" + BBUserUnitCapability + "\x00"
	bbUserUnitReadSize = 64 * 1024
)

// OpenTarget 不执行候选程序。成功时返回已核对的同一个文件，调用方负责关闭。
func (u *BBUserUnit) OpenTarget(path string) (*os.File, error) {
	target, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	if filepath.Base(u.path) == filepath.Base(u.exe)+".service" {
		return target, nil
	}
	if err := BBUserUnitCheckPrefixTarget(target); err != nil {
		target.Close()
		return nil, fmt.Errorf("目标程序 %s 无法接管用户单元 %s，已停止替换。%w。请选用兼容的备份或完整安装包", filepath.Base(path), filepath.Base(u.path), err)
	}
	return target, nil
}

// BBUserUnitCheckPrefixTarget 检查按目录命名单元所需的声明，不改变后续摘要计算或复制的读取位置。
func BBUserUnitCheckPrefixTarget(target io.ReaderAt) error {
	buf := make([]byte, bbUserUnitReadSize)
	const stride = bbUserUnitReadSize - len(bbUserUnitRecord) + 1
	for offset := int64(0); ; offset += int64(stride) {
		n, err := target.ReadAt(buf, offset)
		if err != nil && err != io.EOF {
			return fmt.Errorf("无法读取用户单元声明: %w", err)
		}
		if bytes.Contains(buf[:n], []byte(bbUserUnitRecord)) {
			return nil
		}
		if err == io.EOF {
			return fmt.Errorf("未声明支持按安装目录命名的用户单元 %s", BBUserUnitCapability)
		}
	}
}
