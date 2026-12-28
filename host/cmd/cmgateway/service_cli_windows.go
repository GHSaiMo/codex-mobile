//go:build windows

package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"syscall"
)

func runModexRestart(dir string, stdout, stderr io.Writer) error {
	startScript := filepath.Join(dir, "bin", "start-windows.ps1")
	if _, err := os.Stat(startScript); err != nil {
		return errors.New("未找到 start-windows.ps1，请先运行 install-windows.ps1 安装 Modex 网关")
	}

	stopCmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", startScript, "-Stop")
	stopCmd.Stdout = stdout
	stopCmd.Stderr = stderr
	stopCmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	_ = stopCmd.Run()

	startCmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", startScript, "-NoOpen")
	startCmd.Stdout = stdout
	startCmd.Stderr = stderr
	startCmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	if err := startCmd.Run(); err != nil {
		return fmt.Errorf("重启 Windows 网关失败: %w", err)
	}
	_, _ = fmt.Fprintln(stdout, "Modex 网关已重启并就绪（~/.codex-mobile/.env 配置已重新加载）。")
	return nil
}
