//go:build !linux && !darwin

package bb_custom_cmd

import (
	"errors"
	"os"
)

func bbUpdateLock(string) (*os.File, error) {
	return nil, errors.New("当前平台不支持用户服务的安装目录锁")
}
