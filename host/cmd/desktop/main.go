//go:build darwin || linux

// The official CLI owns its process and the user-only socket. The child only translates JSONL.
package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/maclaunch"

	"github.com/gorilla/websocket"
)

const maxMessage = 100 << 20

// Match ordinary local app-server invocations only. Startup, login, maintenance,
// explicit transports, and any unrecognized modes stay with the original CLI.
func isDefaultServer(argv []string) bool {
	found := false
	for i := 0; i < len(argv); i++ {
		arg := argv[i]
		switch {
		case arg == "app-server" && !found:
			found = true
		case arg == "--mcp-launch-cwd" || arg == "--plugin-mcp-launch-cwd":
			i += 3
			if i >= len(argv) {
				return false
			}
		case arg == "-c" || arg == "--config" || arg == "--enable" || arg == "--disable" || arg == "--log-dir" || arg == "--forced-login-method":
			i++
			if i >= len(argv) {
				return false
			}
		case strings.HasPrefix(arg, "--config=") || strings.HasPrefix(arg, "--enable=") || strings.HasPrefix(arg, "--disable="):
		case arg == "--analytics-default-enabled" || arg == "--strict-config":
		default:
			return false
		}
	}
	return found
}

func privateDir(p string) error {
	if !filepath.IsAbs(p) || p != filepath.Clean(p) {
		return errors.New("need a clean, absolute CM_RUNTIME_DIR")
	}
	f, err := os.Lstat(p)
	if err != nil {
		return err
	}
	stat, ok := f.Sys().(*syscall.Stat_t)
	if !ok || !f.IsDir() || f.Mode().Perm() != 0700 || stat.Uid != uint32(os.Geteuid()) {
		return errors.New("runtime directory must be owned by this user and mode 0700")
	}
	return nil
}

func bridgeInput(ws *websocket.Conn, in io.Reader) error {
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), maxMessage+2)
	for sc.Scan() {
		line := sc.Bytes()
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		if len(line) > maxMessage {
			return errors.New("oversize stdio frame")
		}
		if err := ws.WriteMessage(websocket.TextMessage, line); err != nil {
			return err
		}
	}
	return sc.Err()
}

func bridgeOutput(ws *websocket.Conn, out io.Writer) error {
	ws.SetReadLimit(maxMessage)
	for {
		kind, p, err := ws.ReadMessage()
		if err != nil {
			return err
		}
		if kind != websocket.TextMessage || bytes.ContainsAny(p, "\r\n") {
			return errors.New("unexpected frame for JSONL")
		}
		if _, err := out.Write(append(p, '\n')); err != nil {
			return err
		}
	}
}

func connect(ctx context.Context, path string) (*websocket.Conn, error) {
	d := websocket.Dialer{HandshakeTimeout: 2 * time.Second, NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", path)
	}}
	for {
		ws, _, err := d.DialContext(ctx, "ws://localhost/rpc", nil)
		if err == nil {
			return ws, nil
		}
		if !errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED) {
			return nil, err
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(25 * time.Millisecond):
		}
	}
}

func run() error {
	if len(os.Args) == 3 && os.Args[1] == "--cm-transport" {
		return transport(os.Args[2])
	}

	self, err := os.Executable()
	if err != nil {
		return err
	}
	args := os.Args[1:]
	automatic := os.Getenv("CM_REAL_CODEX") == "" && os.Getenv("CM_RUNTIME_DIR") == ""
	root := os.Getenv("CM_RUNTIME_DIR")
	real := os.Getenv("CM_REAL_CODEX")
	if automatic {
		// The login variable is visible to other applications. Stay transparent
		// for ordinary CLI commands and for servers outside the desktop.
		real = maclaunch.CLI
		base := filepath.Dir(filepath.Dir(self))
		root = filepath.Join(base, "run")
		if self != maclaunch.Adapter(base) || !isDefaultServer(args) ||
			privateDir(base) != nil || privateDir(filepath.Dir(self)) != nil ||
			!maclaunch.Requested(base) || privateDir(root) != nil ||
			!maclaunch.SocketFits(base) || !maclaunch.FromDesktop(os.Getppid()) {
			os.Unsetenv("CODEX_CLI_PATH")
			return syscall.Exec(real, append([]string{real}, args...), os.Environ())
		}
	}
	if !filepath.IsAbs(real) {
		return errors.New("CM_REAL_CODEX must point to the real CLI")
	}
	target, err := os.Stat(real)
	if err != nil {
		return err
	}
	current, err := os.Stat(self)
	if err != nil {
		return err
	}
	if os.SameFile(target, current) {
		return errors.New("refusing recursive launch")
	}
	// Do not propagate the launcher selection to later subprocesses.
	for _, key := range []string{"CM_REAL_CODEX", "CM_RUNTIME_DIR", "CODEX_CLI_PATH"} {
		os.Unsetenv(key)
	}
	// App-supplied runtime tools must use the bundled CLI, never this executable.
	if err := os.Setenv("CODEX_APP_RUNTIME_CLI_PATH", real); err != nil {
		return err
	}
	os.Setenv("PATH", filepath.Dir(real)+":"+os.Getenv("PATH"))
	if !automatic && !isDefaultServer(args) {
		return syscall.Exec(real, append([]string{real}, args...), os.Environ())
	}
	if err := privateDir(root); err != nil {
		return err
	}
	private, err := os.MkdirTemp(root, "run-")
	if err != nil {
		return err
	}
	path := filepath.Join(private, "rpc.sock")
	if len(path) > 102 {
		return errors.New("socket path too long")
	}
	// Only pass the GUI streams to the local translator. The signed bundled program
	// handles every desktop tool, sign-in and server request with its normal identity.
	child := exec.Command(self, "--cm-transport", path)
	child.Stdin = os.Stdin
	child.Stdout = os.Stdout
	child.Stderr = os.Stderr
	child.Env = []string{"HOME=" + os.Getenv("HOME")}
	if err := child.Start(); err != nil {
		return err
	}
	dev, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		return err
	}
	for _, fd := range []int{0, 1} {
		if err = syscall.Dup2(int(dev.Fd()), fd); err != nil {
			return err
		}
	}
	dev.Close()
	return syscall.Exec(real, append(append([]string{real}, args...), "--listen", "unix://"+path), os.Environ())
}
func transport(path string) error {
	dir := filepath.Dir(path)
	if err := privateDir(dir); err != nil {
		return err
	}
	parent := os.Getppid()
	if parent < 2 || filepath.Base(path) != "rpc.sock" || !strings.HasPrefix(filepath.Base(dir), "run-") {
		return errors.New("unexpected runtime directory")
	}
	defer os.Remove(dir)
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	setup, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	ws, err := connect(setup, path)
	if err != nil {
		return err
	}
	defer ws.Close()
	// A Unix listener does not observe GUI EOF. Only finish this invocation's own
	// backend, after rechecking both the original parent and its unique socket.
	defer func() {
		if parent != os.Getppid() {
			return
		}
		args, err := exec.Command("/bin/ps", "-ww", "-p", strconv.Itoa(parent), "-o", "command=").Output()
		if err != nil || !strings.Contains(string(args), "/MacOS/codex ") ||
			!strings.HasSuffix(strings.TrimSpace(string(args)), " --listen unix://"+path) || parent != os.Getppid() {
			return
		}
		_ = syscall.Kill(parent, syscall.SIGTERM)
		for i := 0; i < 60 && parent == os.Getppid(); i++ {
			time.Sleep(50 * time.Millisecond)
		}
		if parent != os.Getppid() {
			_ = os.Remove(path)
		}
	}()
	done := make(chan error, 2)
	go func() { done <- bridgeInput(ws, os.Stdin) }()
	go func() { done <- bridgeOutput(ws, os.Stdout) }()
	select {
	case <-ctx.Done():
		return nil
	case e := <-done:
		return e
	}
}
func main() {
	if err := run(); err != nil {
		fmt.Fprintln(os.Stderr, "shared-runtime:", err)
		os.Exit(1)
	}
}
