//go:build !windows

package main

import (
	"net"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
)

func TestDesktopLaunchEnvironment(t *testing.T) {
	t.Setenv("CODEX_APP_SERVER_USE_LOCAL_DAEMON", "0")
	t.Setenv("CODEX_APP_SERVER_WS_URL", "ws://localhost:1")
	t.Setenv("CODEX_CLI_PATH", "old")
	cmd := desktopCommand("/tmp/test-home/.codex-mobile")
	if cmd.Path != gui || cmd.Dir != "/tmp/test-home" {
		t.Fatal("incorrect desktop path")
	}
	if os.Getenv("CODEX_APP_SERVER_USE_LOCAL_DAEMON") != "0" {
		t.Fatal("modified parent environment")
	}
	env := "\n" + strings.Join(cmd.Env, "\n") + "\n"
	for _, value := range []string{"CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "CODEX_CLI_PATH=/tmp/test-home/.codex-mobile/bin/cm-desktop", "CM_REAL_CODEX=" + cli, "CM_RUNTIME_DIR=/tmp/test-home/.codex-mobile/run"} {
		if !strings.Contains(env, "\n"+value+"\n") {
			t.Fatal(value)
		}
	}
	if strings.Contains(env, "\nCODEX_APP_SERVER_WS_URL=") || strings.Count(env, "\nCODEX_CLI_PATH=") != 1 {
		t.Fatal("ambiguous backend selection")
	}
}

func TestPruneDesktopRunsUnix(t *testing.T) {
	// Use short temp path under /tmp so Unix socket paths stay <104 bytes on macOS.
	base, err := os.MkdirTemp("/tmp", "mgy-prune-*")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	if err := os.Chmod(base, 0o700); err != nil {
		t.Fatal(err)
	}
	runRoot := filepath.Join(base, "run")
	if err := os.MkdirAll(runRoot, 0o700); err != nil {
		t.Fatal(err)
	}

	makeRun := func(name string, withLock, holdLock bool) (string, func()) {
		t.Helper()
		dir := filepath.Join(runRoot, name)
		if err := os.MkdirAll(dir, 0o700); err != nil {
			t.Fatal(err)
		}
		sock := filepath.Join(dir, "rpc.sock")
		ln, err := net.Listen("unix", sock)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.Chmod(sock, 0o600); err != nil {
			ln.Close()
			t.Fatal(err)
		}
		var lockFile *os.File
		if withLock {
			lockFile, err = os.OpenFile(filepath.Join(dir, unixRunLock), os.O_CREATE|os.O_RDWR, 0o600)
			if err != nil {
				ln.Close()
				t.Fatal(err)
			}
			if holdLock {
				if err := syscall.Flock(int(lockFile.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
					lockFile.Close()
					ln.Close()
					t.Fatal(err)
				}
			} else {
				_ = lockFile.Close()
				lockFile = nil
			}
		}
		return dir, func() {
			if lockFile != nil {
				_ = syscall.Flock(int(lockFile.Fd()), syscall.LOCK_UN)
				_ = lockFile.Close()
			}
			_ = ln.Close()
		}
	}

	// 1. Dead run (unlocked owner.lock + rpc.sock): must be pruned.
	// Note: close listener without unlinking by using net.UnixListener.SetUnlinkOnClose(false).
	deadDir := filepath.Join(runRoot, "run-dead001")
	if err := os.MkdirAll(deadDir, 0o700); err != nil {
		t.Fatal(err)
	}
	deadSock := filepath.Join(deadDir, "rpc.sock")
	deadLn, err := net.Listen("unix", deadSock)
	if err != nil {
		t.Fatal(err)
	}
	deadLn.(*net.UnixListener).SetUnlinkOnClose(false)
	if err := os.Chmod(deadSock, 0o600); err != nil {
		deadLn.Close()
		t.Fatal(err)
	}
	_ = deadLn.Close()
	if err := os.WriteFile(filepath.Join(deadDir, unixRunLock), nil, 0o600); err != nil {
		t.Fatal(err)
	}

	// 2. Live run (flock held on owner.lock + rpc.sock): must NOT be pruned.
	liveDir, releaseLive := makeRun("run-live001", true, true)
	defer releaseLive()

	// 3. Legacy run (rpc.sock without owner.lock): must NOT be pruned.
	legacyDir, releaseLegacy := makeRun("run-legacy1", false, false)
	defer releaseLegacy()

	pruneDesktopRuns(base)

	if _, err := os.Lstat(deadDir); !os.IsNotExist(err) {
		t.Fatalf("expected dead run dir %s to be pruned, stat err=%v", deadDir, err)
	}
	if _, err := os.Lstat(liveDir); err != nil {
		t.Fatalf("live run dir %s must NOT be pruned: %v", liveDir, err)
	}
	if _, err := os.Lstat(legacyDir); err != nil {
		t.Fatalf("legacy run dir %s must NOT be pruned: %v", legacyDir, err)
	}
}

func TestUnixPeerCredentialsAndVerifyPeer(t *testing.T) {
	base, err := os.MkdirTemp("/tmp", "mgy-peer-*")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)

	sock := filepath.Join(base, "rpc.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	acceptDone := make(chan net.Conn, 1)
	go func() {
		c, err := ln.Accept()
		if err == nil {
			acceptDone <- c
		}
	}()

	clientConn, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer clientConn.Close()
	serverConn := <-acceptDone
	defer serverConn.Close()

	pid, uid, supported, err := unixPeerCredentials(clientConn)
	if !supported {
		t.Skip("kernel unix peer credentials unsupported on this OS")
	}
	if err != nil {
		t.Fatalf("unixPeerCredentials failed: %v", err)
	}
	if pid != os.Getpid() || uid != uint32(os.Getuid()) {
		t.Fatalf("unexpected peer creds: pid=%d (want %d) uid=%d (want %d)", pid, os.Getpid(), uid, os.Getuid())
	}

	selfExe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	selfReal, _ := filepath.EvalSymlinks(selfExe)
	gotPath, err := resolveUnixPeerExecPath(os.Getpid())
	if err != nil || gotPath == "" {
		t.Fatalf("resolveUnixPeerExecPath failed: path=%q err=%v", gotPath, err)
	}
	gotReal, _ := filepath.EvalSymlinks(gotPath)
	if gotPath != selfExe && (selfReal == "" || gotReal != selfReal) {
		t.Fatalf("exec path mismatch: got %q (%q) want %q (%q)", gotPath, gotReal, selfExe, selfReal)
	}

	allowSelf := func(p string) bool {
		if p == selfExe {
			return true
		}
		r, _ := filepath.EvalSymlinks(p)
		return selfReal != "" && r == selfReal
	}
	if err := verifyUnixPeer(os.Getpid(), sock, clientConn, allowSelf); err != nil {
		t.Fatalf("verifyUnixPeer should pass for matching peer PID and executable: %v", err)
	}
	if err := verifyUnixPeer(os.Getpid()+1, sock, clientConn, allowSelf); err == nil {
		t.Fatal("verifyUnixPeer must fail closed on peer PID mismatch")
	}
	if err := verifyUnixPeer(os.Getpid(), sock, clientConn, func(string) bool { return false }); err == nil {
		t.Fatal("verifyUnixPeer must fail closed on disallowed executable path")
	}
	if err := verifyUnixPeer(1, sock, clientConn, allowSelf); err == nil {
		t.Fatal("verifyUnixPeer must reject pid <= 1")
	}

	// Verify backend allowlist path rules.
	home := "/Users/alice"
	if !isAllowedUnixBackendPath(cli, home) {
		t.Fatal("official CLI path must be allowed")
	}
	if !isAllowedUnixBackendPath("/Users/alice/.codex/packages/app-server-daemon/releases/0.1.0/CodexCLI.app/Contents/MacOS/codex", home) {
		t.Fatal("official daemon release path must be allowed")
	}
	for _, bad := range []string{
		"",
		"/tmp/codex",
		"/Users/alice/.codex/packages/app-server-daemon/releases/../../evil/MacOS/codex",
		"/Users/bob/.codex/packages/app-server-daemon/releases/0.1.0/MacOS/codex",
	} {
		if isAllowedUnixBackendPath(bad, home) {
			t.Fatalf("unexpected backend path allowed: %q", bad)
		}
	}
	if isAllowedUnixBackendPath("/.codex/packages/app-server-daemon/releases/0.1.0/MacOS/codex", "") {
		t.Fatal("empty home must not match root daemon prefix")
	}
}
