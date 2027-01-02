package main

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/winlaunch"
	"golang.org/x/sys/windows"
)

const windowsHost = true
const restartHint = "。请在保存工作后完全退出 Windows 桌面客户端，再重新打开。"
const unconfirmedBackend = "已连接 App Server，尚未确认 Windows 桌面是否使用它"

func pruneDesktopRuns(dir string)                { winlaunch.PruneRuns(filepath.Join(dir, "run")) }
func private(path string, mode os.FileMode) bool { return winlaunch.Private(path, mode) }
func stateDir(dir string) string                 { return filepath.Join(dir, "state") }
func prepareState(dir string) error {
	state := stateDir(dir)
	if err := winlaunch.CreatePrivate(state, true); err != nil {
		return err
	}
	for _, name := range []string{
		"server.pem", "panel-url", "peers.json",
		"e2ee_identity.json", "relay_machine_id",
		"push_channels.json", "voice_stt.json", "push_devices.json", "push_settings.json",
	} {
		p := filepath.Join(state, name)
		if _, err := os.Lstat(p); !os.IsNotExist(err) && !private(p, 0) {
			return os.ErrPermission
		}
	}
	return nil
}
func prepareGateway(dir string) error {
	if err := winlaunch.CreateContainer(dir); err != nil {
		return err
	}
	if err := winlaunch.CreatePrivate(filepath.Join(dir, "run"), true); err != nil {
		return err
	}
	return prepareState(dir)
}
func checkPeer(pid int, path string, conn net.Conn) error {
	return verifyWindowsPeer(pid, path, conn, winlaunch.PeerPID, winlaunch.Image, winlaunch.Backend)
}

func verifyWindowsPeer(
	pid int,
	path string,
	conn net.Conn,
	peerPID func(net.Conn) (int, error),
	imageOf func(int) (string, error),
	isBackend func(string) bool,
) error {
	if pid <= 1 {
		return errors.New("App Server peer PID mismatch")
	}
	peer, e := peerPID(conn)
	if e != nil {
		// Older Windows 10 builds can return WSAEOPNOTSUPP for SIO_AF_UNIX_GETPEERPID.
		// Fall back only on explicit unsupported-IOCTL errors when the socket resides
		// inside a verified current-user-only private directory; same-user SID and
		// signed OpenAI.Codex backend path verification still run below.
		if !errors.Is(e, winlaunch.ErrPeerPIDUnsupported) || path == "" || !private(path, os.ModeSocket) {
			return errors.New("App Server peer PID mismatch")
		}
		peer = pid
	} else if peer != pid {
		return errors.New("App Server peer PID mismatch")
	}
	image, e := imageOf(peer)
	if e != nil || !isBackend(image) {
		return errors.New("unexpected Windows App Server")
	}
	return nil
}
func desktopPeer(pid int, dir string) bool {
	ok, _ := verifyDesktopPeer(pid, dir)
	return ok
}

func verifyDesktopPeer(pid int, dir string) (bool, error) {
	return verifyWindowsDesktopPeer(pid, winlaunch.Adapter(dir), winlaunch.Parents, winlaunch.Image, winlaunch.Desktop)
}

func normalizeWindowsImagePath(p string) string {
	p = strings.TrimPrefix(p, `\\?\`)
	if p == "" {
		return ""
	}
	return filepath.Clean(p)
}

func verifyWindowsDesktopPeer(
	pid int,
	expectedAdapter string,
	parentsFn func() (map[int]int, error),
	imageFn func(int) (string, error),
	isDesktop func(string) bool,
) (bool, error) {
	if pid <= 1 {
		return false, nil
	}
	parents, err := parentsFn()
	if err != nil {
		// Retry once on transient Windows Toolhelp32 snapshot errors while keeping
		// a distinct probe error if the OS snapshot remains unavailable.
		time.Sleep(20 * time.Millisecond)
		parents, err = parentsFn()
		if err != nil {
			return false, err
		}
	}
	parent := parents[pid]
	if parent <= 1 {
		return false, nil
	}
	adapter, err := imageFn(parent)
	if err != nil {
		if errors.Is(err, os.ErrPermission) || errors.Is(err, windows.ERROR_INVALID_PARAMETER) || errors.Is(err, windows.ERROR_ACCESS_DENIED) {
			return false, nil
		}
		return false, err
	}
	if !strings.EqualFold(normalizeWindowsImagePath(adapter), normalizeWindowsImagePath(expectedAdapter)) {
		return false, nil
	}
	grandparent := parents[parent]
	if grandparent <= 1 {
		return false, nil
	}
	desktop, err := imageFn(grandparent)
	if err != nil {
		if errors.Is(err, os.ErrPermission) || errors.Is(err, windows.ERROR_INVALID_PARAMETER) || errors.Is(err, windows.ERROR_ACCESS_DENIED) {
			return false, nil
		}
		return false, err
	}
	return isDesktop(desktop), nil
}
func desktopRunning() bool { running, _ := winlaunch.HasDesktop(); return running }

func openPanel(url string) error {
	p, e := windows.UTF16PtrFromString(url)
	if e != nil {
		return e
	}
	return windows.ShellExecute(0, nil, p, nil, nil, windows.SW_SHOWNORMAL)
}

func openIndexed(root *os.Root, path string) (*os.File, error) { return root.Open(path) }
func singleLink(f *os.File, _ os.FileInfo) bool {
	var info windows.ByHandleFileInformation
	return windows.GetFileInformationByHandle(windows.Handle(f.Fd()), &info) == nil && info.NumberOfLinks == 1 && info.FileAttributes&windows.FILE_ATTRIBUTE_REPARSE_POINT == 0
}
func gitIndexCommand(ctx context.Context, dir string) (*exec.Cmd, error) {
	git, e := gitForWindows()
	if e != nil {
		return nil, e
	}
	cmd := exec.CommandContext(ctx, git, "--no-optional-locks", "-c", "core.fsmonitor=false", "-c", "core.hooksPath=NUL", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", ".")
	cmd.Dir = dir
	cmd.Env = []string{"SystemRoot=" + os.Getenv("SystemRoot"), "PATH=" + filepath.Dir(git), "GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=NUL", "GIT_TERMINAL_PROMPT=0", "GIT_ALLOW_PROTOCOL=", "LC_ALL=C"}
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	return cmd, nil
}
func launchDesktop(dir string) error {
	gui, e := winlaunch.Find()
	if e != nil {
		return e
	}
	adapter := winlaunch.Adapter(dir)
	if !winlaunch.Container(dir) || !private(filepath.Dir(adapter), os.ModeDir) || !private(adapter, 0) || !private(filepath.Join(dir, "run"), os.ModeDir) {
		return errors.New("请先安装当前用户的 Modex Windows 适配器")
	}
	var session uint32
	if windows.ProcessIdToSessionId(uint32(os.Getpid()), &session) != nil || session == 0 {
		return errors.New("请在 Windows 登录桌面中启动共享窗口")
	}
	running, e := winlaunch.HasDesktop()
	if e != nil || running {
		return errors.New("请先保存工作并完全退出已有桌面，再单次启动")
	}
	cmd := exec.Command(gui)
	cmd.Dir = filepath.Dir(dir)
	for _, s := range os.Environ() {
		k, _, _ := strings.Cut(s, "=")
		switch strings.ToUpper(k) {
		case "CODEX_CLI_PATH", "CODEX_APP_SERVER_WS_URL", "CODEX_APP_SERVER_USE_LOCAL_DAEMON", "CODEX_APP_RUNTIME_CLI_PATH", "MODEX_DESKTOP_ONCE":
			continue
		}
		cmd.Env = append(cmd.Env, s)
	}
	cmd.Env = append(cmd.Env, "CODEX_CLI_PATH="+adapter, "CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "MODEX_DESKTOP_ONCE=1")
	if e = cmd.Start(); e != nil {
		return fmt.Errorf("桌面启动失败: %w", e)
	}
	go cmd.Wait()
	return nil
}
func (g *gateway) launch() {
	g.mu.Lock()
	if g.switching {
		g.mu.Unlock()
		return
	}
	g.switching = true
	g.launchID++
	id := g.launchID
	g.note = "请保存工作并完全退出已有桌面。网关最多等待 15 分钟。"
	g.mu.Unlock()
	go func() {
		message := "等待已超时"
		defer func() {
			g.mu.Lock()
			defer g.mu.Unlock()
			if g.launchID == id && g.switching {
				g.switching = false
				g.note = message
			}
		}()
		for i := 0; i < 450; i++ {
			g.mu.Lock()
			active := g.switching && g.launchID == id
			g.mu.Unlock()
			if !active {
				return
			}
			running, e := winlaunch.HasDesktop()
			if e != nil {
				message = "无法确认已有桌面状态"
				return
			}
			if !running {
				g.mu.Lock()
				defer g.mu.Unlock()
				if !g.switching || g.launchID != id {
					return
				}
				if e := launchDesktop(g.dir); e != nil {
					message = e.Error()
				} else {
					message = "已发起启动，请刷新确认共享桌面是否已连接。"
				}
				return
			}
			time.Sleep(2 * time.Second)
		}
	}()
}

func windowsCommand(dir, command string) error {
	switch command {
	case "prepare":
		return winlaunch.CreatePrivate(filepath.Join(dir, "bin"), true)
	case "launch":
		return launchDesktop(dir)
	case "login-enable", "login-disable":
		if err := winlaunch.SetLogin(dir, command == "login-enable"); err != nil {
			return err
		}
		fallthrough
	case "login-status":
		on, err := winlaunch.LoginEnabled(dir)
		if err != nil {
			return err
		}
		fmt.Printf("loginRegistered=%t\n", on)
		return nil
	default:
		return errors.New("usage: cmgateway login enable|disable|status")
	}
}

func standalonePath(home string) string { return filepath.Join(home, "Modex Conversations") }
func createChatBase(base string) error {
	if e := winlaunch.CreateContainer(base); e != nil {
		return errDenied
	}
	return nil
}

// Sandbox read/traverse permissions on the container must not propagate to new workspaces.
func createChatDirectory(base string) (string, error) {
	dir := filepath.Join(base, "chat-"+rand.Text()[:12])
	if err := winlaunch.CreatePrivate(dir, false); err != nil {
		return "", err
	}
	return dir, nil
}

// Use the hardware flag rather than language-dependent interface names.
func lanInterface(it net.Interface) bool {
	row := windows.MibIfRow2{InterfaceIndex: uint32(it.Index)}
	if windows.GetIfEntry2Ex(0, &row) != nil {
		return false
	}
	const hardwareInterface = 1
	return row.InterfaceAndOperStatusFlags&hardwareInterface != 0 &&
		(row.Type == windows.IF_TYPE_ETHERNET_CSMACD || row.Type == windows.IF_TYPE_IEEE80211)
}

func configureCockpitCommand(cmd *exec.Cmd) {
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
}
