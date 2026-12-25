package main

import (
	"archive/zip"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestDocumentFollowsConversationAccess(t *testing.T) {
	// Simulate old paired devices. The retired Documents field should neither
	// block an existing conversation grant nor grant access to a different one.
	for _, tc := range []struct {
		scope, account           string
		old, allowed, advertised bool
	}{
		{"", "", true, false, false},
		{"one", "", true, false, false},
		{"one", "owner", false, true, true},
		{"one", "owner", true, true, true},
		{"two", "owner", true, false, true},
		{"*", "owner", false, true, true},
		{"*", "other", true, false, false},
	} {
		raw, err := json.Marshal(wire{"Scope": tc.scope, "Account": tc.account, "Documents": tc.old})
		if err != nil {
			t.Fatal(err)
		}
		var a access
		if err := json.Unmarshal(raw, &a); err != nil {
			t.Fatal(err)
		}
		token := random(32)
		g := gateway{
			updated: time.Now(), cached: Overview{account: "owner", desktop: true},
			last:  map[string]lastSync{},
			peers: []device{{ID: "phone", Digest: digest([]byte(token)), Access: a}},
		}
		req := httptest.NewRequest("GET", "https://gateway/v1/state", nil)
		req.RemoteAddr = "127.0.0.1:10002"
		req.Header.Set("Authorization", "Bearer "+token)
		rec := httptest.NewRecorder()
		g.mobile(rec, req)
		var state Overview
		if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &state) != nil || state.Documents != tc.advertised || state.Files || state.Workspace {
			t.Fatalf("unexpected capabilities for %+v (status %d)", tc, rec.Code)
		}
		if got := a.permitsWorkspace("one", "document") && a.Account == "owner"; got != tc.allowed {
			t.Fatalf("unexpected document scope for %+v", tc)
		}
		for _, kind := range []string{"files", "code", "resolve", "preview", "unknown", ""} {
			if a.permitsWorkspace("one", kind) {
				t.Fatalf("granted %q for %+v", kind, tc)
			}
		}
		if !tc.allowed {
			w := httptest.NewRecorder()
			g.conversations(w, httptest.NewRequest("GET", "/v1/workspace?thread=one&kind=document&q=deck.pdf&turn=t&item=i", nil), "phone")
			if w.Code != 403 {
				t.Fatalf("wrong scope or account %+v returned %d", tc, w.Code)
			}
		}
	}
}

func TestLinkedTextDocuments(t *testing.T) {
	dir := t.TempDir()
	cmd := exec.Command("git", "init", "-q", dir)
	cmd.Env = []string{"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=" + os.DevNull, "PATH=" + os.Getenv("PATH")}
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, text string
		allowed    bool
	}{
		{"行程.MD", "# 周末\r\n", true}, {"ready.txt", "ok", true}, {"a.csv", "id,label\n1,hello", true},
		{"a.tsv", "a\tb", true}, {"notes.rst", "notes", true}, {"report.html", "<body>report</body>", true},
		{"bad.md", "bad\x00", false}, {"override.txt", "a\u202e", false}, {"oversize.md", strings.Repeat("hello\n", 24000), false},
		{"verylong.md", strings.Repeat("a", 8193), false}, {"many.md", strings.Repeat("\n", 3001), false},
		{"source.swift", "import Foundation", false}, {"config.json", "{}", false}, {"credentials.md", "private", false},
	} {
		if err := os.WriteFile(filepath.Join(dir, tc.name), []byte(tc.text), 0600); err != nil {
			t.Fatal(err)
		}
		file, err := loadDocument(t.Context(), dir, tc.name)
		if tc.allowed {
			if err != nil || file.Name != tc.name || string(file.Data) != tc.text {
				t.Error(tc.name, err)
			}
		} else if err == nil || file.Data != nil {
			t.Error("should reject", tc.name)
		}
	}
}

func TestAssistantLinks(t *testing.T) {
	for _, tc := range []struct {
		text, ref string
		ok        bool
	}{
		{"[计划](/project/周末%20计划.pdf)", "/project/周末 计划.pdf", true},
		{"![plot](./report.png)", "report.png", true},
		{"[open](<file:///local/one two.xlsx>)", "/local/one two.xlsx", true},
		{"[plot](https://example.org/report.png)", "/report.png", false},
		{"[plot](//example.org/report.png)", "/report.png", false},
		{"report.png", "report.png", false},
		{"[计划](report(1).pdf)·[版本](v2.pdf)", "report(1).pdf", true},
		{"[计划](report(1).pdf)·[版本](v2.pdf)", "v2.pdf", true},
		{"[report.png](different.png)", "report.png", false},
		{"[plot](src/../report.png)", "report.png", false},
	} {
		if linkedDocument(tc.text, tc.ref) != tc.ok {
			t.Errorf("link match: %s", tc.text)
		}
	}
}
func TestDocumentData(t *testing.T) {
	dir := t.TempDir()
	git := exec.Command("git", "init", "-q", dir)
	git.Env = []string{"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=" + os.DevNull, "PATH=" + os.Getenv("PATH")}
	if err := git.Run(); err != nil {
		t.Fatal(err)
	}
	pdf := []byte("%PDF-1.7\nfixture\n%%EOF\n")
	for name, data := range map[string][]byte{".gitignore": []byte("ignored.pdf\n"), "report.pdf": pdf, "saved.pdf": pdf, ".hidden.pdf": pdf, "ignored.pdf": pdf, "secrets.pdf": pdf, "renamed.jpg": pdf, "wrong.pdf": []byte("bad")} {
		if err := os.WriteFile(filepath.Join(dir, name), data, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Symlink("report.pdf", filepath.Join(dir, "symlink.pdf")); err != nil {
		t.Fatal(err)
	}
	if err := os.Link(filepath.Join(dir, "saved.pdf"), filepath.Join(dir, "hard.pdf")); err != nil {
		t.Fatal(err)
	}
	for _, name := range []string{"../report.pdf", ".hidden.pdf", "ignored.pdf", "secrets.pdf", "renamed.jpg", "wrong.pdf", "symlink.pdf", "saved.pdf", "hard.pdf", "/other/report.pdf"} {
		if _, err := loadDocument(t.Context(), dir, name); err == nil {
			t.Error("unsafe document", name)
		}
	}
	for _, name := range []string{"report.pdf", filepath.Join(dir, "report.pdf")} {
		f, err := loadDocument(t.Context(), dir, name)
		if err != nil || f.Name != "report.pdf" || !bytes.Equal(f.Data, pdf) {
			t.Fatal("document", err)
		}
	}
	var buf bytes.Buffer
	w := zip.NewWriter(&buf)
	for _, path := range []string{"[Content_Types].xml", "word/document.xml"} {
		if _, err := w.Create(path); err != nil {
			t.Fatal(err)
		}
	}
	if err := w.Close(); err != nil {
		t.Fatal(err)
	}
	if !documentFormat("sample.docx", buf.Bytes()) || documentFormat("other.xlsx", buf.Bytes()) || documentFormat("renamed.docx", pdf) {
		t.Fatal("wrong Office format")
	}
}

func TestReadDocumentRequiresMatchingReply(t *testing.T) {
	dir := t.TempDir()
	cmd := exec.Command("git", "init", "-q", dir)
	cmd.Env = []string{"GIT_CONFIG_NOSYSTEM=1", "GIT_CONFIG_GLOBAL=" + os.DevNull, "PATH=" + os.Getenv("PATH")}
	if err := cmd.Run(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "plan.pdf"), []byte("%PDF-1.4\n%%EOF"), 0600); err != nil {
		t.Fatal(err)
	}
	answers := []struct{ turn, item, kind, text string }{
		{"other", "item", "agentMessage", "[file](plan.pdf)"},
		{"turn", "wrong", "agentMessage", "[file](plan.pdf)"},
		{"turn", "item", "userMessage", "[file](plan.pdf)"},
		{"turn", "item", "agentMessage", "[file](other.pdf)"},
		{"turn", "item", "agentMessage", "[file](plan.pdf)"},
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for _, a := range answers {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID, TurnID string
					ItemIDs          []string
					DeferImages      bool
				}
			}
			if ws.ReadJSON(&req) != nil || req.Method != "thread/items/read" || req.Params.ThreadID != "thread" || req.Params.TurnID != "turn" || len(req.Params.ItemIDs) != 1 || req.Params.ItemIDs[0] != "item" || !req.Params.DeferImages {
				t.Error("wrong document source")
				return
			}
			item := wire{"turnId": a.turn, "item": wire{"type": a.kind, "id": a.item, "text": a.text}}
			if err := ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{item}}}); err != nil {
				t.Error(err)
				return
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	for idx := range answers {
		f, err := c.readDocument(t.Context(), "thread", dir, url.Values{"item": {"item"}, "turn": {"turn"}, "q": {"plan.pdf"}})
		if idx < len(answers)-1 {
			if err != errDenied || len(f.Data) != 0 {
				t.Fatalf("wrong reply %d, err %v", idx, err)
			}
		} else if err != nil || f.Name != "plan.pdf" {
			t.Fatal(err)
		}
	}
}

func TestReadDocumentStandaloneVerifiedImage(t *testing.T) {
	dir := t.TempDir()
	var imgBuf bytes.Buffer
	if err := jpeg.Encode(&imgBuf, image.NewRGBA(image.Rect(0, 0, 1600, 900)), &jpeg.Options{Quality: 90}); err != nil {
		t.Fatal(err)
	}
	spaced := filepath.Join(dir, "my render 10.jpg")
	if err := os.WriteFile(spaced, imgBuf.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	pdfPath := filepath.Join(dir, "plan.pdf")
	if err := os.WriteFile(pdfPath, []byte("%PDF-1.7\n%%EOF\n"), 0600); err != nil {
		t.Fatal(err)
	}
	readmePath := filepath.Join(dir, "README.md")
	if err := os.WriteFile(readmePath, []byte("# Standalone Docs\nhello\n"), 0600); err != nil {
		t.Fatal(err)
	}
	secretPath := filepath.Join(dir, "credentials.md")
	if err := os.WriteFile(secretPath, []byte("secret"), 0600); err != nil {
		t.Fatal(err)
	}
	sourcePath := filepath.Join(dir, "main.swift")
	if err := os.WriteFile(sourcePath, []byte("print(1)\n"), 0600); err != nil {
		t.Fatal(err)
	}
	replyText := "![测试渲染图](" + filepath.ToSlash(spaced) + ")\n[计划](" + filepath.ToSlash(pdfPath) + ")\n[README.md](README.md)\n[s](" + filepath.ToSlash(secretPath) + ")\n[code](" + filepath.ToSlash(sourcePath) + ")"
	if !linkedDocument(replyText, filepath.ToSlash(spaced)) {
		t.Fatalf("expected spaced image link to match")
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					Path string
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/items/read":
				item := wire{"turnId": "turn", "item": wire{"type": "agentMessage", "id": "item", "text": replyText}}
				if ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{item}}}) != nil {
					return
				}
			case "thread/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": "thread", "cwd": dir}}})
			case "fs/getMetadata":
				st, err := os.Lstat(req.Params.Path)
				if err != nil {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "not found"}})
					continue
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"isFile": st.Mode().IsRegular(), "isDirectory": st.IsDir(),
					"isSymlink": st.Mode()&os.ModeSymlink != 0, "sizeBytes": st.Size(),
					"createdAtMs": 1, "modifiedAtMs": 1,
				}})
			case "fs/readFile":
				raw, err := os.ReadFile(req.Params.Path)
				if err != nil {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "read error"}})
					continue
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"dataBase64": base64.StdEncoding.EncodeToString(raw)}})
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}

	// 1. Standalone thread (dir=="") can read verified image link at preview size
	f, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {filepath.ToSlash(spaced)}, "size": {"preview"}})
	if err != nil || f.Name != "my render 10.jpg" {
		t.Fatalf("standalone verified image failed: %v", err)
	}
	cfg, _, err := image.DecodeConfig(bytes.NewReader(f.Data))
	if err != nil || cfg.Width != 1280 || cfg.Height != 720 {
		t.Fatalf("unexpected preview size: %+v err=%v", cfg, err)
	}
	// 2. Standalone thread can read verified PDF and relative README.md via App Server fs/readFile
	if doc, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {filepath.ToSlash(pdfPath)}}); err != nil || doc.Name != "plan.pdf" {
		t.Fatalf("standalone verified PDF failed: %v (%+v)", err, doc)
	}
	if doc, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {"README.md"}}); err != nil || doc.Name != "README.md" || string(doc.Data) != "# Standalone Docs\nhello\n" {
		t.Fatalf("standalone verified README.md failed: %v (%q)", err, string(doc.Data))
	}
	// 3. Sensitive document names, non-document source files, and unlinked files are still rejected
	for _, blocked := range []string{
		filepath.ToSlash(secretPath),
		filepath.ToSlash(sourcePath),
		filepath.ToSlash(filepath.Join(dir, "other.jpg")),
	} {
		if _, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {blocked}}); err != errDenied {
			t.Fatalf("expected errDenied for %s, got %v", blocked, err)
		}
	}
}
