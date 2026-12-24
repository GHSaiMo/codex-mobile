package main

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestWorkspaceReadGrants(t *testing.T) {
	for _, scope := range []string{"one", "*"} {
		for _, a := range []access{{}, {Changes: true, Files: true}, {Workspace: true}, {Review: true, PatchApproval: true, Changes: true}} {
			a.Scope = scope
			a.Account = "acct"
			g := gateway{peers: []device{{ID: "phone", Access: a}}}
			for _, kind := range []string{"files", "code", "preview", "resolve"} {
				w := httptest.NewRecorder()
				g.conversations(w, httptest.NewRequest("GET", "/v1/workspace?thread=one&kind="+kind, nil), "phone")
				if w.Code != 403 {
					t.Fatal(a, kind, w.Code)
				}
			}
		}
	}
}

func TestWorkspaceQuery(t *testing.T) {
	for _, raw := range []string{"kind=code&q=+", "kind=code&q=%5B&regex=1", "kind=unknown", "kind=preview&entry=../file", "kind=files&regex=1", "kind=code&q=a%0Ab", "kind=files&q=" + strings.Repeat("a", 129)} {
		q, _ := url.ParseQuery(raw)
		if _, err := workspacePattern(q); !errors.Is(err, errInput) {
			t.Fatal(raw, err)
		}
	}
	prefix := strings.Repeat("汉", 500)
	if text := lineExcerpt(prefix+"match"+prefix, len(prefix)); !strings.Contains(text, "match") || !strings.HasPrefix(text, "…") || !strings.HasSuffix(text, "…") {
		t.Fatal(text)
	}
}

func TestWorkspaceSources(t *testing.T) {
	dir := t.TempDir()
	run := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		cmd.Env = []string{"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=" + os.DevNull, "PATH=" + os.Getenv("PATH")}
		if err := cmd.Run(); err != nil {
			t.Fatal(err)
		}
	}
	write := func(name, text string) {
		t.Helper()
		full := filepath.Join(dir, name)
		if err := os.MkdirAll(filepath.Dir(full), 0700); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(full, []byte(text), 0600); err != nil {
			t.Fatal(err)
		}
	}
	run("init", "-q")
	write(".gitignore", "ignored.go\n")
	const original = "内容\r\nTest[A]\r\n"
	write("src/main.go", original)
	run("add", "src/main.go")
	if safeRelative("private-docs/notes.md") || safeRelative("doc/PRIVATE_DOCS/test.txt") {
		t.Fatal("private documents exposed in path picker")
	}
	write("文档.md", "TEST(A)")
	for _, name := range []string{"ignored.go", "secrets.txt", "auth.json", "private-docs/notes.md", ".hidden/code.go", "node_modules/mod.js", "dist/demo.js", "unknown.xyz", "original.go", "local.env"} {
		write(name, "Test[A]")
	}
	if err := os.Link(filepath.Join(dir, "original.go"), filepath.Join(dir, "hard.go")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("src/main.go", filepath.Join(dir, "link.go")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("src", filepath.Join(dir, "alias")); err != nil {
		t.Fatal(err)
	}
	write("binary.txt", "Test[A]\x00")
	write("control.md", "Test[A]\u202e")
	write("long.go", strings.Repeat("x", 8193))
	write("large.go", strings.Repeat("xxxxx\n", 24000))
	write("many.md", strings.Repeat("\n", 3001))
	for _, ref := range []string{"文档.md", filepath.Join(dir, "文档.md"), "main.go", "/outside/src/main.go", "ignored.go", "link.go", "hard.go", "private-docs/notes.md", "control.md", "binary.txt", "../文档.md"} {
		page, err := scanWorkspace(t.Context(), "one", dir, url.Values{"kind": {"resolve"}, "q": {ref}})
		if err != nil {
			t.Fatalf("resolve %q: %v", ref, err)
		}
		hits := page.(workspaceResult).Items
		if ref == "文档.md" || ref == filepath.Join(dir, "文档.md") {
			if len(hits) != 1 || hits[0].Path != "文档.md" || len(hits[0].ID) != 128 {
				t.Fatal("document match", hits)
			}
		} else if len(hits) != 0 {
			t.Fatal("unexpected match", ref)
		}
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	for _, p := range []string{"alias/main.go", "../file", "/etc/hosts", "src/../src/main.go", "hard.go", "link.go"} {
		if _, ok := sourceText(root, p); ok {
			t.Fatal("read", p)
		}
	}
	search := func(kind, q string, regex, sensitive bool) workspaceResult {
		t.Helper()
		args := url.Values{"kind": {kind}, "q": {q}}
		if regex {
			args.Set("regex", "1")
		}
		if sensitive {
			args.Set("case", "1")
		}
		v, e := scanWorkspace(t.Context(), "one", dir, args)
		if e != nil {
			t.Fatal(e)
		}
		return v.(workspaceResult)
	}
	files := search("files", "", false, false)
	if files.Partial || len(files.Items) != 2 {
		t.Fatal(files)
	}
	hits := search("code", "test[a]", false, false)
	if len(hits.Items) != 1 || hits.Items[0].Path != "src/main.go" || hits.Items[0].Line != 2 || hits.Items[0].Text != "Test[A]" {
		t.Fatal(hits)
	}
	if len(search("code", "test[a]", false, true).Items) != 0 || len(search("code", "test.*", true, false).Items) != 2 {
		t.Fatal("search flags")
	}
	args := url.Values{"kind": {"preview"}, "entry": {hits.Items[0].ID}}
	v, err := scanWorkspace(t.Context(), "one", dir, args)
	if err != nil || v.(fileView).Content != original {
		t.Fatal(v, err)
	}
	if _, err = scanWorkspace(t.Context(), "other", dir, args); err != errChanged {
		t.Fatal("other thread", err)
	}
	write("src/main.go", "changed")
	if _, err = scanWorkspace(t.Context(), "one", dir, args); err != errChanged {
		t.Fatal("stale", err)
	}
	write("src/main.go", strings.Repeat("match\n", 110))
	if h := search("code", "match", false, false); len(h.Items) != 100 || !h.Partial {
		t.Fatal("unbounded", h.Partial, len(h.Items))
	}
}

func TestWorkspaceMovedDuringScan(t *testing.T) {
	dir := t.TempDir()
	run := exec.Command("git", "init", "-q", dir)
	run.Env = []string{"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=" + os.DevNull, "PATH=" + os.Getenv("PATH")}
	if err := run.Run(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "prior.go"), []byte("old"), 0600); err != nil {
		t.Fatal(err)
	}
	moved := t.TempDir()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, e := up.Upgrade(w, r, nil)
		if e != nil {
			t.Error(e)
			return
		}
		defer ws.Close()
		for _, path := range []string{dir, moved} {
			for _, method := range []string{"thread/read", "project/list"} {
				var req struct {
					ID     int
					Method string
				}
				if ws.ReadJSON(&req) != nil || req.Method != method {
					t.Error("unexpected root check", req)
					return
				}
				reply := wire{"thread": wire{"id": "one", "cwd": path, "projectId": "project"}}
				if method == "project/list" {
					reply = wire{"data": []projectRecord{fileProject("project", path)}}
				}
				if err := ws.WriteJSON(wire{"id": req.ID, "result": reply}); err != nil {
					t.Error(err)
					return
				}
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	g := gateway{}
	out, err := g.workspaceRead(t.Context(), &rpc{ws: ws}, "one", url.Values{"kind": {"files"}})
	if !errors.Is(err, errDenied) || out != nil {
		t.Fatal("stale workspace", out, err)
	}
}
