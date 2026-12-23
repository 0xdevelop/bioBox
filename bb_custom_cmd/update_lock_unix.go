//go:build linux || darwin

package bb_custom_cmd

import (
	"fmt"
	"os"
	"syscall"
)

// 与安装菜单锁定同一安装目录。进程退出或关闭目录时自动解锁。
func bbUpdateLock(dir string) (*os.File, error) {
	f, err := os.Open(dir)
	if err != nil {
		return nil, err
	}
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		f.Close()
		return nil, fmt.Errorf("无法锁定安装目录 %s，请检查是否有其他维护操作: %w", dir, err)
	}
	return f, nil
}
