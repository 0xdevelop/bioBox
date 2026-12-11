package bb_custom_cmd

import (
	"fmt"
	"os"
	"os/exec"
	"os/user"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/0xdevelop/bioBox/bb_config"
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

func userUnitPath(appName string) string {
	if xdg := strings.TrimSpace(os.Getenv("XDG_CONFIG_HOME")); xdg != "" {
		return filepath.Join(xdg, "systemd", "user", appName+".service")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return filepath.Join(".config", "systemd", "user", appName+".service")
	}
	return filepath.Join(home, ".config", "systemd", "user", appName+".service")
}

func writeUserUnit(appDir, appName string, template []byte) error {
	text := string(template)
	text = strings.ReplaceAll(text, "__APP_DIR__", appDir)
	var b strings.Builder
	for _, line := range strings.Split(text, "\n") {
		trim := strings.TrimSpace(line)
		if strings.HasPrefix(trim, "User=") {
			continue
		}
		b.WriteString(line)
		b.WriteByte('\n')
	}
	dest := userUnitPath(appName)
	if err := os.MkdirAll(filepath.Dir(dest), 0755); err != nil {
		return err
	}
	fmt.Printf("write user unit -> %s\n", dest)
	return os.WriteFile(dest, []byte(b.String()), 0644)
}

func systemctlUser(args ...string) error {
	full := append([]string{"--user"}, args...)
	fmt.Printf("systemctl %s\n", strings.Join(full, " "))
	var cmd *exec.Cmd
	if os.Geteuid() == 0 {
		sudoUser := strings.TrimSpace(os.Getenv("SUDO_USER"))
		u, err := user.Lookup(sudoUser)
		if err != nil {
			return err
		}
		xdg := "/run/user/" + u.Uid
		runArgs := append([]string{"-u", sudoUser, "--", "env", "XDG_RUNTIME_DIR=" + xdg, "systemctl", "--user"}, args...)
		cmd = exec.Command("runuser", runArgs...)
	} else {
		cmd = exec.Command("systemctl", full...)
	}
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	return cmd.Run()
}

func restartService(appName string) error {
	if err := systemctlUser("daemon-reload"); err != nil {
		fmt.Printf("daemon-reload warn: %v\n", err)
	}
	if err := systemctlUser("restart", appName+".service"); err != nil {
		return fmt.Errorf("systemctl --user restart: %w", err)
	}
	return nil
}

func migrateUpdateConfig(configPath, defaultURL string, t time.Time) (bak string, err error) {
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
	bak = configBackupPath(configPath, t)
	if err := copyFile(configPath, bak, 0644); err != nil {
		return "", err
	}
	if err := os.WriteFile(configPath, []byte(newText), 0644); err != nil {
		_ = copyFile(bak, configPath, 0644)
		return bak, err
	}
	fmt.Printf("config backed up to %s; missing update keys filled\n", bak)
	return bak, nil
}



func replaceExecutable(candidate, dest string) error {
	tmpPath := dest + ".new"
	_ = os.Remove(tmpPath)
	if err := copyFile(candidate, tmpPath, 0755); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	if err := os.Chmod(tmpPath, 0755); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	if err := os.Rename(tmpPath, dest); err != nil {
		_ = os.Remove(tmpPath)
		return err
	}
	return nil
}


func runUpdate(opt updateOptions, app *bb_config.ExtendApp) error {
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
	configPath := app.AppConfigFilePath
	if configPath == "" {
		configPath = filepath.Join(appDir, "conf", "config.yaml")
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

	now := time.Now()
	candidate := filepath.Join(cache, app.AppName+".new")
	_ = os.Remove(candidate)
	if err := extractExactFile(zipPath, app.AppName, candidate); err != nil {
		return err
	}
	if err := os.Chmod(candidate, 0755); err != nil {
		return err
	}

	bak := binaryBackupPath(appDir, app.AppName, now)
	fmt.Printf("backup %s -> %s\n", exe, bak)
	if err := copyFile(exe, bak, 0755); err != nil {
		return err
	}

	cfgBak, err := migrateUpdateConfig(configPath, settings.UpstreamURL, now)
	if err != nil {
		return err
	}

	if unitTpl, ok, err := extractServiceTemplate(zipPath, app.AppName+".service"); err != nil {
		fmt.Printf("unit extract skipped: %v\n", err)
	} else if ok {
		unitDest := userUnitPath(app.AppName)
		if st, err := os.Stat(unitDest); err == nil && !st.IsDir() {
			unitBak := unitDest + ".bak_" + backupTimestamp(now)
			_ = copyFile(unitDest, unitBak, 0644)
		}
		if err := writeUserUnit(appDir, app.AppName, unitTpl); err != nil {
			fmt.Printf("unit write skipped: %v\n", err)
		}
	}

	fmt.Printf("install new binary -> %s\n", exe)
	if err := replaceExecutable(candidate, exe); err != nil {
		_ = copyFile(bak, exe, 0755)
		if cfgBak != "" {
			_ = copyFile(cfgBak, configPath, 0644)
		}
		return fmt.Errorf("replace binary failed, restored backup: %w", err)
	}

	if err := restartService(app.AppName); err != nil {
		fmt.Printf("restart failed; restoring binary from %s\n", bak)
		_ = copyFile(bak, exe, 0755)
		if cfgBak != "" {
			_ = copyFile(cfgBak, configPath, 0644)
		}
		return err
	}
	fmt.Printf("update done: %s -> %s; backup %s\n", app.Version, info.TagName, filepath.Base(bak))
	return nil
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
	var src string
	if opt.backupName != "" {
		src = filepath.Join(appDir, filepath.Base(opt.backupName))
		if _, err := os.Stat(src); err != nil {
			return fmt.Errorf("backup not found: %s", src)
		}
	} else {
		src, err = newestBinaryBackup(appDir, app.AppName)
		if err != nil {
			return err
		}
	}
	if err := confirmOrExit(opt.assumeYes, fmt.Sprintf("rollback %s using %s", app.AppName, filepath.Base(src))); err != nil {
		return err
	}

	now := time.Now()
	safety := binaryBackupPath(appDir, app.AppName, now)
	fmt.Printf("save current %s -> %s\n", exe, safety)
	if err := copyFile(exe, safety, 0755); err != nil {
		return err
	}

	stamp := strings.TrimPrefix(filepath.Base(src), app.AppName+".bak_")
	configPath := app.AppConfigFilePath
	if configPath == "" {
		configPath = filepath.Join(appDir, "conf", "config.yaml")
	}
	cfgCandidate := configPath + ".bak_" + stamp
	if st, err := os.Stat(cfgCandidate); err == nil && !st.IsDir() {
		cfgSafety := configBackupPath(configPath, now)
		fmt.Printf("save current config -> %s\n", cfgSafety)
		if err := copyFile(configPath, cfgSafety, 0644); err != nil {
			return err
		}
		fmt.Printf("restore config %s\n", cfgCandidate)
		if err := copyFile(cfgCandidate, configPath, 0644); err != nil {
			return err
		}
	}

	fmt.Printf("restore binary %s -> %s\n", src, exe)
	if err := replaceExecutable(src, exe); err != nil {
		_ = copyFile(safety, exe, 0755)
		return fmt.Errorf("rollback binary failed, kept current via %s: %w", filepath.Base(safety), err)
	}
	if err := restartService(app.AppName); err != nil {
		fmt.Printf("restart failed; restoring pre-rollback binary from %s\n", safety)
		_ = copyFile(safety, exe, 0755)
		return err
	}
	fmt.Printf("rollback done using %s\n", filepath.Base(src))
	return nil
}
