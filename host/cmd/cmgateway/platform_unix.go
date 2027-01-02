//go:build !windows

package main

import (
	"context"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/maclaunch"
)

const windowsHost = false

const unixRunLock = "owner.lock"

// pruneDesktopRuns mirrors winlaunch.PruneRuns: only prune run-* directories
// carrying both the adapter's flock-protected owner.lock and rpc.sock when the
// kernel confirms no live adapter holds the lock. Older adapters without
// owner.lock, incomplete startups, and live desktops are never touched.
func pruneDesktopRuns(dir string) {
	runRoot := filepath.Join(dir, "run")
	if !private(runRoot, os.ModeDir) {
		return
	}
	entries, err := os.ReadDir(runRoot)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !e.IsDir() || !strings.HasPrefix(e.Name(), "run-") {
			continue
		}
		runDir := filepath.Join(runRoot, e.Name())
		if !private(runDir, os.ModeDir) {
			continue
		}
		sock := filepath.Join(runDir, "rpc.sock")
		marker := filepath.Join(runDir, unixRunLock)
		if !private(sock, os.ModeSocket) || !private(marker, 0) {
			continue
		}
		f, err := os.OpenFile(marker, os.O_RDWR|syscall.O_NOFOLLOW, 0)
		if err != nil {
			continue
		}
		if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
			_ = f.Close()
			continue
		}
		dirEntries, readErr := os.ReadDir(runDir)
		removed := readErr == nil && len(dirEntries) == 2 && private(sock, os.ModeSocket) && os.Remove(sock) == nil
		_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
		_ = f.Close()
		if removed {
			_ = os.Remove(marker)
			_ = os.Remove(runDir)
		}
	}
}

const restartHint = "。检测到运行中的桌面，若启动完成后仍未连接，请在任务结束后用 ⌘Q 完全退出并重开。"
const unconfirmedBackend = "已连接默认 daemon，尚未确认桌面是否使用它"

func desktopPeer(int, string) bool                { return true }
func verifyDesktopPeer(int, string) (bool, error) { return true, nil }
func stateDir(dir string) string   { return dir }
func prepareState(string) error    { return nil }
func prepareGateway(dir string) error {
	if err := os.MkdirAll(filepath.Join(dir, "run"), 0700); err != nil || !private(dir, os.ModeDir) {
		return os.ErrPermission
	}
	return nil
}
func openPanel(url string) error { return exec.Command("/usr/bin/open", url).Run() }
func openIndexed(root *os.Root, path string) (*os.File, error) {
	return root.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
}
func singleLink(_ *os.File, st os.FileInfo) bool {
	stat, ok := st.Sys().(*syscall.Stat_t)
	return ok && stat.Nlink == 1
}
func gitIndexCommand(ctx context.Context, dir string) (*exec.Cmd, error) {
	cmd := exec.CommandContext(ctx, "/usr/bin/git", "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ".")
	cmd.Dir = dir
	cmd.Env = []string{"PATH=/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=/dev/null", "GIT_TERMINAL_PROMPT=0", "GIT_ALLOW_PROTOCOL=", "LC_ALL=C"}
	return cmd, nil
}
func private(path string, mode os.FileMode) bool {
	info, e := os.Stat(path)
	if e != nil || info.Mode()&os.ModeType != mode || info.Mode().Perm()&0077 != 0 {
		return false
	}
	st, ok := info.Sys().(*syscall.Stat_t)
	return ok && st.Uid == uint32(os.Getuid())
}

func isAllowedUnixBackendPath(path, home string) bool {
	if path == "" {
		return false
	}
	cleanPath := filepath.Clean(path)
	if path == cli || cleanPath == cli {
		return true
	}
	if home == "" {
		return false
	}
	daemonPrefix := filepath.Join(filepath.Clean(home), ".codex", "packages", "app-server-daemon", "releases") + string(filepath.Separator)
	return strings.HasPrefix(cleanPath, daemonPrefix) && strings.HasSuffix(cleanPath, "/MacOS/codex")
}

func resolveUnixPeerExecPath(pid int) (string, error) {
	if path, err := unixProcessPath(pid); err == nil && strings.TrimSpace(path) != "" {
		return strings.TrimSpace(path), nil
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	out, err := exec.CommandContext(ctx, "/bin/ps", "-p", strconv.Itoa(pid), "-o", "comm=").Output()
	if err != nil {
		return "", err
	}
	return strings.TrimSpace(string(out)), nil
}

func verifyUnixPeer(pid int, socket string, conn net.Conn, allowed func(execPath string) bool) error {
	if pid <= 1 {
		return fmt.Errorf("invalid pid")
	}
	peerPID, peerUID, supported, credErr := unixPeerCredentials(conn)
	if supported {
		if credErr != nil || peerPID != pid || peerUID != uint32(os.Getuid()) {
			return fmt.Errorf("unverified socket")
		}
	} else {
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		defer cancel()
		out, e := exec.CommandContext(ctx, "/usr/sbin/lsof", "-nP", "-a", "-p", strconv.Itoa(pid), "-U", "-Fn").Output()
		if e != nil || !strings.Contains(string(out), "\nn"+socket+"\n") {
			return fmt.Errorf("unverified socket")
		}
	}
	path, err := resolveUnixPeerExecPath(pid)
	if err != nil || !allowed(path) {
		return fmt.Errorf("unexpected backend")
	}
	return nil
}

func checkPeer(pid int, socket string, conn net.Conn) error {
	home, homeErr := os.UserHomeDir()
	if homeErr != nil {
		home = ""
	}
	return verifyUnixPeer(pid, socket, conn, func(execPath string) bool {
		return isAllowedUnixBackendPath(execPath, home)
	})
}
func desktopRunning() bool {
	ctx, cancel := context.WithTimeout(context.Background(), time.Second)
	defer cancel()
	out, e := exec.CommandContext(ctx, "/bin/ps", "-ax", "-o", "comm=").Output()
	return e == nil && strings.Contains("\n"+string(out), "\n"+gui+"\n")
}

const gui = maclaunch.GUI
const cli = maclaunch.CLI

func (g *gateway) launch() {
	g.mu.Lock()
	if g.switching {
		g.mu.Unlock()
		return
	}
	g.switching = true
	g.launchID++
	attempt := g.launchID
	g.note = "请保存工作并用 ⌘Q 退出原桌面，网关将在 15 分钟内等候。"
	g.mu.Unlock()
	go func() {
		msg := "已超过 15 分钟，未启动桌面"
		defer func() {
			g.mu.Lock()
			defer g.mu.Unlock()
			if attempt == g.launchID && g.switching {
				g.switching = false
				g.note = msg
			}
		}()
		clear := 0
		for i := 0; i < 900; i++ {
			g.mu.Lock()
			active := g.switching && attempt == g.launchID
			g.mu.Unlock()
			if !active {
				return
			}
			out, e := exec.Command("/bin/ps", "-ax", "-o", "comm=").Output()
			if e != nil {
				msg = "无法确认原桌面是否已退出，已取消启动"
				return
			}
			if strings.Contains(string(out), gui+"\n") {
				clear = 0
			} else {
				clear++
			}
			if clear < 3 {
				time.Sleep(time.Second)
				continue
			}
			cmd := desktopCommand(g.dir)
			g.mu.Lock()
			if !g.switching || g.launchID != attempt {
				g.mu.Unlock()
				return
			}
			err := cmd.Start()
			g.mu.Unlock()
			if err != nil {
				msg = "桌面未能启动"
				return
			}
			go cmd.Wait()
			msg = "已发起启动。请稍后刷新，确认已连接共享桌面及工具数量。"
			return
		}
	}()
}

func desktopCommand(dir string) *exec.Cmd {
	cmd := exec.Command(gui)
	cmd.Dir = filepath.Dir(dir)
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	for _, entry := range os.Environ() {
		key, _, _ := strings.Cut(entry, "=")
		switch key {
		case "CODEX_APP_SERVER_WS_URL", "CODEX_APP_SERVER_USE_LOCAL_DAEMON", "CODEX_CLI_PATH", "CM_REAL_CODEX", "CM_RUNTIME_DIR":
			continue
		}
		cmd.Env = append(cmd.Env, entry)
	}
	cmd.Env = append(cmd.Env, "CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "CODEX_CLI_PATH="+maclaunch.Adapter(dir), "CM_REAL_CODEX="+cli, "CM_RUNTIME_DIR="+filepath.Join(dir, "run"))
	return cmd
}

func windowsCommand(string, string) error { return os.ErrInvalid }

func standalonePath(home string) string {
	return filepath.Join(home, "Library", "Application Support", "Codex Mobile", "Conversations")
}
func createChatDirectory(base string) (string, error) { return os.MkdirTemp(base, "chat-") }
func createChatBase(base string) error                { return os.MkdirAll(base, 0700) }
func lanInterface(it net.Interface) bool              { return strings.HasPrefix(it.Name, "en") }

func configureCockpitCommand(*exec.Cmd) {}
