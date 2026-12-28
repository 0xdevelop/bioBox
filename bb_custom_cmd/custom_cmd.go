package bb_custom_cmd

import (
	"fmt"
	"os"
	"runtime"
	"strings"

	"github.com/0xdevelop/bioBox/bb_config"
	"github.com/0xdevelop/bioBox/bb_custom_cmd/bb_user_unit"
)

var (
	customcommands = []string{"version", "update", "rollback"}
)

func cmdAllowed(cmd string) bool {
	for _, c := range customcommands {
		if c == cmd {
			return true
		}
	}
	return false
}

func versionAction(app *bb_config.ExtendApp) {
	fmt.Printf("  名       字  :  %s\n", app.AppName)
	fmt.Printf("  包       名  :  %s\n", app.BundleID)
	fmt.Printf("  版       本  :  %s\n", app.Version)
	fmt.Printf("  描       述  :  %s\n", app.Description)
	fmt.Printf("打  包  模  式 :  %s\n", app.CurrentRunMode.String())

	fmt.Printf("Git 提 交 Hash :  %.10s\n", app.GitCommitHash)
	fmt.Printf("Git提交时间 UTC:  %s\n", app.GitCommitTime)
	fmt.Printf("构  建  语  言 :  %s\n", app.GoVersion)
	fmt.Printf("构  建  系  统 :  %s\n", app.PackageOS)
	fmt.Printf("目  标  架  构 :  %s\n", runtime.GOARCH)
	fmt.Printf("构 建 时 间 UTC:  %s\n", app.PackageTime)
	fmt.Printf("用 户 单 元 能力:  %s\n", bb_user_unit.BBUserUnitCapability)
	if app.BuildInfoDigest != "" {
		_, digest, _ := strings.Cut(app.BuildInfoDigest, "=")
		fmt.Printf("构建记录 SHA256:  %s\n", digest)
	}
	if app.BuildInfo != "" {
		fmt.Printf("完整构建记录   :  %s version --build-info\n", os.Args[0])
	}
}

func HandleCustomCmds(args []string, sApp *bb_config.ExtendApp) {
	if len(args) == 1 {
		return
	}

	a_flag := args[1]
	if !cmdAllowed(a_flag) {
		fmt.Printf("not allow cmd\n")
		os.Exit(1)
	}

	switch a_flag {
	case "version":
		if len(args) == 3 && args[2] == "--build-info" {
			if sApp.BuildInfo == "" {
				fmt.Fprintln(os.Stderr, "当前程序没有内置构建记录")
				os.Exit(1)
			}
			fmt.Println(sApp.BuildInfo)
			os.Exit(0)
		}
		versionAction(sApp)
	case "update":
		if err := updateAction(args[2:], sApp); err != nil {
			fmt.Fprintf(os.Stderr, "update: %v\n", err)
			os.Exit(1)
		}
	case "rollback":
		if err := rollbackAction(args[2:], sApp); err != nil {
			fmt.Fprintf(os.Stderr, "rollback: %v\n", err)
			os.Exit(1)
		}
	default:
	}
	os.Exit(0)
}
