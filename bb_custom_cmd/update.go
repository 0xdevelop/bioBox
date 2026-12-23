package bb_custom_cmd

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/term"

	"github.com/0xdevelop/bioBox/bb_config"
)

const backupTimeLayout = "2006-01-02_15-04-05"

type updateOptions struct {
	assumeYes  bool
	backupName string
}

func parseUpdateArgs(args []string) (updateOptions, error) {
	var opt updateOptions
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch a {
		case "-y", "--yes":
			opt.assumeYes = true
		case "-h", "--help":
			return opt, fmt.Errorf("usage: %s update [-y]", bb_config.ProjectName)
		default:
			if strings.HasPrefix(a, "-") {
				return opt, fmt.Errorf("unknown flag %s", a)
			}
			return opt, fmt.Errorf("unexpected argument %s", a)
		}
	}
	return opt, nil
}

func parseRollbackArgs(args []string) (updateOptions, error) {
	var opt updateOptions
	for i := 0; i < len(args); i++ {
		a := args[i]
		switch a {
		case "-y", "--yes":
			opt.assumeYes = true
		case "-h", "--help":
			return opt, fmt.Errorf("usage: %s rollback [-y] [backup-file-name]", bb_config.ProjectName)
		default:
			if strings.HasPrefix(a, "-") {
				return opt, fmt.Errorf("unknown flag %s", a)
			}
			if opt.backupName != "" {
				return opt, fmt.Errorf("unexpected argument %s", a)
			}
			if filepath.Base(a) != a {
				return opt, fmt.Errorf("回退只接受本安装目录中的备份文件名")
			}
			opt.backupName = a
		}
	}
	return opt, nil
}

func stdinIsTerminal() bool {
	return term.IsTerminal(int(os.Stdin.Fd()))
}

func confirmOrExit(assumeYes bool, prompt string) error {
	if assumeYes {
		return nil
	}
	if !stdinIsTerminal() {
		return fmt.Errorf("no terminal for confirm; pass -y to skip")
	}
	fmt.Printf("%s [yes/no]: ", prompt)
	line, err := bufio.NewReader(os.Stdin).ReadString('\n')
	if err != nil && err != io.EOF {
		return err
	}
	ans := strings.TrimSpace(strings.ToLower(line))
	if ans != "yes" && ans != "y" {
		return fmt.Errorf("cancelled")
	}
	return nil
}

// 同一次操作的程序、配置和单元共用后缀，避免同秒更新各自生成不同的备份名。
func bbUpdateBackupSuffix(t time.Time, paths ...string) string {
	suffix := ".bak_" + t.Format(backupTimeLayout)
	for _, path := range paths {
		if _, err := os.Lstat(path + suffix); !os.IsNotExist(err) {
			return fmt.Sprintf("%s_%d", suffix, t.UnixMilli())
		}
	}
	return suffix
}

func newestBinaryBackup(dir, appName string) (string, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return "", err
	}
	for i := len(entries) - 1; i >= 0; i-- {
		if name := entries[i].Name(); strings.HasPrefix(name, appName+".bak_") {
			return filepath.Join(dir, name), nil
		}
	}
	return "", fmt.Errorf("no backup matching %s.bak_* in %s", appName, dir)
}

func bbUpdateSaveFile(src, dst string, mode os.FileMode) error {
	// 中断后留下的半份程序不能成为可执行的回退目标。
	out, err := os.OpenFile(dst, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
	if err != nil {
		return err
	}
	if err = bbUpdateCopyTo(src, out); err == nil && mode != 0600 {
		err = os.Chmod(dst, mode)
	}
	if err != nil {
		_ = os.Remove(dst)
		return err
	}
	return nil
}

func bbUpdateCopyTo(src string, out *os.File) error {
	in, err := os.Open(src)
	if err != nil {
		out.Close()
		return err
	}
	defer in.Close()
	if _, err := io.Copy(out, in); err != nil {
		out.Close()
		return err
	}
	return out.Close()
}

func updateAction(args []string, app *bb_config.ExtendApp) error {
	opt, err := parseUpdateArgs(args)
	if err != nil {
		return err
	}
	return runUpdate(opt, app)
}

func rollbackAction(args []string, app *bb_config.ExtendApp) error {
	opt, err := parseRollbackArgs(args)
	if err != nil {
		return err
	}
	return runRollback(opt, app)
}
