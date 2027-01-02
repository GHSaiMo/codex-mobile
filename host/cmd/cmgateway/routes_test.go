package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestSubnetRouteAdmission(t *testing.T) {
	const phone = "100.90.1.5"
	const mac = "192.168.12.4"
	g := gateway{peers: []device{{ID: "paired", TailscaleIP: phone}}}
	lan := func() []netip.Prefix { return []netip.Prefix{netip.MustParsePrefix(mac + "/24")} }
	for _, tc := range []struct {
		from, to string
		ok       bool
	}{
		{"127.0.0.1", "127.0.0.1", true},
		{"192.168.12.9", mac, true}, {"192.168.13.9", mac, false},
		{"192.168.12.1", mac, true}, // A subnet router with SNAT.
		{phone, mac, true}, {"100.90.1.6", mac, false},
		{phone, "192.168.12.99", false}, {phone, "127.0.0.1", false},
		{phone, "10.0.0.1", false}, {phone, "203.0.113.1", false},
		{"203.0.113.1", mac, false}, {"127.0.0.1", mac, false},
	} {
		if got := g.acceptSource(netip.MustParseAddr(tc.from), netip.MustParseAddr(tc.to), lan); got != tc.ok {
			t.Errorf("admission %s -> %s = %v", tc.from, tc.to, got)
		}
	}
}

func TestTailscaleBinding(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	g.issue()
	token, id, err := g.pair(g.offer.Code, "paired")
	if err != nil {
		t.Fatal(err)
	}
	g.issue()
	other, otherID, err := g.pair(g.offer.Code, "other")
	if err != nil {
		t.Fatal(err)
	}
	original := g.peers[0]
	const ip = "100.90.1.5"
	if g.tailscalePeer(netip.MustParseAddr(ip)) != "" {
		t.Fatal("route on by default")
	}
	for _, invalid := range []string{"100.63.255.255", "100.128.0.0", "100.100.100.100", "100.100.0.2", "100.115.93.4",
		"100.90.1.5/32", "::ffff:100.90.1.5", "127.0.0.1", "10.1.2.3", "203.0.113.1", "example.org"} {
		if g.setTailscaleIP(id, invalid) == nil {
			t.Errorf("accepted %s", invalid)
		}
	}
	if g.setTailscaleIP("missing", ip) == nil || g.setTailscaleIP(id, ip) != nil || g.setTailscaleIP(otherID, ip) == nil {
		t.Fatal("binding must belong to one existing pairing")
	}
	next, _, err := load(dir)
	original.TailscaleIP = ip
	if err != nil || next.pin != g.pin || len(next.peers) != 2 {
		t.Fatal("pairing store did not reload")
	}
	// Compare instants: the monotonic reading is not persisted in JSON.
	got := next.peers[0]
	if !got.Created.Equal(original.Created) {
		t.Fatal("pairing date changed")
	}
	got.Created = original.Created
	if got != original {
		t.Fatal("route changed credentials or grants")
	}
	next.updated = time.Now()
	next.cached = Overview{account: "owner", desktop: true}
	next.issue()
	check := func(method, path, src, bearer, origin string, want int) {
		t.Helper()
		r := httptest.NewRequest(method, "https://gateway/v1/"+path, strings.NewReader(`{"code":"`+next.offer.Code+`","name":"new"}`))
		r.RemoteAddr = src + ":4567"
		r.Header.Set("Authorization", "Bearer "+bearer)
		r.Header.Set("Origin", origin)
		r.Header.Set("X-Forwarded-For", ip)
		w := httptest.NewRecorder()
		next.mobile(w, r)
		if w.Code != want {
			t.Fatalf("%s via %s status %d want %d", path, src, w.Code, want)
		}
		if w.Code == 200 {
			var state Overview
			if json.Unmarshal(w.Body.Bytes(), &state) != nil || state.Scope != "*" || !state.Files || !state.Workspace {
				t.Fatal("access changed")
			}
			if next.last[id].Tailscale != (src == ip) {
				t.Fatal("incorrect sync route")
			}
		}
	}
	check("GET", "state", ip, "", "", 401)
	check("GET", "state", ip, other, "", 403)
	check("GET", "state", "100.90.1.6", token, "", 403)
	check("GET", "state", "203.0.113.1", token, "", 403)
	check("GET", "state", ip, token, "https://example.org", 403)
	check("POST", "pair", ip, token, "", 403)
	check("DELETE", "device", ip, other, "", 403)
	check("GET", "state", ip, token, "", 200)
	if err := next.setTailscaleIP(id, ""); err != nil {
		t.Fatal(err)
	}
	check("GET", "state", ip, token, "", 403)
	check("GET", "state", "192.168.12.18", token, "", 200)
	if next.setTailscaleIP(id, ip) != nil || next.revoke(id) != nil || next.routeAllows(netip.MustParseAddr(ip), id) {
		t.Fatal("stale route")
	}
}

func TestTailscalePanel(t *testing.T) {
	g := &gateway{dir: t.TempDir(), admin: random(32), peers: []device{{ID: "one"}}}
	s := httptest.NewServer(http.HandlerFunc(g.control))
	defer s.Close()
	client := s.Client()
	client.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	for _, tc := range []struct {
		ip, origin string
		want       int
	}{
		{"100.72.1.1", "https://example.org", 403},
		{"invalid", "", 400},
		{"100.72.1.1", "", 303},
		{"", "", 303},
	} {
		body := url.Values{"id": {"one"}, "action": {"tailscale"}, "ip": {tc.ip}, "scope": {"*"}}
		r, err := http.NewRequest("POST", s.URL+"/"+g.admin, strings.NewReader(body.Encode()))
		if err != nil {
			t.Fatal(err)
		}
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		r.Header.Set("Origin", tc.origin)
		res, err := client.Do(r)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		if res.StatusCode != tc.want {
			t.Fatalf("status %d want %d", res.StatusCode, tc.want)
		}
		g.mu.Lock()
		p := g.peers[0]
		g.mu.Unlock()
		if (tc.want == 303 && p.TailscaleIP != tc.ip) || (tc.want != 303 && p.TailscaleIP != "") {
			t.Fatal("panel binding")
		}
	}
}

type blockingPanelWriter struct {
	header      http.Header
	code        int
	onFirstData func()
	once        sync.Once
}

func (w *blockingPanelWriter) Header() http.Header {
	if w.header == nil {
		w.header = make(http.Header)
	}
	return w.header
}

func (w *blockingPanelWriter) WriteHeader(code int) { w.code = code }

func (w *blockingPanelWriter) Write(p []byte) (int, error) {
	if w.onFirstData != nil {
		w.once.Do(w.onFirstData)
	}
	return len(p), nil
}

func TestControlPanelDoesNotHoldGatewayLockDuringWrite(t *testing.T) {
	g, _, err := load(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	g.peers = []device{{ID: "one", Name: "Phone"}}
	g.updated = time.Now()
	g.cached = Overview{Host: "test", Projects: []Project{}, Chats: []Chat{}}
	g.issue()

	// Verify pairingURI matches g.uri() for both v1 and v2 relay URIs.
	addrs := addresses()
	e2eePub := g.e2eeID.PublicKeyB64()
	if got, want := pairingURI(g.pin, g.offer.Code, "", e2eePub, addrs), g.uri(); got != want {
		t.Fatalf("v1 pairingURI mismatch:\ngot:  %s\nwant: %s", got, want)
	}
	g.relayMu.Lock()
	g.relayURLOverride = "https://relay.modex.page"
	g.relayMu.Unlock()
	if got, want := pairingURI(g.pin, g.offer.Code, "https://relay.modex.page", e2eePub, addrs), g.uri(); got != want {
		t.Fatalf("v2 pairingURI mismatch:\ngot:  %s\nwant: %s", got, want)
	}

	writeStarted := make(chan struct{})
	releaseWrite := make(chan struct{})
	bw := &blockingPanelWriter{
		onFirstData: func() {
			close(writeStarted)
			<-releaseWrite
		},
	}

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		g.control(bw, r)
		w.WriteHeader(http.StatusOK)
	}))
	defer srv.Close()

	done := make(chan error, 1)
	go func() {
		resp, err := srv.Client().Get(srv.URL + "/" + g.admin)
		if err == nil {
			resp.Body.Close()
		}
		done <- err
	}()

	select {
	case <-writeStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for panel.Execute write")
	}

	// While panel.Execute is blocked writing to the HTTP response, g.mu MUST be free.
	lockAcquired := make(chan struct{})
	go func() {
		_, ok := g.peerEntry("one")
		if !ok {
			t.Error("expected peer one")
		}
		close(lockAcquired)
	}()
	select {
	case <-lockAcquired:
	case <-time.After(1 * time.Second):
		close(releaseWrite)
		t.Fatal("g.mu was held while g.control wrote HTTP response")
	}
	close(releaseWrite)
	if err := <-done; err != nil {
		t.Fatalf("panel GET failed: %v", err)
	}
}

func TestLanNetworksCacheTTL(t *testing.T) {
	var scans atomic.Int32
	lanNetworksMu.Lock()
	origFn := lanNetworksScanFn
	origCached := lanNetworksCached
	origExp := lanNetworksExpires
	lanNetworksScanFn = func() []netip.Prefix {
		scans.Add(1)
		return []netip.Prefix{netip.MustParsePrefix("192.168.10.5/24")}
	}
	lanNetworksCached = nil
	lanNetworksExpires = time.Time{}
	lanNetworksMu.Unlock()
	t.Cleanup(func() {
		lanNetworksMu.Lock()
		lanNetworksScanFn = origFn
		lanNetworksCached = origCached
		lanNetworksExpires = origExp
		lanNetworksMu.Unlock()
	})

	// Prime cache, then hammer concurrently under -race: must scan only once.
	if got := lanNetworks(); len(got) != 1 {
		t.Fatalf("expected 1 prefix, got %v", got)
	}
	var wg sync.WaitGroup
	for range 8 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for range 5 {
				_ = lanNetworks()
			}
		}()
	}
	wg.Wait()
	if got := scans.Load(); got != 1 {
		t.Fatalf("expected 1 cached lanNetworks scan within TTL, got %d", got)
	}

	// Expire cache and verify next call rescans.
	lanNetworksMu.Lock()
	lanNetworksExpires = time.Now().Add(-time.Second)
	lanNetworksMu.Unlock()
	_ = lanNetworks()
	if got := scans.Load(); got != 2 {
		t.Fatalf("expected rescan after TTL expiry, got %d", got)
	}
}
