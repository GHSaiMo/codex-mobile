package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"testing"
	"time"
)

// Explicit local integration test, never part of routine build/test. Uses the
// signed-in account, a disposable GUI profile, and a separate endpoint tree.
// No mobile listener, thread/resume, messages, tools or config writes.
func TestSignedInProfile(t *testing.T) {
	if os.Getenv("CM_TEST_SIGNED_IN_GUI") != "yes" {
		t.Skip("requires an installed gateway and an existing account")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	tmp, err := os.MkdirTemp("/private/tmp", "cm6-go-")
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		// The desktop can still be finishing its per-profile artifact cache.
		// Keep the unique profile directory owned while those writers drain.
		time.Sleep(5 * time.Second)
		for i := 0; i < 5; i++ {
			if err := os.RemoveAll(tmp); err == nil {
				return
			}
			time.Sleep(time.Second)
		}
		t.Error("could not remove disposable profile", tmp)
	}()
	dir := filepath.Join(tmp, "mobile")
	profile := filepath.Join(tmp, "profile")
	for _, p := range []string{dir, profile, filepath.Join(dir, "run")} {
		if err = os.Mkdir(p, 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err = os.Symlink(filepath.Join(home, ".codex-mobile/bin"), filepath.Join(dir, "bin")); err != nil {
		t.Fatal(err)
	}
	cmd := desktopCommand(dir)
	cmd.Args = append(cmd.Args, "--user-data-dir="+profile, "--no-first-run", "--disable-background-networking")
	cmd.Env = append(cmd.Env, "CODEX_HOME="+filepath.Join(home, ".codex"), "CODEX_ELECTRON_USER_DATA_PATH="+profile, "CODEX_ELECTRON_START_IN_BACKGROUND=1")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	done := make(chan struct{})
	go func() { cmd.Wait(); close(done) }()
	var ov Overview
	defer func() {
		// Only the exact process started here can receive this signal.
		_ = cmd.Process.Signal(syscall.SIGTERM)
		select {
		case <-done:
		case <-time.After(8 * time.Second):
			_ = cmd.Process.Kill()
			<-done
		}
		if ov.pid > 1 {
			for n := 0; n < 80 && syscall.Kill(ov.pid, 0) == nil; n++ {
				time.Sleep(100 * time.Millisecond)
			}
			if syscall.Kill(ov.pid, 0) == nil {
				t.Error("test server did not exit with its GUI")
			}
		}
	}()
	g := gateway{dir: dir}
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	for !ov.desktop {
		select {
		case <-ctx.Done():
			t.Fatal("test GUI did not expose a private socket")
		case <-done:
			t.Fatal("test GUI exited early")
		case <-time.After(time.Second):
			ov = g.overview()
		}
	}
	time.Sleep(5 * time.Second)
	label := ov.describe()
	t.Logf("%s · projects %d · chats %d", label, len(ov.Projects), len(ov.Chats))
	if !strings.Contains(label, "codex_app ") || strings.Contains(label, "codex_app 0") {
		t.Error("desktop tools unavailable")
	}
}

func TestCurrentProjectReadOnly(t *testing.T) {
	if os.Getenv("CM_TEST_CURRENT_PROJECT") != "yes" || os.Getenv("CODEX_THREAD_ID") == "" {
		t.Skip("requires a current desktop project")
	}
	home, _ := os.UserHomeDir()
	cwd, _ := os.Getwd()
	g := gateway{dir: filepath.Join(home, ".codex-mobile")}
	// No panel or device request may populate this cache. Verify that the
	// watcher itself discovers the existing official server on agent startup.
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	go g.watchDesktop(ctx)
	var ov Overview
	for !ov.desktop || ov.account == "" {
		select {
		case <-ctx.Done():
			t.Fatal("background discovery did not find a signed-in desktop")
		case <-time.After(100 * time.Millisecond):
			g.counter.Lock()
			ov = g.cached
			g.counter.Unlock()
		}
	}
	t.Logf("background discovery verified App Server PID %d", ov.pid)
	for _, chat := range ov.Chats {
		if chat.ID != os.Getenv("CODEX_THREAD_ID") {
			continue
		}
		for _, p := range ov.Projects {
			if p.ID == chat.Project && p.Name == filepath.Base(filepath.Dir(filepath.Dir(filepath.Dir(cwd)))) {
				return
			}
		}
	}
	t.Fatal("current thread is not attached to the expected project")
}
