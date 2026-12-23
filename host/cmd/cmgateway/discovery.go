package main

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

func desktopRunning() bool {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	out, e := exec.CommandContext(ctx, "/bin/ps", "-ax", "-o", "comm=").Output()
	return e == nil && strings.Contains("\n"+string(out), "\n"+gui+"\n")
}

// Each desktop launch gets a new private directory. Detect replacement even
// when the application closes and reopens between consecutive checks.
func socketSet(dir string) string {
	paths, _ := filepath.Glob(filepath.Join(dir, "run", "run-*", "rpc.sock"))
	var valid []string
	for _, p := range paths {
		if info, err := os.Lstat(p); err == nil && info.Mode()&os.ModeSocket != 0 {
			valid = append(valid, p)
		}
	}
	return strings.Join(valid, "\x00")
}

func (g *gateway) watchDesktop(ctx context.Context) {
	ticker := time.NewTicker(2 * time.Second)
	defer ticker.Stop()
	previous := ""
	retries := 0
	for {
		sockets := socketSet(g.dir)
		if sockets != previous {
			g.invalidate()
			previous = sockets
			retries = 3
		}
		if sockets != "" && retries > 0 {
			// The CLI can bind before the account and project providers are ready.
			// Use only normal, verified, read-only discovery, never resume a thread.
			if ov := g.overview(); ov.desktop && ov.account != "" {
				retries = 0
			} else {
				retries--
				g.invalidate()
			}
		}
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		}
	}
}
