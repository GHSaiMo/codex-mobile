//go:build windows

package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
)

func copyDirFiles(src, dst string) error {
	if err := os.MkdirAll(dst, 0700); err != nil {
		return err
	}
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		data, err := os.ReadFile(filepath.Join(src, entry.Name()))
		if err != nil {
			return err
		}
		if err := os.WriteFile(filepath.Join(dst, entry.Name()), data, 0600); err != nil {
			return err
		}
	}
	return nil
}

func isWindowsDesktopAdapterRunning(binDir string) bool {
	ps := fmt.Sprintf(
		"$bin = '%s'; $p = @(Get-Process -Name cm-desktop -ErrorAction SilentlyContinue | Where-Object { $_.Path -and (Split-Path -Parent $_.Path) -eq $bin }); if ($p.Count -gt 0) { exit 2 } else { exit 0 }",
		strings.ReplaceAll(binDir, "'", "''"),
	)
	cmd := exec.Command("powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	err := cmd.Run()
	return err != nil
}

func installStagedGateway(dir string, stageDir string, stdout, _ io.Writer) error {
	script := filepath.Join(stageDir, "install.ps1")
	body, err := os.ReadFile(script)
	if err != nil {
		return fmt.Errorf("安装包缺少 install.ps1: %w", err)
	}
	if !bytes.Contains(body, []byte("$prebuilt = $true")) {
		return errors.New("install.ps1 校验失败（非预编译发布包）")
	}

	binDir := filepath.Join(dir, "bin")
	if isWindowsDesktopAdapterRunning(binDir) {
		return errors.New("检测到共享 Codex 桌面正在运行。请先保存工作并完全退出 Codex 桌面后，再重新执行 modex update。")
	}

	handoffDir, err := os.MkdirTemp("", "modex-apply-*")
	if err != nil {
		return fmt.Errorf("创建 Windows 更新暂存目录失败: %w", err)
	}
	if err := copyDirFiles(stageDir, handoffDir); err != nil {
		_ = os.RemoveAll(handoffDir)
		return fmt.Errorf("准备 Windows 更新文件失败: %w", err)
	}

	helperPath := filepath.Join(handoffDir, "apply-update.ps1")
	startScript := filepath.Join(binDir, "start-windows.ps1")
	helperBody := fmt.Sprintf(`$ErrorActionPreference = 'Stop'
$parentPid = %d
$handoff = '%s'
$startScript = '%s'
try {
    for ($i = 0; $i -lt 50; $i++) {
        if (-not (Get-Process -Id $parentPid -ErrorAction SilentlyContinue)) { break }
        Start-Sleep -Milliseconds 150
    }
    if (Test-Path -LiteralPath $startScript -PathType Leaf) {
        try { & $startScript -Stop } catch {}
    }
    & (Join-Path $handoff 'install.ps1') -NoOpen
} finally {
    Start-Sleep -Milliseconds 300
    Remove-Item -LiteralPath $handoff -Recurse -Force -ErrorAction SilentlyContinue
}
`,
		os.Getpid(),
		strings.ReplaceAll(handoffDir, "'", "''"),
		strings.ReplaceAll(startScript, "'", "''"),
	)
	if err := os.WriteFile(helperPath, []byte(helperBody), 0600); err != nil {
		_ = os.RemoveAll(handoffDir)
		return err
	}

	cmd := exec.Command("powershell.exe", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", helperPath)
	cmd.Dir = handoffDir
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	if err := cmd.Start(); err != nil {
		_ = os.RemoveAll(handoffDir)
		return fmt.Errorf("启动 Windows 更新程序失败: %w", err)
	}
	_, _ = fmt.Fprintln(stdout, "已在后台启动 Windows 网关更新，几秒后将自动重启 Modex 网关。")
	return nil
}
