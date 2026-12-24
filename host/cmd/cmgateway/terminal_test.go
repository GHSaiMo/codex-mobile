package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestModexLocal(t *testing.T) {
	base := t.TempDir()
	if err := prepareState(base); err != nil {
		t.Fatal(err)
	}
	d := stateDir(base)
	os.Chmod(d, 0700)
	for _, raw := range []string{"http://localhost:123/a", "https://127.0.0.1:123/a", "http://127.0.0.1:123@example.org/test", "http://127.0.0.1:123/abc?more", "http://127.0.0.1:123/abc"} {
		if err := os.WriteFile(filepath.Join(d, "panel-url"), []byte(raw), 0600); err != nil {
			t.Fatal(err)
		}
		_, err := localPanel(d)
		if (err == nil) != (raw == "http://127.0.0.1:123/abc") {
			t.Fatal("local panel validation", raw)
		}
	}
}
func TestModexInvite(t *testing.T) {
	g := &gateway{admin: random(32), pin: strings.Repeat("1", 64)}
	s := httptest.NewServer(http.HandlerFunc(g.control))
	defer s.Close()
	if _, err := requestInvitation(s.URL + "/wrong"); err == nil {
		t.Fatal("wrong panel")
	}
	for _, origin := range []string{"", "null", "https://example.org"} {
		r, _ := http.NewRequest("POST", s.URL+"/"+g.admin, strings.NewReader("action=terminal"))
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		if origin != "" {
			r.Header.Set("Origin", origin)
			r.Header.Set("X-Modex-Client", "terminal")
		}
		response, err := s.Client().Do(r)
		if err != nil {
			t.Fatal(err)
		}
		response.Body.Close()
		if response.StatusCode != 403 {
			t.Fatal("browser accepted")
		}
	}
	if len(addresses()) == 0 {
		t.Skip("No supported LAN interface")
	}
	a, e := requestInvitation(s.URL + "/" + g.admin)
	if e != nil {
		t.Fatal(e)
	}
	b, e := requestInvitation(s.URL + "/" + g.admin)
	if e != nil || b != a {
		t.Fatal("replaced valid offer")
	}
	g.mu.Lock()
	g.offer.Until = time.Time{}
	g.mu.Unlock()
	c, e := requestInvitation(s.URL + "/" + g.admin)
	if e != nil || c.Link == a.Link {
		t.Fatal("reused expired offer")
	}
}
