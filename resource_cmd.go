package main

import (
	"context"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"

	"github.com/0xdevelop/bioBox/bb_common/bb_app_path"
	"github.com/0xdevelop/bioBox/bb_common/bb_resource"
	"github.com/0xdevelop/bioBox/bb_config"
)

// Product resource command runs before normal app setup: no server/storage/systemd startup.
func resourceCommand(args []string) int {
	execDir, err := bb_app_path.ExecutableDir()
	if err != nil {
		return 1
	}
	fs := flag.NewFlagSet("resource", flag.ContinueOnError)
	fs.SetOutput(os.Stderr)
	runtimePath := fs.String("runtime", "", "expected official wrapper path for verification")
	file := fs.String("config", "conf/config.yaml", "configuration file, relative to --root")
	rootFlag := fs.String("root", "", "product/install prefix for config and resource_state; defaults to BIOBOX_PREFIX or the executable directory")
	envFileFlag := fs.String("env-file", "", "already-substituted runtime env (PROTENIX_ENV_FILE / PXDESIGN_ENV_FILE)")
	confirmFlag := fs.String("confirm", "", "confirmation token returned by resource status")
	if fs.Parse(args) != nil {
		return 2
	}
	rest := fs.Args()
	if *confirmFlag != "" {
		rest = append(append([]string{}, rest...), "--confirm", *confirmFlag)
	}
	root, err := resolveResourceRoot(*rootFlag, execDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		return 1
	}
	path, err := bb_app_path.Resolve(root, *file)
	if err != nil {
		return 1
	}
	if err = bb_config.EnsureConfigFile(path); err != nil {
		fmt.Fprintln(os.Stderr, "cannot create default resource configuration")
		return 1
	}
	if err = bb_config.LoadConfig(path); err != nil {
		fmt.Fprintln(os.Stderr, "cannot load resource configuration (contents suppressed)")
		return 1
	}
	setID := ""
	if len(rest) > 1 {
		setID = rest[1]
	}
	envFile := resolveResourceEnvFile(*envFileFlag, setID)
	if len(rest) > 1 && rest[0] == "verify" {
		if *runtimePath != "" {
			if err = bb_config.VerifyResourceRuntimeBindingAt(rest[1], *runtimePath, root); err != nil {
				fmt.Fprintln(os.Stderr, "configured resource/runtime binding mismatch")
				return 1
			}
		}
		if err = bb_config.VerifyResourceRuntimeAt(rest[1], root); err != nil {
			fmt.Fprintln(os.Stderr, "runtime revision not verified; Python was not started")
			return 1
		}
	}
	sets, errs := bb_config.BindResourceSets(bb_config.ResourceSession{
		Root:     root,
		EnvFiles: resourceEnvFiles(setID, envFile),
	})
	if setID != "" {
		if bindErr := errs[setID]; bindErr != nil {
			status := bb_resource.MisconfiguredSnapshot(setID, bindErr)
			if rest[0] == "status" || rest[0] == "prepare" {
				_ = bb_resource.WriteResourceCLIStatus(os.Stdout, status, len(rest) == 3 && rest[2] == "--summary")
				return 1
			}
			if e := json.NewEncoder(os.Stdout).Encode(status); e != nil {
				return 1
			}
			fmt.Fprintln(os.Stderr, bb_resource.FormatNotReady(status))
			return 1
		}
	}
	interactive := bb_resource.IsTerminal(os.Stdin)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	return bb_resource.RunCLI(ctx, bb_resource.Controller{Root: root, Sets: sets}, rest, os.Stdin, os.Stdout, os.Stderr, interactive)
}

func resolveResourceRoot(flagValue, execDir string) (string, error) {
	root := flagValue
	if root == "" {
		root = os.Getenv("BIOBOX_PREFIX")
	}
	if root == "" {
		root = execDir
	}
	return filepath.Abs(root)
}

func resolveResourceEnvFile(flagValue, setID string) string {
	if flagValue != "" {
		return flagValue
	}
	if strings.HasPrefix(setID, "pxdesign.") {
		return os.Getenv("PXDESIGN_ENV_FILE")
	}
	if strings.HasPrefix(setID, "protenix.") {
		return os.Getenv("PROTENIX_ENV_FILE")
	}
	return ""
}

func resourceEnvFiles(setID, envFile string) map[string]string {
	if envFile == "" {
		return nil
	}
	kind := "protenix"
	if strings.HasPrefix(setID, "pxdesign.") {
		kind = "pxdesign"
	}
	return map[string]string{kind: envFile}
}
