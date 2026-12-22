package main

import "github.com/0xdevelop/xjbBox"

// configFilePathForRunMode：debug 用当前工作目录下的示例配置；test/release 用 setupApp 已选的可执行文件目录路径。
func configFilePathForRunMode(runMode xjbBox.RunMode, setupPath string) string {
	if runMode == xjbBox.RunModeDebug {
		return "./example_files/config_local.yaml"
	}
	return setupPath
}
