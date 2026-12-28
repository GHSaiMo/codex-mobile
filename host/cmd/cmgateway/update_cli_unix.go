//go:build !windows

package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
)

func installStagedGateway(_ string, stageDir string, stdout, stderr io.Writer) error {
	script := filepath.Join(stageDir, "install.sh")
	body, err := os.ReadFile(script)
	if err != nil {
		return fmt.Errorf("安装包缺少 install.sh: %w", err)
	}
	if !bytes.Contains(body, []byte("prebuilt=true")) {
		return errors.New("install.sh 校验失败（非预编译发布包）")
	}
	cmd := exec.Command("/bin/bash", script)
	cmd.Dir = stageDir
	cmd.Stdout = stdout
	cmd.Stderr = stderr
	if err := cmd.Run(); err != nil {
		return fmt.Errorf("执行安装脚本失败: %w", err)
	}
	return nil
}
