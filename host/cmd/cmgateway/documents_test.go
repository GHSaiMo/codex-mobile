package main

import (
	"archive/zip"
	"bytes"
	"compress/gzip"
	"encoding/base64"
	"encoding/json"
	"image"
	"image/jpeg"
	"io"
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
	// Verify unit-level access.permitsWorkspace semantics and unconditional full-access
	// capability advertisement for any paired device.
	for _, tc := range []struct {
		scope, account string
		allowed        bool
	}{
		{"", "", false},
		{"one", "", false},
		{"one", "owner", true},
		{"two", "owner", false},
		{"*", "owner", true},
		{"*", "other", false},
	} {
		a := access{Scope: tc.scope, Account: tc.account}
		if got := a.permitsWorkspace("one", "document") && a.Account == "owner"; got != tc.allowed {
			t.Fatalf("unexpected document scope for %+v", tc)
		}
		for _, kind := range []string{"files", "code", "resolve", "preview", "unknown", ""} {
			if a.permitsWorkspace("one", kind) {
				t.Fatalf("granted %q for %+v", kind, tc)
			}
		}
	}
	token := random(32)
	g := gateway{
		updated: time.Now(), cached: Overview{account: "owner", desktop: true},
		last:  map[string]lastSync{},
		peers: []device{{ID: "phone", Digest: digest([]byte(token))}},
	}
	req := httptest.NewRequest("GET", "https://gateway/v1/state", nil)
	req.RemoteAddr = "127.0.0.1:10002"
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	g.mobile(rec, req)
	var state Overview
	if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &state) != nil || !state.Documents || !state.Files || !state.Workspace {
		t.Fatalf("expected full document/workspace capabilities for paired device (status %d): %+v", rec.Code, state)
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
		{"gallery.html", "<!doctype html><img src=\"data:image/png;base64," + strings.Repeat("A", 140000) + "\">", true},
		{"bad.html", "<body>bad\x00</body>", false}, {"empty.html", "", false},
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
	// 3. Sensitive document names, non-document source files, and unlinked files are still rejected.
	for _, blocked := range []string{
		filepath.ToSlash(secretPath),
		filepath.ToSlash(sourcePath),
		filepath.ToSlash(filepath.Join(dir, "other.jpg")),
	} {
		if _, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {blocked}}); err != errDenied {
			t.Fatalf("expected errDenied for %s, got %v", blocked, err)
		}
	}
	// 4. Large single-line self-contained HTML (>128 KiB, >8 KiB line) succeeds via App Server RPC.
	bigHTML := filepath.Join(dir, "preview.html")
	bigHTMLPayload := append([]byte("<!doctype html><img src=\"data:image/jpeg;base64,"), bytes.Repeat([]byte("A"), 256*1024)...)
	bigHTMLPayload = append(bigHTMLPayload, []byte("\">")...)
	if err := os.WriteFile(bigHTML, bigHTMLPayload, 0600); err != nil {
		t.Fatal(err)
	}
	replyText += "\n[预览](" + filepath.ToSlash(bigHTML) + ")"
	if doc, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {filepath.ToSlash(bigHTML)}}); err != nil || doc.Name != "preview.html" || !bytes.Equal(doc.Data, bigHTMLPayload) {
		t.Fatalf("expected large self-contained html document to succeed, got err=%v len=%d", err, len(doc.Data))
	}
	// 5. Oversized Markdown (>128 KiB) and NUL-byte HTML still return errChanged (409), never errDenied (403).
	bigMD := filepath.Join(dir, "huge.md")
	if err := os.WriteFile(bigMD, bytes.Repeat([]byte("hello world\n"), 14000), 0600); err != nil {
		t.Fatal(err)
	}
	nulHTML := filepath.Join(dir, "broken.html")
	if err := os.WriteFile(nulHTML, []byte("<html>\x00</html>"), 0600); err != nil {
		t.Fatal(err)
	}
	replyText += "\n[长文档](" + filepath.ToSlash(bigMD) + ")\n[损坏](" + filepath.ToSlash(nulHTML) + ")"
	if _, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {filepath.ToSlash(bigMD)}}); err != errChanged {
		t.Fatalf("expected errChanged for oversized md document, got %v", err)
	}
	if _, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {filepath.ToSlash(nulHTML)}}); err != errChanged {
		t.Fatalf("expected errChanged for NUL-byte html document, got %v", err)
	}
}

func TestRawDocumentOutReq(t *testing.T) {
	payload := append([]byte("<!doctype html><body>"), bytes.Repeat([]byte("hello modex html preview "), 200)...)
	payload = append(payload, []byte("</body>")...)
	doc := documentFile{Name: "阶段总览_XHC1.html", Data: payload}

	// LAN client with Accept-Encoding: gzip receives gzipped raw bytes and escaped filename header.
	reqGzip := httptest.NewRequest("GET", "https://gateway/v1/workspace?kind=document&raw=1", nil)
	reqGzip.Header.Set("Accept-Encoding", "gzip")
	recGzip := httptest.NewRecorder()
	rawDocumentOutReq(recGzip, reqGzip, doc)
	if recGzip.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip Content-Encoding, got %q", recGzip.Header().Get("Content-Encoding"))
	}
	gotName, err := url.PathUnescape(recGzip.Header().Get("X-Modex-Document-Name"))
	if err != nil || gotName != doc.Name {
		t.Fatalf("unexpected X-Modex-Document-Name: %q (%v)", recGzip.Header().Get("X-Modex-Document-Name"), err)
	}
	gr, err := gzip.NewReader(bytes.NewReader(recGzip.Body.Bytes()))
	if err != nil {
		t.Fatal(err)
	}
	inflated, err := io.ReadAll(gr)
	_ = gr.Close()
	if err != nil || !bytes.Equal(inflated, payload) {
		t.Fatalf("gzip roundtrip mismatch: err=%v len=%d", err, len(inflated))
	}

	// Plain client without gzip receives raw bytes directly.
	reqPlain := httptest.NewRequest("GET", "https://gateway/v1/workspace?kind=document&raw=1", nil)
	recPlain := httptest.NewRecorder()
	rawDocumentOutReq(recPlain, reqPlain, doc)
	if recPlain.Header().Get("Content-Encoding") != "" || !bytes.Equal(recPlain.Body.Bytes(), payload) {
		t.Fatalf("plain raw output mismatch: enc=%q len=%d", recPlain.Header().Get("Content-Encoding"), recPlain.Body.Len())
	}
}

func TestReadDocumentViaRPCRejectsIntermediateSymlinkDir(t *testing.T) {
	workDir := canonicalIfPresent(t.TempDir())
	secretDir := canonicalIfPresent(t.TempDir())
	if err := os.WriteFile(filepath.Join(secretDir, "notes.txt"), []byte("top secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(secretDir, "report.pdf"), []byte("%PDF-1.7\n%%EOF\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(secretDir, filepath.Join(workDir, "docs")); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	txtPath := filepath.ToSlash(filepath.Join(workDir, "docs", "notes.txt"))
	pdfPath := filepath.ToSlash(filepath.Join(workDir, "docs", "report.pdf"))
	replyText := "[notes](" + txtPath + ")\n[report](" + pdfPath + ")\n[rel](docs/notes.txt)"

	readFileCalled := false
	c, closeRPC := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params struct{ Path string }
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/items/read":
				item := wire{"turnId": "turn", "item": wire{"type": "agentMessage", "id": "item", "text": replyText}}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{item}}})
			case "thread/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": "thread", "cwd": workDir}}})
			case "fs/getMetadata":
				st, err := os.Lstat(req.Params.Path)
				if err != nil {
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "not found"}})
					continue
				}
				isSym := st.Mode()&os.ModeSymlink != 0
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"isFile":      !isSym && st.Mode().IsRegular(),
					"isDirectory": !isSym && st.IsDir(),
					"isSymlink":   isSym,
					"sizeBytes":   st.Size(),
				}})
			case "fs/readFile":
				readFileCalled = true
				raw, _ := os.ReadFile(req.Params.Path)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"dataBase64": base64.StdEncoding.EncodeToString(raw)}})
			}
		}
	})
	defer closeRPC()

	for _, ref := range []string{txtPath, pdfPath, "docs/notes.txt"} {
		if _, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {ref}}); err != errDenied {
			t.Fatalf("ref %q: expected errDenied for intermediate symlink dir, got %v", ref, err)
		}
	}
	if readFileCalled {
		t.Fatal("fs/readFile must never be called when an ancestor directory is a symlink")
	}
}

func TestReadDocumentInExternalProject(t *testing.T) {
	project := fixturePath("/modex-external/project")
	docPath := filepath.Join(project, "docs", "spec.md")
	pdfPath := filepath.Join(project, "docs", "plan.pdf")
	siblingPath := filepath.Join(project+"-other", "spec.md")
	home, err := os.UserHomeDir()
	if err != nil {
		t.Fatal(err)
	}
	homeDoc := filepath.Join(home, "Documents", "plan.md")
	mdData := []byte("# External Project Spec\n")
	pdfData := []byte("%PDF-1.7\n%%EOF\n")

	for _, tc := range []struct {
		name             string
		ref              string
		wantOK           bool
		wantPath         string
		wantData         []byte
		forbidThreadRead bool
	}{
		{"external absolute markdown", filepath.ToSlash(docPath), true, docPath, mdData, false},
		{"external absolute pdf", filepath.ToSlash(pdfPath), true, pdfPath, pdfData, false},
		{"tilde under home skips thread read", "~/Documents/plan.md", true, homeDoc, mdData, true},
		{"sibling external rejected", filepath.ToSlash(siblingPath), false, "", nil, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			replyText := "[doc](" + tc.ref + ")"
			c, closeRPC := dialTestWS(t, func(ws *websocket.Conn) {
				for {
					var req struct {
						ID     int
						Method string
						Params struct{ ThreadID, Path string }
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					var res wire
					switch req.Method {
					case "thread/items/read":
						res = wire{"data": []wire{{"turnId": "turn", "item": wire{"type": "agentMessage", "id": "item", "text": replyText}}}}
					case "thread/read":
						if tc.forbidThreadRead {
							t.Errorf("unexpected thread/read for %q", tc.ref)
						}
						res = wire{"thread": wire{"id": "thread", "cwd": project}}
					case "fs/getMetadata":
						if tc.wantOK && isStrictAncestorPath(req.Params.Path, tc.wantPath) {
							res = wire{"isDirectory": true, "isSymlink": false}
							break
						}
						if !tc.wantOK || req.Params.Path != tc.wantPath {
							t.Errorf("unexpected fs/getMetadata %q (want %q)", req.Params.Path, tc.wantPath)
							return
						}
						res = wire{"isFile": true, "sizeBytes": len(tc.wantData)}
					case "fs/readFile":
						if !tc.wantOK || req.Params.Path != tc.wantPath {
							t.Errorf("unexpected fs/readFile %q", req.Params.Path)
							return
						}
						res = wire{"dataBase64": base64.StdEncoding.EncodeToString(tc.wantData)}
					default:
						t.Errorf("unexpected method %s", req.Method)
						return
					}
					if ws.WriteJSON(wire{"id": req.ID, "result": res}) != nil {
						return
					}
				}
			})
			defer closeRPC()

			got, err := c.readDocument(t.Context(), "thread", "", url.Values{"turn": {"turn"}, "item": {"item"}, "q": {tc.ref}})
			if tc.wantOK {
				if err != nil || !bytes.Equal(got.Data, tc.wantData) {
					t.Fatalf("readDocument(%q) got err=%v data=%q", tc.ref, err, string(got.Data))
				}
			} else if err != errDenied {
				t.Fatalf("readDocument(%q) expected errDenied, got %v", tc.ref, err)
			}
		})
	}
}
