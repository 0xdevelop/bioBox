package bb_user_unit

import (
	"crypto/sha256"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

// BBUserUnitCommand 由调用方在安装用户身份下执行 systemctl --user，返回标准输出和执行错误。
type BBUserUnitCommand func(action string, args ...string) ([]byte, error)

// BBUserUnit 只记录已核实归属的单元和操作前状态，恢复时沿用同一单元。
type BBUserUnit struct {
	path, exe string
	wasActive bool
	run       BBUserUnitCommand
}

func (u *BBUserUnit) Path() string { return u.path }

func (u *BBUserUnit) WasActive() bool { return u.wasActive }

func bbUserUnitMatches(text, appDir, appName string) bool {
	var start, work bool
	for line := range strings.SplitSeq(text, "\n") {
		key, _, ok := strings.Cut(line, "=")
		if !ok {
			continue
		}
		switch strings.TrimSpace(key) {
		case "ExecStart":
			if start || line != "ExecStart="+filepath.Join(appDir, appName) {
				return false
			}
			start = true
		case "WorkingDirectory":
			if work || line != "WorkingDirectory="+appDir {
				return false
			}
			work = true
		}
	}
	return start && work
}

// BBUserUnitResolve 要求固定单元和按前缀命名的单元中，只有一个与当前程序及已加载配置匹配。
func BBUserUnitResolve(dir, exe string, run BBUserUnitCommand) (*BBUserUnit, error) {
	if run == nil {
		return nil, fmt.Errorf("缺少用户单元执行回调")
	}
	appDir, appName := filepath.Dir(exe), filepath.Base(exe)
	digest := sha256.Sum256([]byte(appDir))
	var dest string
	for _, name := range []string{appName + ".service", fmt.Sprintf("%s-%x.service", appName, digest[:8])} {
		path := filepath.Join(dir, name)
		st, err := os.Lstat(path)
		if os.IsNotExist(err) {
			continue
		}
		if err != nil {
			return nil, err
		}
		if !st.Mode().IsRegular() {
			continue
		}
		raw, err := os.ReadFile(path)
		if err != nil {
			return nil, err
		}
		if bbUserUnitMatches(string(raw), appDir, appName) {
			if dest != "" {
				return nil, fmt.Errorf("多个用户单元指向 %s，停止操作", appDir)
			}
			dest = path
		}
	}
	if dest == "" {
		return nil, fmt.Errorf("没有与 %s 匹配的用户单元，停止操作", appDir)
	}
	unit := &BBUserUnit{path: dest, exe: exe, run: run}
	active, err := unit.loaded()
	if err != nil {
		return nil, err
	}
	unit.wasActive = active
	return unit, nil
}

func (u *BBUserUnit) loaded() (bool, error) {
	dest, exe := u.path, u.exe
	out, err := u.run("show", "-p", "LoadState,ActiveState,FragmentPath,WorkingDirectory,ExecStart,NeedDaemonReload", filepath.Base(dest))
	if err != nil {
		return false, fmt.Errorf("无法确认用户单元 %s 的归属: %w", dest, err)
	}
	state := "\n" + string(out) + "\n"
	if !strings.Contains(state, "\nLoadState=loaded\n") || !strings.Contains(state, "\nNeedDaemonReload=no\n") ||
		!strings.Contains(state, "\nFragmentPath="+dest+"\n") || !strings.Contains(state, "\nWorkingDirectory="+filepath.Dir(exe)+"\n") ||
		!strings.Contains(state, "\nExecStart={ path="+exe+" ; ") {
		return false, fmt.Errorf("用户管理器载入的单元与 %s 不一致，停止操作", dest)
	}
	switch {
	case strings.Contains(state, "\nActiveState=active\n"):
		return true, nil
	case strings.Contains(state, "\nActiveState=inactive\n"), strings.Contains(state, "\nActiveState=failed\n"):
		return false, nil
	default:
		return false, fmt.Errorf("用户单元 %s 状态不明或正在切换，停止操作", dest)
	}
}

// Render 将交付模板绑定到已核实的程序，拒绝其他目录或重复启动指令。
func (u *BBUserUnit) Render(template []byte) ([]byte, error) {
	appDir, appName := filepath.Dir(u.exe), filepath.Base(u.exe)
	text := strings.ReplaceAll(string(template), "__APP_DIR__", appDir)
	var b strings.Builder
	for line := range strings.SplitSeq(text, "\n") {
		trim := strings.TrimSpace(line)
		if strings.HasPrefix(trim, "User=") {
			continue
		}
		b.WriteString(line)
		b.WriteByte('\n')
	}
	if !bbUserUnitMatches(b.String(), appDir, appName) {
		return nil, fmt.Errorf("更新包的用户单元与安装目录不符")
	}
	return []byte(b.String()), nil
}

// Reload 仅重载单元，供恢复已写入的单元模板使用。
func (u *BBUserUnit) Reload() error {
	if _, err := u.run("daemon-reload"); err != nil {
		return fmt.Errorf("systemctl --user daemon-reload: %w", err)
	}
	return nil
}

// Sync 复核加载结果，仅重启原本运行的单元并检查实际状态。
func (u *BBUserUnit) Sync() error {
	if err := u.Reload(); err != nil {
		return err
	}
	active, err := u.loaded()
	if err != nil {
		return err
	}
	if !u.wasActive {
		if active {
			return fmt.Errorf("用户单元 %s 已被其他操作启动", u.path)
		}
		return nil
	}
	if _, err := u.run("restart", filepath.Base(u.path)); err != nil {
		return fmt.Errorf("systemctl --user restart: %w", err)
	}
	active, err = u.loaded()
	if err != nil {
		return err
	}
	if !active {
		return fmt.Errorf("重启后用户单元 %s 未运行", u.path)
	}
	return nil
}
