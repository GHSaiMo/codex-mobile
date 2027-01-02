package main

import (
	"archive/zip"
	"bytes"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func writeTestZip(t *testing.T, dir, name string, entries map[string][]byte) string {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for entryName, data := range entries {
		w, err := zw.Create(entryName)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write(data); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	full := filepath.Join(dir, name)
	if err := os.WriteFile(full, buf.Bytes(), 0o600); err != nil {
		t.Fatal(err)
	}
	return name
}

func TestServeWeChatZipEntrySanitizesActiveContent(t *testing.T) {
	inbox := t.TempDir()
	rel := writeTestZip(t, inbox, "chat.zip", map[string][]byte{
		"evil.html": []byte("<html><script>alert(1)</script></html>"),
		"icon.svg":  []byte(`<svg xmlns="http://www.w3.org/2000/svg" onload="alert(1)"/>`),
		"feed.xml":  []byte(`<root/>`),
		"app.js":    []byte(`alert(1)`),
		"photo.png": []byte("\x89PNG\r\n\x1a\n"),
	})
	g := &gateway{dir: t.TempDir()}

	for _, name := range []string{"evil.html", "icon.svg", "feed.xml", "app.js"} {
		rec := httptest.NewRecorder()
		req := httptest.NewRequest(http.MethodGet, "https://gateway/v1/attachments/test/zip-entry", nil)
		g.serveWeChatZipEntry(rec, req, inbox, rel, name)
		if rec.Code != http.StatusOK {
			t.Fatalf("%s: expected 200, got %d (%s)", name, rec.Code, rec.Body.String())
		}
		if got := rec.Header().Get("Content-Security-Policy"); got != "sandbox; default-src 'none'" {
			t.Fatalf("%s: unexpected CSP %q", name, got)
		}
		if got := rec.Header().Get("X-Content-Type-Options"); got != "nosniff" {
			t.Fatalf("%s: unexpected X-Content-Type-Options %q", name, got)
		}
		if got := rec.Header().Get("Content-Type"); got != "application/octet-stream" {
			t.Fatalf("%s: expected application/octet-stream, got %q", name, got)
		}
		if got := rec.Header().Get("Content-Disposition"); !strings.HasPrefix(got, "attachment;") {
			t.Fatalf("%s: expected attachment disposition, got %q", name, got)
		}
	}

	// Safe media stays inline, still protected with sandbox CSP + nosniff.
	rec := httptest.NewRecorder()
	req := httptest.NewRequest(http.MethodGet, "https://gateway/v1/attachments/test/zip-entry", nil)
	g.serveWeChatZipEntry(rec, req, inbox, rel, "photo.png")
	if rec.Code != http.StatusOK {
		t.Fatalf("photo.png: expected 200, got %d", rec.Code)
	}
	if got := rec.Header().Get("Content-Security-Policy"); got != "sandbox; default-src 'none'" {
		t.Fatalf("photo.png: unexpected CSP %q", got)
	}
	if got := rec.Header().Get("Content-Type"); !strings.HasPrefix(got, "image/png") {
		t.Fatalf("photo.png: expected image/png, got %q", got)
	}
	if got := rec.Header().Get("Content-Disposition"); !strings.HasPrefix(got, "inline;") {
		t.Fatalf("photo.png: expected inline disposition, got %q", got)
	}
}
