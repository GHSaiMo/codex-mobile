//go:build !windows

package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"time"
)

func runModexRestart(dir string, stdout, stderr io.Writer) error {
	const label = "local.codexmobile.gateway"
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	domain := "gui/" + strconv.Itoa(os.Getuid())
	serviceTarget := domain + "/" + label
	plist := filepath.Join(home, "Library", "LaunchAgents", label+".plist")

	loaded := exec.Command("/bin/launchctl", "print", serviceTarget).Run() == nil
	if loaded {
		cmd := exec.Command("/bin/launchctl", "kickstart", "-k", serviceTarget)
		cmd.Stdout = stdout
		cmd.Stderr = stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("重启 LaunchAgent 失败: %w", err)
		}
	} else {
		if _, err := os.Stat(plist); err != nil {
			return errors.New("未找到已安装的 macOS LaunchAgent（~/Library/LaunchAgents/local.codexmobile.gateway.plist），请先运行安装脚本或手动启动网关")
		}
		cmd := exec.Command("/bin/launchctl", "bootstrap", domain, plist)
		cmd.Stdout = stdout
		cmd.Stderr = stderr
		if err := cmd.Run(); err != nil {
			return fmt.Errorf("启动 LaunchAgent 失败: %w", err)
		}
	}

	deadline := time.Now().Add(8 * time.Second)
	for time.Now().Before(deadline) {
		if _, err := localPanel(stateDir(dir)); err == nil {
			_, _ = fmt.Fprintln(stdout, "Modex 网关已重启并就绪（~/.codex-mobile/.env 配置已重新加载）。")
			return nil
		}
		time.Sleep(250 * time.Millisecond)
	}
	_, _ = fmt.Fprintln(stdout, "已触发 Modex 网关重启，可用 `modex logs` 查看启动日志。")
	return nil
}
