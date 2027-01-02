package main

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"

	"codex-mobile/host/internal/winlaunch"
	"golang.org/x/sys/windows"
)

// Windows has no exec(2). The adapter owns the exact child it starts and
// forwards JSONL for the lifetime of this desktop connection.
func main() {
	if err := runWindows(); err != nil {
		var exit *exec.ExitError
		if errors.As(err, &exit) {
			os.Exit(exit.ExitCode())
		}
		fmt.Fprintln(os.Stderr, "Modex desktop:", err)
		os.Exit(1)
	}
}

func runWindows() error {
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	dir := filepath.Join(home, ".codex-mobile")
	self, err := os.Executable()
	if err != nil {
		return err
	}
	parent, err := winlaunch.Image(os.Getppid())
	direct := err == nil && winlaunch.Desktop(parent) && strings.EqualFold(self, winlaunch.Adapter(dir))
	if !direct {
		parent, err = winlaunch.Find()
		if err != nil {
			return err
		}
	}
	cli := winlaunch.CLI(parent)
	once := os.Getenv("MODEX_DESKTOP_ONCE") == "1"
	os.Unsetenv("MODEX_DESKTOP_ONCE")
	os.Unsetenv("CODEX_CLI_PATH")
	os.Setenv("CODEX_APP_RUNTIME_CLI_PATH", cli)
	os.Setenv("PATH", filepath.Dir(cli)+";"+os.Getenv("PATH"))
	args := os.Args[1:]
	if !direct || !isDefaultServer(args) || (!once && !winlaunch.Requested(dir)) {
		cmd := exec.Command(cli, args...)
		cmd.Stdin = os.Stdin
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr
		cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
		return cmd.Run()
	}
	return sharedWindows(cli, filepath.Join(dir, "run"), args, os.Stdin, os.Stdout)
}

func sharedWindows(cli, root string, args []string, in io.Reader, out io.Writer) error {
	if !winlaunch.Private(root, os.ModeDir) {
		return os.ErrPermission
	}
	dir := filepath.Join(root, "run-"+rand.Text()[:10])
	path := filepath.Join(dir, "rpc.sock")
	if len(path) > 102 {
		return errors.New("Windows socket path too long")
	}
	if err := winlaunch.CreatePrivate(dir, false); err != nil {
		return err
	}
	defer os.Remove(dir)
	release, err := winlaunch.ClaimRun(dir)
	if err != nil {
		return err
	}
	defer release()
	defer os.Remove(path)
	job, err := windows.CreateJobObject(nil, nil)
	if err != nil {
		return err
	}
	defer windows.CloseHandle(job)
	var limit windows.JOBOBJECT_EXTENDED_LIMIT_INFORMATION
	limit.BasicLimitInformation.LimitFlags = windows.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
	if _, err := windows.SetInformationJobObject(job, windows.JobObjectExtendedLimitInformation, uintptr(unsafe.Pointer(&limit)), uint32(unsafe.Sizeof(limit))); err != nil {
		return err
	}
	cmd := exec.Command(cli, append(args, "--listen", "unix://"+path)...)
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true}
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		return err
	}
	defer func() { _ = cmd.Process.Kill(); _ = cmd.Wait() }()
	child, err := windows.OpenProcess(windows.PROCESS_SET_QUOTA|windows.PROCESS_TERMINATE, false, uint32(cmd.Process.Pid))
	if err != nil {
		return err
	}
	err = windows.AssignProcessToJobObject(job, child)
	windows.CloseHandle(child)
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	// Winsock may report WSAEINVAL while the socket path does not exist.
	for !winlaunch.Private(path, os.ModeSocket) {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(40 * time.Millisecond):
		}
	}
	ws, err := connect(ctx, path)
	if err != nil {
		return err
	}
	defer ws.Close()
	pid, err := winlaunch.PeerPID(ws.UnderlyingConn())
	if err != nil {
		if !errors.Is(err, winlaunch.ErrPeerPIDUnsupported) {
			return errors.New("unexpected server PID")
		}
		// Adapter created the private run directory, holds owner.lock, and owns cmd
		// in its Job Object. On Windows 10 builds lacking SIO_AF_UNIX_GETPEERPID,
		// still verify the spawned process is our same-user signed Codex backend.
		if image, imgErr := winlaunch.Image(cmd.Process.Pid); imgErr != nil || !winlaunch.Backend(image) {
			return errors.New("unexpected server PID")
		}
	} else if pid != cmd.Process.Pid {
		return errors.New("unexpected server PID")
	}
	done := make(chan error, 2)
	go func() { done <- bridgeInput(ws, in, nil) }()
	go func() { done <- bridgeOutput(ws, out, nil) }()
	return <-done
}
