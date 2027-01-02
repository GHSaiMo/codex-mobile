package main

import (
	"bytes"
	"crypto/tls"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"codex-mobile/host/internal/e2ee"
)

func TestGrant(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	g.issue()
	key := g.offer.Code
	if _, _, err = g.pair("not-invited", "iPhone"); err == nil {
		t.Fatal("wrong invitation")
	}
	var wg sync.WaitGroup
	var winners atomic.Int64
	var token, id string
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if tok, device, e := g.pair(key, "iPhone"); e == nil {
				token, id = tok, device
				winners.Add(1)
			}
		}()
	}
	wg.Wait()
	if winners.Load() != 1 {
		t.Fatal("invitation replay")
	}
	data, _ := os.ReadFile(filepath.Join(stateDir(dir), "peers.json"))
	if bytes.Contains(data, []byte(token)) {
		t.Fatal("raw credential saved")
	}
	next, _, e := load(dir)
	if e != nil || next.pin != g.pin {
		t.Fatal("identity not durable")
	}
	r := httptest.NewRequest("GET", "https://example.org/v1/state", nil)
	r.RemoteAddr = "127.0.0.1:45320"
	res := httptest.NewRecorder()
	next.mobile(res, r)
	if res.Code != 401 {
		t.Fatal("unauthenticated request")
	}
	r.Header.Set("Authorization", "Bearer "+token)
	if next.authorize(r) != id {
		t.Fatal("valid peer")
	}
	if next.revoke(id) != nil || next.authorize(r) != "" {
		t.Fatal("revoke")
	}
	next.issue()
	next.offer.Until = time.Now().Add(-time.Second)
	if _, _, e = next.pair(next.offer.Code, "old"); e == nil {
		t.Fatal("expired invitation")
	}
}

func TestLANAddressesHeaderFilteringAndPingSync(t *testing.T) {
	got := lanAddressesHeader([]string{
		" 10.10.20.50 ",
		"127.0.0.1",
		"100.64.0.1",
		"8.8.8.8",
		"fe80::1",
		"192.168.50.88",
		"10.10.20.50",
		"172.16.0.1",
		"172.31.255.1",
		"172.32.0.1",
		"10.0.0.2",
		"10.0.0.3",
		"10.0.0.4",
	})
	want := "10.10.20.50,192.168.50.88,172.16.0.1,172.31.255.1,10.0.0.2,10.0.0.3"
	if got != want {
		t.Fatalf("lanAddressesHeader=%q want %q", got, want)
	}
	if empty := lanAddressesHeader([]string{"127.0.0.1", "203.0.113.5", "not-an-ip"}); empty != "" {
		t.Fatalf("expected empty header for non-private inputs, got %q", empty)
	}

	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	g.issue()
	tok, _, err := g.pair(g.offer.Code, "iPhone")
	if err != nil {
		t.Fatal(err)
	}
	g.lanAddressesFunc = func() []string { return []string{"10.10.20.50", "192.168.50.88"} }

	// Unauthenticated /v1/ping must NOT leak LAN addresses.
	unauth := httptest.NewRequest("GET", "https://127.0.0.1:47357/v1/ping", nil)
	unauth.RemoteAddr = "127.0.0.1:50000"
	unauth.TLS = &tls.ConnectionState{}
	uRec := httptest.NewRecorder()
	g.mobile(uRec, unauth)
	if uRec.Code != 401 || uRec.Header().Get(e2ee.HeaderLANAddresses) != "" {
		t.Fatalf("unauth ping code=%d lanHdr=%q", uRec.Code, uRec.Header().Get(e2ee.HeaderLANAddresses))
	}

	// Authenticated /v1/ping emits active private LAN addresses.
	auth := httptest.NewRequest("GET", "https://127.0.0.1:47357/v1/ping", nil)
	auth.RemoteAddr = "127.0.0.1:50001"
	auth.TLS = &tls.ConnectionState{}
	auth.Header.Set("Authorization", "Bearer "+tok)
	aRec := httptest.NewRecorder()
	g.mobile(aRec, auth)
	if aRec.Code != 200 || aRec.Header().Get(e2ee.HeaderLANAddresses) != "10.10.20.50,192.168.50.88" {
		t.Fatalf("auth ping code=%d lanHdr=%q", aRec.Code, aRec.Header().Get(e2ee.HeaderLANAddresses))
	}

	// Empty addresses omits the header cleanly.
	g.lanAddressesFunc = func() []string { return nil }
	eRec := httptest.NewRecorder()
	g.mobile(eRec, auth)
	if eRec.Code != 200 || eRec.Header().Get(e2ee.HeaderLANAddresses) != "" {
		t.Fatalf("empty-addr ping code=%d lanHdr=%q", eRec.Code, eRec.Header().Get(e2ee.HeaderLANAddresses))
	}
}

func TestLANPairRateLimitAndPreECDHValidation(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}

	// Invalid offer fails before ECDH runs (invalid clientPub would otherwise error with pubkey decode).
	if _, _, _, err := g.pairWithE2EE("wrong-code", "Phone", "not-a-valid-pubkey"); err == nil || err.Error() != "invalid offer" {
		t.Fatalf("expected invalid offer before ECDH, got %v", err)
	}

	// LAN POST /v1/pair enforces 12/min per-IP limit with 429 + Retry-After.
	for i := 0; i < lanPairRateLimitPerIP; i++ {
		req := httptest.NewRequest("POST", "https://127.0.0.1:47357/v1/pair", bytes.NewReader([]byte(`{"code":"bad","name":"Phone"}`)))
		req.RemoteAddr = "192.168.1.50:40000"
		req.TLS = &tls.ConnectionState{}
		rec := httptest.NewRecorder()
		g.mobile(rec, req)
		if rec.Code != 410 {
			t.Fatalf("attempt %d: got %d, want 410", i, rec.Code)
		}
	}
	limited := httptest.NewRequest("POST", "https://127.0.0.1:47357/v1/pair", bytes.NewReader([]byte(`{"code":"bad","name":"Phone"}`)))
	limited.RemoteAddr = "192.168.1.50:40001"
	limited.TLS = &tls.ConnectionState{}
	limRec := httptest.NewRecorder()
	g.mobile(limRec, limited)
	if limRec.Code != 429 || limRec.Header().Get("Retry-After") != "60" {
		t.Fatalf("expected 429 with Retry-After=60, got %d (%q)", limRec.Code, limRec.Header().Get("Retry-After"))
	}

	// Another LAN IP is not blocked by the first IP's bucket.
	other := httptest.NewRequest("POST", "https://127.0.0.1:47357/v1/pair", bytes.NewReader([]byte(`{"code":"bad","name":"Phone"}`)))
	other.RemoteAddr = "192.168.1.51:40002"
	other.TLS = &tls.ConnectionState{}
	otherRec := httptest.NewRecorder()
	g.mobile(otherRec, other)
	if otherRec.Code != 410 {
		t.Fatalf("other IP got %d, want 410", otherRec.Code)
	}
}
