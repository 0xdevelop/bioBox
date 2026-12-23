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
	ok, err := bbUserUnitDeclared(target)
	if err != nil || !ok {
		target.Close()
		if err != nil {
			return nil, fmt.Errorf("无法读取目标程序 %s 的用户单元声明: %w", path, err)
		}
		return nil, fmt.Errorf("目标程序 %s 未声明支持按安装目录命名的用户单元 %s，已停止替换。请选用声明 %s 的备份，或使用支持此能力的安装包在原目录执行菜单 2 更新", filepath.Base(path), filepath.Base(u.path), BBUserUnitCapability)
	}
	return target, nil
}

// 分块读取并保留跨块匹配所需的重叠部分，不移动后续复制的文件位置。
func bbUserUnitDeclared(target io.ReaderAt) (bool, error) {
	buf := make([]byte, bbUserUnitReadSize)
	const stride = bbUserUnitReadSize - len(bbUserUnitRecord) + 1
	for offset := int64(0); ; offset += int64(stride) {
		n, err := target.ReadAt(buf, offset)
		if err != nil && err != io.EOF {
			return false, err
		}
		if bytes.Contains(buf[:n], []byte(bbUserUnitRecord)) {
			return true, nil
		}
		if err == io.EOF {
			return false, nil
		}
	}
}
