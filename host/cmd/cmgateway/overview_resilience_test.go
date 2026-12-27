package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func createDummyRunSocket(t *testing.T, dir, runName string) string {
	t.Helper()
	runDir := filepath.Join(dir, "run", runName)
	if err := os.MkdirAll(runDir, 0700); err != nil {
		t.Fatal(err)
	}
	sock := filepath.Join(runDir, "rpc.sock")
	if err := os.WriteFile(sock, nil, 0600); err != nil {
		t.Fatal(err)
	}
	return sock
}

func TestOverviewNegativeCacheShortTTLRecoversBeforeMobileRetry(t *testing.T) {
	dir := t.TempDir()
	sock := createDummyRunSocket(t, dir, "run-AAAAAAAAAA")

	now := time.Date(2026, 12, 28, 5, 0, 0, 0, time.UTC)
	var mu sync.Mutex
	calls := 0
	healthy := false

	g := &gateway{
		dir:      dir,
		hostname: "WinBox",
		nowFunc:  func() time.Time { return now },
		checkSocketPrivate: func(p string) bool {
			return p == sock
		},
		probeSocket: func(path string, isControl bool) overviewProbeResult {
			if isControl || path != sock {
				return overviewProbeResult{}
			}
			mu.Lock()
			calls++
			ok := healthy
			mu.Unlock()
			if !ok {
				return overviewProbeResult{transientErr: true}
			}
			return overviewProbeResult{
				ov: Overview{
					Host:      "WinBox",
					Connected: true,
					desktop:   true,
					account:   "acct-win",
					pid:       1001,
					endpoint:  sock,
					Projects:  []Project{},
					Chats:     []Chat{{ID: "c1", Title: "Active"}},
				},
				ready: true,
			}
		},
	}

	// First probe fails transiently -> returns unavailable with probe_failed reason.
	ov1 := g.overview()
	if ov1.desktop || ov1.account != "" || ov1.unavailableCode() != unavailableProbeFailed {
		t.Fatalf("expected probe_failed unavailable overview, got %+v (code=%q)", ov1, ov1.unavailableCode())
	}
	if calls != 1 {
		t.Fatalf("expected 1 probe call, got %d", calls)
	}

	// Within 500ms negative TTL, burst calls coalesce without hammering App Server.
	now = now.Add(200 * time.Millisecond)
	_ = g.overview()
	if calls != 1 {
		t.Fatalf("expected negative cache hit within 500ms, got %d calls", calls)
	}

	// After 600ms (well before Android's 3.8s retry), negative cache expires and recovers immediately.
	healthy = true
	now = now.Add(500 * time.Millisecond)
	ov2 := g.overview()
	if !ov2.desktop || ov2.account != "acct-win" || len(ov2.Chats) != 1 {
		t.Fatalf("expected immediate recovery after negative TTL expiry, got %+v", ov2)
	}
	if calls != 2 {
		t.Fatalf("expected fresh re-probe after negative TTL, got %d calls", calls)
	}
}

func TestOverviewTransientGraceWindowAndHardExitBoundaries(t *testing.T) {
	dir := t.TempDir()
	sock := createDummyRunSocket(t, dir, "run-BBBBBBBBBB")

	now := time.Date(2026, 12, 28, 5, 0, 0, 0, time.UTC)
	socketAlive := true
	mode := "healthy" // healthy | transient | hard_exit | logged_out | non_desktop

	g := &gateway{
		dir:      dir,
		hostname: "XiaomiLaptop",
		last:     map[string]lastSync{},
		nowFunc:  func() time.Time { return now },
		checkSocketPrivate: func(p string) bool {
			return socketAlive && p == sock
		},
		probeSocket: func(path string, isControl bool) overviewProbeResult {
			if isControl || path != sock {
				return overviewProbeResult{}
			}
			switch mode {
			case "healthy":
				return overviewProbeResult{
					ov: Overview{
						Host:      "XiaomiLaptop",
						Connected: true,
						desktop:   true,
						account:   "acct-1",
						pid:       4242,
						endpoint:  sock,
						Projects:  []Project{{ID: "p1", Name: "MiPin"}},
						Chats:     []Chat{{ID: "t1", Title: "Running", Active: true}},
					},
					ready: true,
				}
			case "transient":
				return overviewProbeResult{transientErr: true}
			case "hard_exit":
				return overviewProbeResult{}
			case "logged_out":
				return overviewProbeResult{
					ov: Overview{
						Host:              "XiaomiLaptop",
						Connected:         true,
						desktop:           true,
						account:           "",
						pid:               4242,
						endpoint:          sock,
						unavailableReason: unavailableEmptyAccount,
					},
					hardDesktopOff: true,
				}
			case "non_desktop":
				return overviewProbeResult{
					ov: Overview{
						Host:              "XiaomiLaptop",
						Connected:         true,
						desktop:           false,
						account:           "acct-1",
						pid:               4242,
						endpoint:          sock,
						unavailableReason: unavailableUnverifiedDesktop,
					},
					hardDesktopOff: true,
				}
			default:
				return overviewProbeResult{}
			}
		},
	}

	g.issue()
	token, deviceID, err := g.pair(g.offer.Code, "Android")
	if err != nil {
		t.Fatal(err)
	}

	fetchState := func() *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodGet, "https://gateway/v1/state", nil)
		r.RemoteAddr = "127.0.0.1:41234"
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		g.mobile(w, r)
		return w
	}

	// T=0s: healthy desktop snapshot established.
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("T=0s expected 200, got %d", w.Code)
	}

	// T=5s (past 4s cache TTL, within 12s grace): transient Windows probe hiccup
	// preserves verified snapshot instead of flashing 503.
	mode = "transient"
	now = now.Add(5 * time.Second)
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("T=5s transient error within grace expected 200, got %d", w.Code)
	}

	// T=13s (past 12s absolute grace cap): must fail closed with 503 + empty body + reason header.
	now = now.Add(8 * time.Second)
	w := fetchState()
	if w.Code != http.StatusServiceUnavailable {
		t.Fatalf("T=13s past grace expected 503, got %d", w.Code)
	}
	if w.Body.Len() != 0 {
		t.Fatalf("503 response must have empty body, got %q", w.Body.String())
	}
	if got := w.Header().Get("X-Modex-Unavailable-Reason"); got != unavailableProbeFailed {
		t.Fatalf("expected reason %q, got %q", unavailableProbeFailed, got)
	}

	// Recover desktop at T=14s, then test hard desktop logout at T=19s -> NO grace, immediate 503.
	mode = "healthy"
	now = now.Add(1 * time.Second)
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("T=14s recovery expected 200, got %d", w.Code)
	}
	mode = "logged_out"
	now = now.Add(5 * time.Second)
	w = fetchState()
	if w.Code != http.StatusServiceUnavailable || w.Body.Len() != 0 || w.Header().Get("X-Modex-Unavailable-Reason") != unavailableEmptyAccount {
		t.Fatalf("logged_out must bypass grace: code=%d body=%d reason=%q", w.Code, w.Body.Len(), w.Header().Get("X-Modex-Unavailable-Reason"))
	}

	// Recover desktop, then test confirmed non-desktop -> NO grace, immediate 503.
	mode = "healthy"
	now = now.Add(1 * time.Second)
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("recovery before non_desktop expected 200, got %d", w.Code)
	}
	mode = "non_desktop"
	now = now.Add(5 * time.Second)
	w = fetchState()
	if w.Code != http.StatusServiceUnavailable || w.Body.Len() != 0 || w.Header().Get("X-Modex-Unavailable-Reason") != unavailableUnverifiedDesktop {
		t.Fatalf("non_desktop must bypass grace: code=%d body=%d reason=%q", w.Code, w.Body.Len(), w.Header().Get("X-Modex-Unavailable-Reason"))
	}

	// Recover desktop, then test hard desktop exit (ECONNREFUSED / socket gone) -> NO grace, immediate 503.
	mode = "healthy"
	now = now.Add(1 * time.Second)
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("recovery before hard_exit expected 200, got %d", w.Code)
	}
	mode = "hard_exit"
	now = now.Add(5 * time.Second)
	w = fetchState()
	if w.Code != http.StatusServiceUnavailable || w.Body.Len() != 0 || w.Header().Get("X-Modex-Unavailable-Reason") != unavailableNoDesktop {
		t.Fatalf("hard_exit must bypass grace: code=%d body=%d reason=%q", w.Code, w.Body.Len(), w.Header().Get("X-Modex-Unavailable-Reason"))
	}

	// Recover desktop, then call g.invalidate() + transient error -> invalidate clears verifiedAt so NO grace.
	mode = "healthy"
	now = now.Add(1 * time.Second)
	if w := fetchState(); w.Code != 200 {
		t.Fatalf("recovery before invalidate expected 200, got %d", w.Code)
	}
	g.invalidate()
	mode = "transient"
	now = now.Add(1 * time.Second)
	w = fetchState()
	if w.Code != http.StatusServiceUnavailable || w.Header().Get("X-Modex-Unavailable-Reason") != unavailableProbeFailed {
		t.Fatalf("invalidate() must prevent stale grace: code=%d reason=%q", w.Code, w.Header().Get("X-Modex-Unavailable-Reason"))
	}

	// Revocation security boundary: revoked device ALWAYS gets 401 even when healthy or in grace.
	mode = "healthy"
	now = now.Add(1 * time.Second)
	if err := g.revoke(deviceID); err != nil {
		t.Fatal(err)
	}
	if w := fetchState(); w.Code != http.StatusUnauthorized {
		t.Fatalf("revoked device must receive 401, got %d", w.Code)
	}
}

func TestOverviewProbeOptionalEnrichmentFailurePreservesCoreSnapshot(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "win@example.test", ID: "u1"}
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "project/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "p1", "name": "Work"}}}})
			case "thread/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t1", "name": "Build", "projectId": "p1", "status": wire{"type": "active"}}}}})
			case "threadSection/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": pinnedSectionID, "name": "Pinned"}}}})
			case "thread/loaded/list":
				// Simulate optional enrichment crashing/closing the transport mid-overview.
				_ = ws.Close()
				return
			}
		}
	})
	defer cleanup()

	c.pid = 777
	g := &gateway{dir: t.TempDir(), hostname: "WinLaptop"}
	res, retry := g.probeOverviewRPC(c, "/tmp/run-test/rpc.sock", false)
	if retry {
		t.Fatal("unexpected retry flag on enrichment transport close")
	}
	if !res.ready || !res.ov.desktop || res.ov.account != acct.key() {
		t.Fatalf("optional enrichment transport error must not wipe core snapshot: %+v", res)
	}
	if len(res.ov.Chats) != 1 || res.ov.Chats[0].ID != "t1" {
		t.Fatalf("expected verified core chat preserved, got %+v", res.ov.Chats)
	}
	// Unverified enrichment data must NOT be committed when post-enrichment account check fails.
	if res.ov.Sections != nil || res.ov.ArchivedCount != nil || res.ov.ActiveTerminals != 0 {
		t.Fatalf("unverified enrichment data leaked into overview: sections=%v arch=%v terms=%d",
			res.ov.Sections, res.ov.ArchivedCount, res.ov.ActiveTerminals)
	}
	if data, err := json.Marshal(res.ov); err != nil || strings.Contains(string(data), "probe_failed") || strings.Contains(string(data), "unavailableReason") {
		t.Fatalf("diagnostic fields must not serialize into mobile JSON: %s", string(data))
	}
}

func TestOverviewProbeAccountUpdatedDuringEnrichmentTriggersRetryAndNeverLeaks(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "win@example.test", ID: "u1"}
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "project/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
			case "thread/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t1", "name": "Chat"}}}})
			case "threadSection/list":
				// Simulate token refresh / account switch notification mid-enrichment.
				_ = ws.WriteJSON(wire{"method": "account/updated", "params": wire{}})
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
			}
		}
	})
	defer cleanup()

	c.pid = 888
	g := &gateway{dir: t.TempDir(), hostname: "WinLaptop"}
	res, retry := g.probeOverviewRPC(c, "/tmp/run-test/rpc.sock", false)
	if !retry {
		t.Fatal("expected single fresh retry when account/updated arrives mid-overview")
	}
	if res.ready || res.ov.Connected {
		t.Fatalf("stale overview must never be returned on account/updated: %+v", res)
	}
}
