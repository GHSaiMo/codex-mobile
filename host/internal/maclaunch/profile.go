// Package maclaunch describes the fixed macOS desktop installation supported
// by this gateway. It is also used by the CLI adapter and its ancestry checks.
package maclaunch

import (
	"context"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

const (
	GUI        = "/Applications/ChatGPT.app/Contents/MacOS/ChatGPT"
	CLI        = "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"
	framework  = "/Applications/ChatGPT.app/Contents/Frameworks/Codex Framework.framework/Versions/"
	Preference = "shared-launch"
	Enabled    = "enabled\n"
	Disabled   = "disabled\n"
)

func Adapter(base string) string { return filepath.Join(base, "bin", "cm-desktop") }

// Account for the longest random suffix returned by os.MkdirTemp.
func SocketFits(base string) bool {
	return len(filepath.Join(base, "run", "run-4294967295", "rpc.sock")) <= 102
}

func Requested(base string) bool {
	b, err := os.ReadFile(filepath.Join(base, Preference))
	return err == nil && string(b) == Enabled
}

// The launchd variable is visible to other GUI apps. Only change the
// transport of the official app or its own Electron helper's local server.
func FromDesktop(parent int) bool {
	return fromDesktop(parent, process)
}
func fromDesktop(parent int, lookup func(int) (int, string)) bool {
	if parent <= 1 {
		return false
	}
	next, image := lookup(parent)
	if image == GUI {
		return true
	}
	if next <= 1 || !strings.HasPrefix(image, framework) || path.Clean(image) != image || !strings.Contains(image, "/Helpers/") || !strings.Contains(image, ".app/Contents/MacOS/") {
		return false
	}
	_, owner := lookup(next)
	return owner == GUI
}
func process(pid int) (int, string) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	data, err := exec.CommandContext(ctx, "/bin/ps", "-ww", "-p", strconv.Itoa(pid), "-o", "ppid=,comm=").Output()
	if err != nil {
		return 0, ""
	}
	raw, path, ok := strings.Cut(strings.TrimSpace(string(data)), " ")
	p, err := strconv.Atoi(raw)
	if !ok || err != nil {
		return 0, ""
	}
	return p, strings.TrimSpace(path)
}
