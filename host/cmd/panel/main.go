package main

import (
	"os"
	"os/exec"
	"path/filepath"
)

func main() {
	home, err := os.UserHomeDir()
	if err != nil {
		os.Exit(1)
	}
	cmd := exec.Command(filepath.Join(home, ".codex-mobile/bin/cmgateway"), "open")
	if cmd.Run() != nil {
		os.Exit(1)
	}
}
