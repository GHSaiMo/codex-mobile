//go:build darwin || linux

// The official CLI owns its process and the user-only socket. The child only translates JSONL.
package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"

	"codex-mobile/host/internal/maclaunch"
)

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

func run() error {
	if len(os.Args) == 3 && os.Args[1] == "--cm-transport" {
		pid, _ := strconv.Atoi(os.Getenv("CM_DESKTOP_PID"))
		return transport(os.Args[2], pid)
	}

	self, err := os.Executable()
	if err != nil {
		return err
	}
	args := os.Args[1:]
	automatic := os.Getenv("CM_REAL_CODEX") == "" && os.Getenv("CM_RUNTIME_DIR") == ""
	root := os.Getenv("CM_RUNTIME_DIR")
	real := os.Getenv("CM_REAL_CODEX")
	guiPID := 0
	if automatic {
		// The login variable is visible to other applications. Stay transparent
		// for ordinary CLI commands and for servers outside the desktop.
		real = maclaunch.CLI
		base := filepath.Dir(filepath.Dir(self))
		root = filepath.Join(base, "run")
		if self != maclaunch.Adapter(base) || !isDefaultServer(args) ||
			privateDir(base) != nil || privateDir(filepath.Dir(self)) != nil ||
			!maclaunch.Requested(base) || privateDir(root) != nil ||
			!maclaunch.SocketFits(base) {
			os.Unsetenv("CODEX_CLI_PATH")
			return syscall.Exec(real, append([]string{real}, args...), os.Environ())
		}
	}
	if real == maclaunch.CLI && isDefaultServer(args) {
		guiPID = maclaunch.DesktopPID(os.Getppid())
	}
	if automatic && guiPID <= 1 {
		os.Unsetenv("CODEX_CLI_PATH")
		return syscall.Exec(real, append([]string{real}, args...), os.Environ())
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
		_ = os.RemoveAll(private)
		return errors.New("socket path too long")
	}
	// Only pass the GUI streams to the local translator. The signed bundled program
	// handles every desktop tool, sign-in and server request with its normal identity.
	child := exec.Command(self, "--cm-transport", path)
	child.Stdin = os.Stdin
	child.Stdout = os.Stdout
	child.Stderr = os.Stderr
	child.Env = []string{"HOME=" + os.Getenv("HOME"), "CM_DESKTOP_PID=" + strconv.Itoa(guiPID)}
	if err := child.Start(); err != nil {
		_ = os.RemoveAll(private)
		return err
	}
	cleanupOnExecFail := func() {
		if child.Process != nil {
			_ = child.Process.Kill()
			_ = child.Wait()
		}
		_ = os.RemoveAll(private)
	}
	dev, err := os.OpenFile(os.DevNull, os.O_RDWR, 0)
	if err != nil {
		cleanupOnExecFail()
		return err
	}
	for _, fd := range []int{0, 1} {
		if err = syscall.Dup2(int(dev.Fd()), fd); err != nil {
			_ = dev.Close()
			cleanupOnExecFail()
			return err
		}
	}
	dev.Close()
	if err := syscall.Exec(real, append(append([]string{real}, args...), "--listen", "unix://"+path), os.Environ()); err != nil {
		cleanupOnExecFail()
		return err
	}
	return nil
}
func transport(path string, guiPID int) error {
	dir := filepath.Dir(path)
	if err := privateDir(dir); err != nil {
		return err
	}
	parent := os.Getppid()
	if parent < 2 || filepath.Base(path) != "rpc.sock" || !strings.HasPrefix(filepath.Base(dir), "run-") {
		return errors.New("unexpected runtime directory")
	}
	defer os.Remove(dir)
	lockPath := filepath.Join(dir, "owner.lock")
	lockFile, err := os.OpenFile(lockPath, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	if err := syscall.Flock(int(lockFile.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		_ = lockFile.Close()
		return err
	}
	defer func() {
		_ = syscall.Flock(int(lockFile.Fd()), syscall.LOCK_UN)
		_ = lockFile.Close()
		if _, err := os.Lstat(path); os.IsNotExist(err) {
			_ = os.Remove(lockPath)
		}
	}()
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
	observeRequest, observeResponse, closeObserver := observePredictions(ctx, dir, guiPID)
	defer closeObserver()
	done := make(chan error, 2)
	go func() { done <- bridgeInput(ws, os.Stdin, observeRequest) }()
	go func() { done <- bridgeOutput(ws, os.Stdout, observeResponse) }()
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
