package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/netip"
	"net/url"
	"strings"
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
	g.peers[0].Access = access{Account: "owner", Scope: "one"}
	g.peers[0].FullAccess = false
	g.peers[0].Restricted = true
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
			if json.Unmarshal(w.Body.Bytes(), &state) != nil || state.Scope != "one" || state.Files || state.Workspace {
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
	check("GET", "history?thread=two", ip, token, "", 403)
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
		if (tc.want == 303 && p.TailscaleIP != tc.ip) || (tc.want != 303 && p.TailscaleIP != "") || p.Access != (access{}) {
			t.Fatal("panel binding")
		}
	}
}
