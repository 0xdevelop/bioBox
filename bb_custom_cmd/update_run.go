package bb_custom_cmd

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_custom_cmd/bb_user_unit"
	"github.com/mouuff/go-rocket-update/pkg/provider"
)

func refusePureRoot() error {
	if os.Geteuid() != 0 {
		return nil
	}
	sudoUser := strings.TrimSpace(os.Getenv("SUDO_USER"))
	if sudoUser == "" || sudoUser == "root" {
		return fmt.Errorf("refusing to run as root without a regular SUDO_USER; bioBox files and systemctl --user must belong to a regular user")
	}
	u, err := user.Lookup(sudoUser)
	if err != nil {
		return fmt.Errorf("SUDO_USER=%s invalid: %w", sudoUser, err)
	}
	uid, err := strconv.Atoi(u.Uid)
	if err != nil || uid == 0 {
		return fmt.Errorf("SUDO_USER must be a regular user, not root")
	}
	return nil
}

func reexecAsInstallUserIfRoot(args []string) error {
	if os.Geteuid() != 0 {
		return nil
	}
	sudoUser := strings.TrimSpace(os.Getenv("SUDO_USER"))
	u, err := user.Lookup(sudoUser)
	if err != nil {
		return err
	}
	xdg := "/run/user/" + u.Uid
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	// Preserve original argv (bioBox update ...) under the install user.
	cmd := exec.Command("runuser", append([]string{"-u", sudoUser, "--", "env", "XDG_RUNTIME_DIR=" + xdg, exe}, args[1:]...)...)
	cmd.Stdin = os.Stdin
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("re-exec as %s: %w", sudoUser, err)
	}
	os.Exit(0)
	return nil
}

func executablePath(app *bb_config.ExtendApp) (string, error) {
	if app != nil && app.AppRunAsDir != "" {
		p := filepath.Join(app.AppRunAsDir, app.AppName)
		if st, err := os.Stat(p); err == nil && !st.IsDir() {
			return p, nil
		}
	}
	return os.Executable()
}

func extractExactFile(zipPath, wantName, destPath string) error {
	p, err := provider.Decompress(zipPath)
	if err != nil {
		return err
	}
	if err := p.Open(); err != nil {
		return err
	}
	defer p.Close()

	var found string
	err = p.Walk(func(info *provider.FileInfo) error {
		base := filepath.Base(info.Path)
		if info.Mode.IsRegular() && base == wantName {
			found = info.Path
		}
		return nil
	})
	if err != nil {
		return err
	}
	if found == "" {
		return fmt.Errorf("package has no file named exactly %q", wantName)
	}
	fmt.Printf("extract %s -> %s\n", found, destPath)
	return p.Retrieve(found, destPath)
}

func extractServiceTemplate(zipPath, serviceName string) (content []byte, ok bool, err error) {
	p, err := provider.Decompress(zipPath)
	if err != nil {
		return nil, false, err
	}
	if err := p.Open(); err != nil {
		return nil, false, err
	}
	defer p.Close()

	var found string
	err = p.Walk(func(info *provider.FileInfo) error {
		if info.Mode.IsRegular() && filepath.Base(info.Path) == serviceName {
			found = info.Path
		}
		return nil
	})
	if err != nil {
		return nil, false, err
	}
	if found == "" {
		return nil, false, nil
	}
	tmp, err := os.CreateTemp("", "biobox-unit-*")
	if err != nil {
		return nil, false, err
	}
	tmpPath := tmp.Name()
	tmp.Close()
	defer os.Remove(tmpPath)
	if err := p.Retrieve(found, tmpPath); err != nil {
		return nil, false, err
	}
	b, err := os.ReadFile(tmpPath)
	if err != nil {
		return nil, false, err
	}
	return b, true, nil
}

func bbUpdateUnitDir() (string, error) {
	if xdg := strings.TrimSpace(os.Getenv("XDG_CONFIG_HOME")); xdg != "" {
		if !filepath.IsAbs(xdg) {
			return "", fmt.Errorf("XDG_CONFIG_HOME must be absolute")
		}
		return filepath.Join(xdg, "systemd", "user"), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, ".config", "systemd", "user"), nil
}

func bbUpdateUserUnit(exe string) (*bb_user_unit.BBUserUnit, error) {
	dir, err := bbUpdateUnitDir()
	if err != nil {
		return nil, err
	}
	return bb_user_unit.BBUserUnitResolve(dir, exe, bbUpdateSystemctl)
}

// update 和 rollback 均已在获取安装锁前切回安装用户。
func bbUpdateSystemctl(action string, args ...string) ([]byte, error) {
	full := append([]string{"--user", action}, args...)
	cmd := exec.Command("systemctl", full...)
	if action == "show" {
		return cmd.Output()
	}
	fmt.Printf("systemctl %s\n", strings.Join(full, " "))
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return nil, cmd.Run()
}

func migrateUpdateConfig(configPath, defaultURL, suffix string) (bak string, err error) {
	raw, err := os.ReadFile(configPath)
	if err != nil {
		if os.IsNotExist(err) {
			return "", nil
		}
		return "", err
	}
	text := string(raw)
	hasSection := false
	hasType := false
	hasURL := false
	lines := strings.Split(text, "\n")
	inUpdate := false
	for _, line := range lines {
		trim := strings.TrimSpace(line)
		if !inUpdate {
			if trim == "update:" || strings.HasPrefix(trim, "update:") {
				hasSection = true
				inUpdate = true
			}
			continue
		}
		if len(line) > 0 && line[0] != ' ' && line[0] != '\t' && !strings.HasPrefix(trim, "#") {
			break
		}
		key, _, ok := strings.Cut(trim, ":")
		if !ok {
			continue
		}
		switch strings.TrimSpace(key) {
		case "update_type":
			hasType = true
		case "upstream_url":
			hasURL = true
		}
	}
	if hasSection && hasType && hasURL {
		fmt.Println("config update section complete; leave config unchanged")
		return "", nil
	}

	var b strings.Builder
	emitted := false
	emitMissing := func() {
		if !hasType {
			b.WriteString("  update_type: \"github-release\"\n")
		}
		if !hasURL {
			b.WriteString("  upstream_url: \"" + defaultURL + "\"\n")
		}
	}
	inUpdate = false
	for _, line := range lines {
		trim := strings.TrimSpace(line)
		if !inUpdate {
			if trim == "update:" || strings.HasPrefix(trim, "update:") {
				inUpdate = true
				emitted = true
				b.WriteString(line)
				b.WriteByte('\n')
				emitMissing()
				continue
			}
			b.WriteString(line)
			b.WriteByte('\n')
			continue
		}
		if len(line) > 0 && line[0] != ' ' && line[0] != '\t' && !strings.HasPrefix(trim, "#") {
			inUpdate = false
			b.WriteString(line)
			b.WriteByte('\n')
			continue
		}
		b.WriteString(line)
		b.WriteByte('\n')
	}
	if !emitted {
		if !strings.HasSuffix(b.String(), "\n") {
			b.WriteByte('\n')
		}
		b.WriteString("update:\n")
		emitMissing()
	}
	newText := b.String()
	if newText == text {
		return "", nil
	}
	bak = configPath + suffix
	if err := bbUpdateSaveFile(configPath, bak, 0600); err != nil {
		return "", err
	}
	if err := os.WriteFile(configPath, []byte(newText), 0644); err != nil {
		return bak, err
	}
	fmt.Printf("config backed up to %s; missing update keys filled\n", bak)
	return bak, nil
}

func bbUpdateReplaceFile(candidate, dest string, mode os.FileMode) error {
	src, err := os.Open(candidate)
	if err != nil {
		return err
	}
	defer src.Close()
	return bbUpdateReplaceFrom(src, dest, mode)
}

func bbUpdateReplaceFrom(src io.Reader, dest string, mode os.FileMode) error {
	tmp, err := os.CreateTemp(filepath.Dir(dest), "."+filepath.Base(dest)+"-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err := bbUpdateCopyTo(src, tmp); err != nil {
		return err
	}
	if err := os.Chmod(tmp.Name(), mode); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), dest)
}

// 升级和回退共用同一恢复规则。只登记本次实际改写的文件，全部复原才允许重启。
type bbUpdateSnapshot struct {
	exe, suffix         string
	unit                *bb_user_unit.BBUserUnit
	replaced, wroteUnit bool
	config              string
	configMode          os.FileMode
}

func bbUpdateRestore(s bbUpdateSnapshot) error {
	var err error
	if s.replaced {
		err = bbUpdateReplaceFile(s.exe+s.suffix, s.exe, 0755)
	}
	if s.config != "" {
		err = errors.Join(err, bbUpdateReplaceFile(s.config+s.suffix, s.config, s.configMode))
	}
	if s.wroteUnit {
		err = errors.Join(err, bbUpdateReplaceFile(s.unit.Path()+s.suffix, s.unit.Path(), 0644))
	}
	if err != nil {
		return err
	}
	if s.replaced {
		return s.unit.Sync()
	}
	if s.wroteUnit {
		return s.unit.Reload()
	}
	return nil
}

func runUpdate(opt updateOptions, app *bb_config.ExtendApp) (err error) {
	if err := refusePureRoot(); err != nil {
		return err
	}
	if err := reexecAsInstallUserIfRoot(os.Args); err != nil {
		return err
	}
	exe, err := executablePath(app)
	if err != nil {
		return err
	}
	appDir := filepath.Dir(exe)
	lock, err := bbUpdateLock(appDir)
	if err != nil {
		return err
	}
	defer lock.Close()
	unit, err := bbUpdateUserUnit(exe)
	if err != nil {
		return err
	}
	configPath := app.AppConfigFilePath
	if configPath == "" {
		configPath = filepath.Join(appDir, "conf", "config.yaml")
	}

	if _, err := bbUpdateLocalFile(appDir, exe); err != nil {
		return err
	}
	if _, err := bbUpdateLocalFile(appDir, configPath); err != nil && !os.IsNotExist(err) {
		return err
	}
	settings, err := loadUpdateSettings(configPath)
	if err != nil {
		return err
	}
	apiURL, err := releaseAPIURL(settings.UpstreamURL)
	if err != nil {
		return err
	}
	fmt.Printf("current version: %s\n", app.Version)
	fmt.Printf("query %s\n", apiURL)
	info, err := fetchLatestRelease(apiURL)
	if err != nil {
		return err
	}
	fmt.Printf("latest version: %s\n", info.TagName)
	if sameVersion(app.Version, info.TagName) {
		fmt.Println("already latest; nothing to do")
		return nil
	}
	downloadURL, asset, err := prepareDownloadURL(settings, info.TagName)
	if err != nil {
		return err
	}
	digest, err := assetDigest(info, asset)
	if err != nil {
		return err
	}
	if err := confirmOrExit(opt.assumeYes, fmt.Sprintf("update %s %s -> %s", app.AppName, app.Version, info.TagName)); err != nil {
		return err
	}

	cache, err := cacheDir(appDir)
	if err != nil {
		return err
	}
	zipPath := filepath.Join(cache, asset)
	fmt.Printf("download %s\n", downloadURL)
	if err := downloadWithProgress(downloadURL, zipPath); err != nil {
		return err
	}
	if err := verifySHA256File(zipPath, digest); err != nil {
		return fmt.Errorf("%w (install dir unchanged)", err)
	}

	candidate := filepath.Join(cache, app.AppName+".new")
	_ = os.Remove(candidate)
	if err := extractExactFile(zipPath, app.AppName, candidate); err != nil {
		return err
	}
	if err := os.Chmod(candidate, 0755); err != nil {
		return err
	}
	unitTpl, hasUnit, err := extractServiceTemplate(zipPath, app.AppName+".service")
	if err != nil {
		return err
	}
	if hasUnit {
		unitTpl, err = unit.Render(unitTpl)
		if err != nil {
			return err
		}
	}

	// 下载期间可能发生卸载或单元变更，写入前复核。
	current, err := bbUpdateUserUnit(exe)
	if err != nil {
		return err
	}
	if current.Path() != unit.Path() {
		return fmt.Errorf("下载期间用户单元发生变化，停止更新")
	}
	target, err := current.OpenTarget(candidate)
	if err != nil {
		return err
	}
	defer target.Close()
	unitDest := current.Path()
	cfgStat, err := bbUpdateLocalFile(appDir, configPath)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	suffix := bbUpdateBackupSuffix(time.Now(), exe, configPath, unitDest)
	bak := exe + suffix
	fmt.Printf("backup %s -> %s\n", exe, bak)
	if err := bbUpdateSaveFile(exe, bak, 0755); err != nil {
		return err
	}

	before := bbUpdateSnapshot{exe: exe, unit: current, suffix: suffix}
	defer func() {
		if err == nil {
			return
		}
		if restore := bbUpdateRestore(before); restore != nil {
			err = errors.Join(err, fmt.Errorf("更新失败且恢复不完整，请核对 %s 和 %s: %w", bak, unitDest, restore))
			return
		}
		// 失败更新的临时副本不能遮住上一次成功升级留下的目标。
		err = errors.Join(err, os.Remove(bak))
	}()
	if cfgStat != nil {
		cfgBak, err := migrateUpdateConfig(configPath, settings.UpstreamURL, suffix)
		if cfgBak != "" {
			before.config, before.configMode = configPath, cfgStat.Mode().Perm()
		}
		if err != nil {
			return err
		}
	}
	if hasUnit {
		path := unitDest + suffix
		if err := bbUpdateSaveFile(unitDest, path, 0644); err != nil {
			return err
		}
		before.wroteUnit = true
		fmt.Printf("write user unit -> %s\n", unitDest)
		if err := os.WriteFile(unitDest, unitTpl, 0644); err != nil {
			return err
		}
	}

	fmt.Printf("install new binary -> %s\n", exe)
	if err := bbUpdateReplaceFrom(target, exe, 0755); err != nil {
		return fmt.Errorf("replace binary failed: %w", err)
	}

	before.replaced = true
	if err := current.Sync(); err != nil {
		return err
	}
	fmt.Printf("update done: %s -> %s; backup %s\n", app.Version, info.TagName, filepath.Base(bak))
	return nil
}

// 维护命令只操作本实例的常规文件，配置的父目录也不得经链接跳到另一套安装。
func bbUpdateLocalFile(appDir, path string) (os.FileInfo, error) {
	info, err := os.Lstat(path)
	if err != nil {
		return nil, err
	}
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil || !info.Mode().IsRegular() || resolved != path || !strings.HasPrefix(path, appDir+string(os.PathSeparator)) {
		return nil, fmt.Errorf("文件不属于当前安装或不是普通文件: %s", path)
	}
	return info, nil
}

func runRollback(opt updateOptions, app *bb_config.ExtendApp) error {
	if err := refusePureRoot(); err != nil {
		return err
	}
	if err := reexecAsInstallUserIfRoot(os.Args); err != nil {
		return err
	}
	exe, err := executablePath(app)
	if err != nil {
		return err
	}
	appDir := filepath.Dir(exe)
	lock, err := bbUpdateLock(appDir)
	if err != nil {
		return err
	}
	defer lock.Close()
	var src string
	if opt.backupName != "" {
		if filepath.Base(opt.backupName) != opt.backupName ||
			(!strings.HasPrefix(opt.backupName, app.AppName+".bak_") && !strings.HasPrefix(opt.backupName, app.AppName+".rollback_")) {
			return fmt.Errorf("请指定 %s 的本地备份文件名", app.AppName)
		}
		src = filepath.Join(appDir, opt.backupName)
	} else {
		src, err = newestBinaryBackup(appDir, app.AppName)
		if err != nil {
			return err
		}
	}
	backup, err := bbUpdateLocalFile(appDir, src)
	if err != nil {
		return err
	}
	if backup.Size() == 0 || backup.Mode().Perm()&0111 == 0 {
		return fmt.Errorf("备份不可执行或为空: %s", src)
	}
	current, err := bbUpdateLocalFile(appDir, exe)
	if err != nil {
		return err
	}
	if current.Size() == backup.Size() {
		have, err := bbUpdateFileSHA256(exe)
		if err != nil {
			return err
		}
		want, err := bbUpdateFileSHA256(src)
		if err != nil {
			return err
		}
		if have == want {
			fmt.Printf("主程序已是 %s 对应的版本，配置和服务保持不变。\n", filepath.Base(src))
			return nil
		}
	}

	configPath := app.AppConfigFilePath
	if configPath == "" {
		configPath = filepath.Join(appDir, "conf", "config.yaml")
	}
	cfgCandidate := configPath + strings.TrimPrefix(filepath.Base(src), app.AppName)
	_, err = bbUpdateLocalFile(appDir, cfgCandidate)
	withConfig := err == nil
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	var cfgMode os.FileMode
	if withConfig {
		st, err := bbUpdateLocalFile(appDir, configPath)
		if err != nil {
			return err
		}
		cfgMode = st.Mode().Perm()
		fmt.Printf("将同步恢复配置 %s\n", cfgCandidate)
	}
	if err := confirmOrExit(opt.assumeYes, fmt.Sprintf("rollback %s using %s", app.AppName, filepath.Base(src))); err != nil {
		return err
	}
	unit, err := bbUpdateUserUnit(exe)
	if err != nil {
		return err
	}

	target, err := unit.OpenTarget(src)
	if err != nil {
		return err
	}
	defer target.Close()

	// 保护副本可显式指定，但永远不参与下一次默认选择。
	suffix := fmt.Sprintf(".rollback_%d", time.Now().UnixMilli())
	before := bbUpdateSnapshot{exe: exe, unit: unit, suffix: suffix}
	safety, cfgSafety := exe+suffix, configPath+suffix
	fmt.Printf("save current %s -> %s\n", exe, safety)
	if err := bbUpdateSaveFile(exe, safety, 0755); err != nil {
		return err
	}
	if withConfig {
		if err := bbUpdateSaveFile(configPath, cfgSafety, 0600); err != nil {
			return err
		}
		if err := bbUpdateReplaceFile(cfgCandidate, configPath, cfgMode); err != nil {
			return err
		}
		before.config, before.configMode = configPath, cfgMode
	}

	fmt.Printf("restore binary %s -> %s\n", src, exe)
	err = bbUpdateReplaceFrom(target, exe, 0755)
	before.replaced = err == nil
	if before.replaced && unit.WasActive() {
		err = unit.Sync()
	}
	if err != nil {
		if restore := bbUpdateRestore(before); restore != nil {
			return errors.Join(err, fmt.Errorf("恢复不完整，请核对保护副本 %s 和用户单元 %s: %w", safety, unit.Path(), restore))
		}
		return fmt.Errorf("回退失败，已恢复操作前状态，修复后可重试 %s: %w", filepath.Base(src), err)
	}
	fmt.Printf("rollback done using %s\n", filepath.Base(src))
	return nil
}
