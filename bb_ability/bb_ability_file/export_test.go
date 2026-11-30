package bb_ability_file

// SetRootDirForTest 把数据根目录指向测试临时目录，返回恢复函数。
func SetRootDirForTest(dir string) func() {
	previous := rootDir
	rootDir = func() (string, error) { return dir, nil }
	return func() { rootDir = previous }
}
