package main

import (
	"context"
	"fmt"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
	"time"

	"codex-mobile/host/internal/winlaunch"
)

func TestVerifyWindowsPeerFallback(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "ipc")
	if err := winlaunch.CreatePrivate(dir, false); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(dir, "rpc.sock")
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatal(err)
	}
	defer ln.Close()

	validImage := func(pid int) (string, error) { return `C:\Program Files\WindowsApps\OpenAI.Codex_1.0.0.0_x64__2p2nqsd0c76g0\app\resources\codex.exe`, nil }
	isBackend := func(string) bool { return true }
	notBackend := func(string) bool { return false }

	// Normal Windows 10/11 path: matching kernel PID passes.
	if err := verifyWindowsPeer(4242, sock, nil, func(net.Conn) (int, error) { return 4242, nil }, validImage, isBackend); err != nil {
		t.Fatalf("matching peer PID failed: %v", err)
	}
	// Mismatched kernel PID must fail closed.
	if err := verifyWindowsPeer(4242, sock, nil, func(net.Conn) (int, error) { return 9999, nil }, validImage, isBackend); err == nil {
		t.Fatal("mismatched peer PID was accepted")
	}
	// Non-WSAEOPNOTSUPP error must fail closed.
	if err := verifyWindowsPeer(4242, sock, nil, func(net.Conn) (int, error) { return 0, os.ErrPermission }, validImage, isBackend); err == nil {
		t.Fatal("generic peer PID error was accepted")
	}
	// Explicit ErrPeerPIDUnsupported falls back safely when socket dir is private and backend image matches.
	if err := verifyWindowsPeer(4242, sock, nil, func(net.Conn) (int, error) { return 0, winlaunch.ErrPeerPIDUnsupported }, validImage, isBackend); err != nil {
		t.Fatalf("WSAEOPNOTSUPP fallback on private socket failed: %v", err)
	}
	// Fallback must still reject non-backend images, invalid PIDs, and missing/non-private socket paths.
	if err := verifyWindowsPeer(4242, sock, nil, func(net.Conn) (int, error) { return 0, winlaunch.ErrPeerPIDUnsupported }, validImage, notBackend); err == nil {
		t.Fatal("fallback accepted non-backend image")
	}
	if err := verifyWindowsPeer(4242, "", nil, func(net.Conn) (int, error) { return 0, winlaunch.ErrPeerPIDUnsupported }, validImage, isBackend); err == nil {
		t.Fatal("fallback accepted empty socket path")
	}
	if err := verifyWindowsPeer(1, sock, nil, func(net.Conn) (int, error) { return 0, winlaunch.ErrPeerPIDUnsupported }, validImage, isBackend); err == nil {
		t.Fatal("fallback accepted invalid PID")
	}
}

func TestVerifyWindowsDesktopPeerResilienceAndBoundaries(t *testing.T) {
	expectedAdapter := `C:\Users\MiUser\.codex-mobile\bin\cm-desktop.exe`
	desktopImg := `C:\Program Files\WindowsApps\OpenAI.Codex_1.0.0.0_x64__2p2nqsd0c76g0\app\ChatGPT.exe`
	isDesktop := func(p string) bool { return p == desktopImg }
	validImages := func(pid int) (string, error) {
		switch pid {
		case 200:
			return `\\?\C:\Users\MiUser\.codex-mobile\bin\cm-desktop.exe`, nil
		case 100:
			return desktopImg, nil
		default:
			return "", os.ErrPermission
		}
	}

	// Normal chain (including \\?\ extended path prefix) passes.
	ok, err := verifyWindowsDesktopPeer(300, expectedAdapter, func() (map[int]int, error) {
		return map[int]int{300: 200, 200: 100}, nil
	}, validImages, isDesktop)
	if !ok || err != nil {
		t.Fatalf("expected verified desktop peer, got ok=%v err=%v", ok, err)
	}

	// Transient Toolhelp32 snapshot error on first call succeeds on retry.
	attempts := 0
	ok, err = verifyWindowsDesktopPeer(300, expectedAdapter, func() (map[int]int, error) {
		attempts++
		if attempts == 1 {
			return nil, fmt.Errorf("transient snapshot error")
		}
		return map[int]int{300: 200, 200: 100}, nil
	}, validImages, isDesktop)
	if !ok || err != nil || attempts != 2 {
		t.Fatalf("expected retry recovery, got ok=%v err=%v attempts=%d", ok, err, attempts)
	}

	// Persistent snapshot error surfaces non-nil error so overview classifies probe_failed (not unverified_desktop).
	ok, err = verifyWindowsDesktopPeer(300, expectedAdapter, func() (map[int]int, error) {
		return nil, fmt.Errorf("snapshot busy")
	}, validImages, isDesktop)
	if ok || err == nil {
		t.Fatalf("expected transient probe error, got ok=%v err=%v", ok, err)
	}

	// Non-adapter parent (headless codex.exe) is cleanly rejected with nil error (hard non-desktop).
	ok, err = verifyWindowsDesktopPeer(300, expectedAdapter, func() (map[int]int, error) {
		return map[int]int{300: 555, 555: 100}, nil
	}, func(pid int) (string, error) {
		if pid == 555 {
			return `C:\Windows\System32\cmd.exe`, nil
		}
		return desktopImg, nil
	}, isDesktop)
	if ok || err != nil {
		t.Fatalf("headless parent must be rejected with nil error, got ok=%v err=%v", ok, err)
	}
}

func TestWindowsDocumentPaths(t *testing.T) {
	const root = `D:\My Docs`
	const ref = "D:/My Docs/图.png"
	for _, text := range []string{
		"[图](file:///D:/My%20Docs/图.png)",
		"[图](<D:/My Docs/图.png>)",
		`[图](<D:\My Docs\图.png>)`,
	} {
		if !linkedDocument(text, ref) || !matchesReference(ref, root, "图.png") {
			t.Errorf("unable to match %s", text)
		}
	}
	for _, path := range []string{"D:note.md", "//host/share/a.md", "C:/dir/../a.md", "D:/My Docs/图.png:other"} {
		if validReference(path) {
			t.Errorf("accepted invalid reference %q", path)
		}
	}
	if matchesReference(ref, `C:\My Docs`, "图.png") || hostContains(root, `D:\My Docs Extra`) {
		t.Fatal("crossed a project root")
	}
}

// Use the installed App Server but keep all turns in a disposable CODEX_HOME.
// Hold the local response open until the other client interrupts the turn.
func serveWindowsFixture(t *testing.T, home string) {
	t.Helper()
	stop := make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost || r.URL.Path != "/v1/responses" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		emit := func(kind, fields string) {
			fmt.Fprintf(w, "event: %s\ndata: {\"type\":%q,%s}\n\n", kind, kind, fields)
		}
		emit("response.created", `"response":{"id":"resp_local","status":"in_progress"}`)
		emit("response.output_item.added", `"output_index":0,"item":{"id":"local","type":"message","role":"assistant","content":[]}`)
		emit("response.content_part.added", `"output_index":0,"content_index":0,"item_id":"local","part":{"type":"output_text","text":"","annotations":[]}`)
		emit("response.output_text.delta", `"output_index":0,"content_index":0,"item_id":"local","delta":"WIN_OK"`)
		w.(http.Flusher).Flush()
		select {
		case <-stop:
		case <-r.Context().Done():
		}
	}))
	t.Cleanup(func() { close(stop); server.Close() })
	config := fmt.Sprintf(`model = "gpt-5.5"
model_provider = "modex_test"
check_for_update_on_startup = false
[analytics]
enabled = false
[model_providers.modex_test]
name = "Local test"
base_url = "%s/v1"
wire_api = "responses"
request_max_retries = 0
stream_max_retries = 0
`, server.URL)
	if err := os.WriteFile(filepath.Join(home, "config.toml"), []byte(config), 0600); err != nil {
		t.Fatal(err)
	}
}

func TestInstalledWindowsBackend(t *testing.T) {
	if os.Getenv("MODEX_WINDOWS_INTEGRATION") != "1" {
		t.Skip("requires OpenAI.Codex")
	}
	gui, e := winlaunch.Find()
	if e != nil {
		t.Fatal(e)
	}
	home, e := os.MkdirTemp("", "md-")
	if e != nil {
		t.Fatal(e)
	}
	defer os.RemoveAll(home)
	serveWindowsFixture(t, home)
	dir := filepath.Join(home, "gw")
	if err := prepareGateway(dir); err != nil {
		t.Fatal(err)
	}
	run := filepath.Join(dir, "run", "run-test")
	if err := winlaunch.CreatePrivate(run, false); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(run, "rpc.sock")
	ctx, cancel := context.WithTimeout(context.Background(), 35*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, winlaunch.CLI(gui), "app-server", "--listen", "unix://"+sock)
	cmd.Dir = home
	cmd.Env = append(os.Environ(), "CODEX_HOME="+home)
	if e = cmd.Start(); e != nil {
		t.Fatal(e)
	}
	defer func() { cmd.Process.Kill(); cmd.Wait() }()
	for i := 0; i < 100; i++ {
		if private(sock, os.ModeSocket) {
			break
		}
		time.Sleep(75 * time.Millisecond)
	}
	if _, e := privateSocket(sock); e != nil {
		t.Fatal(e)
	}
	a, e := dial(sock)
	if e != nil {
		t.Fatal("first", e)
	}
	defer a.ws.Close()
	b, e := dial(sock)
	if e != nil {
		t.Fatal("second", e)
	}
	defer b.ws.Close()
	if a.pid != b.pid || a.pid != cmd.Process.Pid {
		t.Fatal("server changed")
	}
	t.Log("two clients verified the same backend PID")
	var projects struct{ Data []projectRecord }
	if e = a.call("project/list", wire{"limit": 80}, &projects); e != nil {
		t.Fatal("project/list", e)
	}
	if _, e = b.browse("", "", false, projects.Data); e != nil {
		t.Fatal("thread/list", e)
	}
	ov := (&gateway{dir: dir}).overview()
	if !ov.Connected || ov.pid != a.pid || ov.desktop {
		t.Fatal("headless discovery or GUI classification")
	}
	t.Log("project/list, thread/list and headless discovery passed")
	var start struct {
		Thread        struct{ ID string }
		ModelProvider string
	}
	if err := a.call("thread/start", wire{"cwd": home, "sandbox": "read-only", "modelProvider": "modex_test"}, &start); err != nil ||
		start.Thread.ID == "" || start.ModelProvider != "modex_test" {
		t.Fatal("isolated thread/start", err)
	}
	tid := start.Thread.ID
	var started struct{ Turn rawTurn }
	input := []wire{{"type": "text", "text": "Local integration test"}}
	if err := a.call("turn/start", wire{"threadId": tid, "input": input}, &started); err != nil || started.Turn.ID == "" {
		t.Fatal("turn/start", err)
	}
	id := started.Turn.ID
	wait := func(method string) notification {
		t.Helper()
		a.ws.SetReadDeadline(time.Now().Add(12 * time.Second))
		for {
			var n notification
			if err := a.ws.ReadJSON(&n); err != nil {
				t.Fatal(method, err)
			}
			if n.Params.ThreadID != tid {
				continue
			}
			if n.Method == method {
				return n
			}
			if n.Method == "turn/completed" {
				t.Fatal("turn ended early", n.Params.Turn.Status)
			}
		}
	}
	if n := wait("item/agentMessage/delta"); n.Params.TurnID != id || n.Params.Delta != "WIN_OK" {
		t.Fatal("stream identity or text mismatch")
	}
	if _, err := b.resumeSettings(tid); err != nil {
		t.Fatal("second client resume", err)
	}
	var page struct{ Data []rawTurn }
	if err := b.call("thread/turns/list", wire{"threadId": tid, "limit": 1, "itemsView": "full", "sortDirection": "desc"}, &page); err != nil ||
		len(page.Data) != 1 || page.Data[0].ID != id || page.Data[0].Status != "inProgress" {
		t.Fatal("second client did not see the running turn", err)
	}
	var steered struct{ TurnID string }
	if err := b.call("turn/steer", wire{"threadId": tid, "expectedTurnId": id, "input": input}, &steered); err != nil || steered.TurnID != id {
		t.Fatal("turn/steer", err)
	}
	if err := b.call("turn/interrupt", wire{"threadId": tid, "turnId": id}, nil); err != nil {
		t.Fatal("turn/interrupt", err)
	}
	if n := wait("turn/completed"); n.Params.Turn.ID != id || n.Params.Turn.Status != "interrupted" {
		t.Fatal("original client did not observe the interrupt")
	}
	t.Log("streaming, resume, steer and interrupt matched the original thread and turn")
}
