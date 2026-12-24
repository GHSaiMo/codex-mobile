// Windows login companion. It never opens Codex or retries a mobile request.
package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/winlaunch"
	"golang.org/x/sys/windows"
)

func main() {
	home, err := os.UserHomeDir()
	if err != nil {
		return
	}
	dir := filepath.Join(home, ".codex-mobile")
	self, err := os.Executable()
	var session uint32
	if err != nil || !strings.EqualFold(self, winlaunch.Agent(dir)) ||
		windows.ProcessIdToSessionId(uint32(os.Getpid()), &session) != nil || session == 0 ||
		!winlaunch.Container(dir) || !winlaunch.Private(filepath.Dir(self), os.ModeDir) || !winlaunch.Private(self, 0) {
		return
	}
	lock, err := winlaunch.Lock(dir, "agent.lock")
	if err != nil {
		return
	}
	defer lock.Close()
	gateway := filepath.Join(dir, "bin", "cmgateway.exe")
	delay := time.Second
	for {
		enabled, err := winlaunch.LoginEnabled(dir)
		if err != nil || !enabled || !winlaunch.Private(gateway, 0) {
			return
		}
		cmd := exec.Command(gateway)
		cmd.Dir = dir
		cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
		start := time.Now()
		if err = cmd.Run(); err == nil {
			return
		}
		// A failed update or a busy port must not cause a hot restart loop.
		if time.Since(start) > time.Minute {
			delay = time.Second
		}
		time.Sleep(delay)
		delay = min(2*delay, time.Minute)
	}
}
