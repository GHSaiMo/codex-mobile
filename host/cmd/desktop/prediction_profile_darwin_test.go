package main

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"syscall"
	"testing"
	"time"

	"codex-mobile/host/internal/maclaunch"
)

// Use the same adapter and private subscription as the production gateway.
// A separate disposable desktop profile and a user-supplied reference are
// required. There is no alternate path for extracting an unapproved response.
func TestMain(m *testing.M) {
	if len(os.Args) == 3 && os.Args[1] == "--cm-transport" || os.Getenv("CM_PREDICTION_FIXTURE") == "1" && filepath.Base(os.Args[0]) == "cm-desktop" && os.Getenv("CM_REAL_CODEX") == maclaunch.CLI {
		os.Unsetenv("CM_PREDICTION_FIXTURE")
		if run() != nil {
			os.Exit(1)
		}
		os.Exit(0)
	}
	os.Exit(m.Run())
}

// Electron's disposable artifact cache can contain read-only directories.
// Do not follow links or modify any files in that cache.
func removeProbeProfile(root string) error {
	if err := os.RemoveAll(root); err == nil {
		return nil
	}
	if err := filepath.WalkDir(root, func(path string, d os.DirEntry, err error) error {
		if err == nil && d.IsDir() {
			return os.Chmod(path, 0700)
		}
		return err
	}); err != nil {
		return err
	}
	return os.RemoveAll(root)
}

func TestRemoveProbeProfile(t *testing.T) {
	base := t.TempDir()
	root, outside := filepath.Join(base, "profile"), filepath.Join(base, "outside")
	if os.Mkdir(root, 0700) != nil || os.Mkdir(outside, 0500) != nil || os.Symlink(outside, filepath.Join(root, "link")) != nil || os.Chmod(root, 0500) != nil {
		t.Fatal("fixture setup failed")
	}
	if err := removeProbeProfile(root); err != nil {
		t.Fatal(err)
	}
	if f, err := os.Stat(outside); err != nil || f.Mode().Perm() != 0500 {
		t.Fatal("changed a directory outside the profile")
	}
}

// Run the compiled test directly, not via 'go test' (stdin is required).
// First line: one JSON object with the IDs of a dedicated, completed test
// turn. Second line: the independently observed desktop text as a JSON
// string. Neither the observed candidate nor its IDs are printed.
func TestPredictionProfile(t *testing.T) {
	if os.Getenv("CM_TEST_PREDICTION_GUI") != "yes" {
		t.Skip("requires an isolated signed-in desktop test")
	}
	input := bufio.NewScanner(io.LimitReader(os.Stdin, 32<<10))
	var target struct{ Thread, Turn string }
	id := regexp.MustCompile("^" + decisionUUID + "$")
	if !input.Scan() || json.Unmarshal(input.Bytes(), &target) != nil || !id.MatchString(target.Thread) || !id.MatchString(target.Turn) {
		t.Fatal("expected disposable thread and turn IDs on stdin")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal("home unavailable")
	}
	ctx, stop := signal.NotifyContext(t.Context(), os.Interrupt, syscall.SIGHUP, syscall.SIGTERM)
	defer stop()
	root, err := os.MkdirTemp("/private/tmp", "mx-check-")
	if err != nil {
		t.Fatal("temporary directory unavailable")
	}
	defer func() {
		for range 6 {
			if removeProbeProfile(root) == nil {
				return
			}
			time.Sleep(time.Second)
		}
		t.Error("temporary profile cleanup failed")
	}()
	runDir := filepath.Join(root, "run")
	profile := filepath.Join(root, "profile")
	for _, p := range []string{runDir, profile} {
		if os.Mkdir(p, 0700) != nil {
			t.Fatal("cannot create fixture")
		}
	}
	self, err := os.Executable()
	adapter := filepath.Join(root, "cm-desktop")
	if err != nil || os.Symlink(self, adapter) != nil {
		t.Fatal("test adapter unavailable")
	}
	cmd := exec.Command(maclaunch.GUI, "--user-data-dir="+profile, "--no-first-run", "codex://threads/"+target.Thread)
	cmd.Dir = root
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	for _, key := range []string{"HOME", "USER", "LOGNAME", "PATH", "TMPDIR", "LANG", "__CF_USER_TEXT_ENCODING"} {
		if v, ok := os.LookupEnv(key); ok {
			cmd.Env = append(cmd.Env, key+"="+v)
		}
	}
	cmd.Env = append(cmd.Env, "CODEX_HOME="+filepath.Join(home, ".codex"), "CODEX_ELECTRON_USER_DATA_PATH="+profile,
		"CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "CODEX_CLI_PATH="+adapter,
		"CM_REAL_CODEX="+maclaunch.CLI, "CM_RUNTIME_DIR="+runDir, "CM_PREDICTION_FIXTURE=1")

	if cmd.Start() != nil {
		t.Fatal("could not start test profile")
	}

	done := make(chan struct{})
	go func() { cmd.Wait(); close(done) }()
	defer func() {
		cmd.Process.Signal(syscall.SIGTERM)
		select {
		case <-done:
		case <-time.After(8 * time.Second):
			cmd.Process.Kill()
			<-done
		}
		// The translator removes its own socket after its server exits.
		for range 80 {
			sockets, _ := filepath.Glob(filepath.Join(runDir, "run-*", "rpc.sock"))
			if len(sockets) == 0 {
				return
			}
			time.Sleep(100 * time.Millisecond)
		}
		t.Error("test backend did not release its socket")
	}()
	deadline := time.Now().Add(40 * time.Second)
	var conn net.Conn
	for conn == nil {
		if ctx.Err() != nil || time.Now().After(deadline) {
			t.Fatal("test desktop did not connect through the adapter")
		}
		select {
		case <-done:
			t.Fatal("test desktop quit")
		case <-time.After(150 * time.Millisecond):
		}
		sockets, _ := filepath.Glob(filepath.Join(runDir, "run-*", "pred.sock"))
		if len(sockets) > 1 {
			t.Fatal("ambiguous desktop instance")
		}
		if len(sockets) == 1 {
			conn, err = net.DialTimeout("unix", sockets[0], time.Second)
			if err != nil {
				t.Fatal("test observation unavailable")
			}
		}
	}
	defer conn.Close()
	if json.NewEncoder(conn).Encode(map[string]string{"threadId": target.Thread}) != nil {
		t.Fatal("cannot subscribe")
	}
	events := make(chan prediction)
	go func() {
		defer close(events)
		lines := bufio.NewScanner(conn)
		for lines.Scan() {
			var event prediction
			if json.Unmarshal(lines.Bytes(), &event) != nil {
				return
			}
			select {
			case events <- event:
			case <-ctx.Done():
				return
			}
		}
	}()
	var approved prediction
	select {
	case <-ctx.Done():
		t.Fatal("observation stopped")
	case <-done:
		t.Fatal("test desktop quit")
	case <-time.After(90 * time.Second):
		t.Fatal("no confirmed decision for this turn")
	case approved = <-events:
		if approved.Thread != target.Thread || approved.Turn != target.Turn || approved.Text == "" {
			t.Fatal("not eligible for comparison")
		}
	}
	t.Log("allowed, waiting for independently observed composer text on stdin")
	ref := make(chan string, 1)
	go func() {
		var s string
		if input.Scan() && json.Unmarshal(input.Bytes(), &s) == nil {
			ref <- s
		} else {
			ref <- ""
		}
	}()
	select {
	case <-ctx.Done():
		t.Fatal("observation stopped")
	case <-done:
		t.Fatal("test desktop quit")
	case <-events:
		t.Fatal("suggestion no longer available")
	case <-time.After(2 * time.Minute):
		t.Fatal("no independent display evidence")
	case s := <-ref:
		if s == "" || s != approved.Text {
			t.Fatal("display match not established")
		}
		select {
		case <-events:
			t.Fatal("display match invalidated")
		case <-ctx.Done():
			t.Fatal("observation stopped")
		case <-done:
			t.Fatal("test desktop quit")
		case <-time.After(550 * time.Millisecond):
			t.Log("exact desktop match")
		}
	}
}
