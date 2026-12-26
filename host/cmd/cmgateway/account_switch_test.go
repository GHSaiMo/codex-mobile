package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

type mockRefreshCockpit struct {
	rows         []cockpitAccount
	quotaCalls   atomic.Int32
	refreshCalls atomic.Int32
	switchCalls  atomic.Int32
	lastSwitchID string
	switchErr    error
	remainingPct int
	refreshPct   int
}

func (m *mockRefreshCockpit) accounts(ctx context.Context) ([]cockpitAccount, error) {
	return m.rows, ctx.Err()
}

func (m *mockRefreshCockpit) quota(_ context.Context, _ string) (cockpitQuota, error) {
	m.quotaCalls.Add(1)
	rem := m.remainingPct
	var q cockpitQuota
	q.Status = "available"
	q.UpdatedAt = 1770000100
	q.Data.Hourly = &cockpitWindow{RemainingPercent: &rem, WindowMinutes: 300, ResetAt: 1770010000}
	return q, nil
}

func (m *mockRefreshCockpit) quotaRefresh(_ context.Context, _ string) (cockpitQuota, error) {
	m.refreshCalls.Add(1)
	rem := m.refreshPct
	var q cockpitQuota
	q.Status = "available"
	q.UpdatedAt = 1770000200
	q.Data.Hourly = &cockpitWindow{RemainingPercent: &rem, WindowMinutes: 300, ResetAt: 1770020000}
	return q, nil
}

func (m *mockRefreshCockpit) switchAccount(_ context.Context, id string) error {
	m.switchCalls.Add(1)
	m.lastSwitchID = id
	return m.switchErr
}

func TestAccessGrantsAccountSwitchAndResetCredit(t *testing.T) {
	g := gateway{
		dir:     t.TempDir(),
		updated: time.Now(),
		last:    map[string]lastSync{},
		cached:  Overview{Connected: true, desktop: true, account: "acct-1", Chats: []Chat{{ID: "t1"}}},
	}
	g.issue()
	_, id, err := g.pair(g.offer.Code, "iphone")
	if err != nil {
		t.Fatal(err)
	}

	// Paired devices unconditionally receive full access including AccountSwitch and ResetCredit.
	a := g.access(id)
	if a.Scope != "*" || !a.AccountSwitch || !a.ResetCredit || a.version() == "" {
		t.Fatalf("expected full access with AccountSwitch & ResetCredit, got %+v", a)
	}

	// access.version() distinguishes account changes and extended flags.
	vBase := (access{Scope: "*", Account: "acct-1", Binding: "b1"}).version()
	vSwitch := (access{Scope: "*", Account: "acct-1", Binding: "b1", AccountSwitch: true}).version()
	vReset := (access{Scope: "*", Account: "acct-1", Binding: "b1", ResetCredit: true}).version()
	vBoth := (access{Scope: "*", Account: "acct-1", Binding: "b1", AccountSwitch: true, ResetCredit: true}).version()

	if vBase == vSwitch || vBase == vReset || vSwitch == vReset || vBoth == vSwitch || vBoth == vReset {
		t.Fatalf("access.version() did not distinguish AccountSwitch/ResetCredit: base=%q switch=%q reset=%q both=%q", vBase, vSwitch, vReset, vBoth)
	}

	// panel.html renders cleanly without legacy per-capability permission checkboxes.
	var htmlBuf bytes.Buffer
	if err := panel.Execute(&htmlBuf, map[string]any{
		"Host":   "test-mac",
		"Peers":  g.peers,
		"Last":   g.last,
		"Live":   true,
		"Count":  len(g.cached.Chats),
		"Launch": launchReport{},
	}); err != nil {
		t.Fatalf("panel.html render failed: %v", err)
	}
	rendered := htmlBuf.String()
	if !strings.Contains(rendered, `name=action value=drop`) {
		t.Fatal("panel.html missing device revoke button")
	}
	if strings.Contains(rendered, `name=accountSwitch`) || strings.Contains(rendered, `name=scope`) || strings.Contains(rendered, `action value=access`) {
		t.Fatal("panel.html should not render permission selectors")
	}
}

func TestResetCreditSummaryAndSilentConsume(t *testing.T) {
	const raw = `{
		"rateLimits":{"planType":"PRO","limitId":"codex","primary":{"windowDurationMins":300,"usedPercent":95}},
		"rateLimitResetCredits":{
			"availableCount":2,
			"credits":[
				{"id":"secret-credit-1","title":"Private Title","description":"Private Desc","resetType":"codexRateLimits","status":"available","grantedAt":1769000000,"expiresAt":1775000000},
				{"id":"secret-credit-2","resetType":"codexRateLimits","status":"redeemed","grantedAt":1769000000,"expiresAt":1775000000},
				{"id":"secret-credit-3","resetType":"unknown","status":"available","grantedAt":1769000000,"expiresAt":null}
			]
		}
	}`
	var rr rateResponse
	if err := json.Unmarshal([]byte(raw), &rr); err != nil {
		t.Fatal(err)
	}
	q := rr.summary()
	if q.Resets == nil || *q.Resets != 2 || len(q.ResetCredits) != 2 {
		t.Fatalf("unexpected resetCredits projection: %+v", q)
	}
	if q.ResetCredits[0].Index != 1 || q.ResetCredits[0].ExpiresAt != 1775000000 || q.ResetCredits[0].ResetType != "codexRateLimits" {
		t.Fatalf("first resetCredit mismatch: %+v", q.ResetCredits[0])
	}
	if q.ResetCredits[1].Index != 2 || q.ResetCredits[1].ExpiresAt != 0 || q.ResetCredits[1].ResetType != "unknown" {
		t.Fatalf("second resetCredit mismatch: %+v", q.ResetCredits[1])
	}
	encoded, _ := json.Marshal(q)
	for _, forbidden := range []string{"secret-credit", "Private Title", "Private Desc"} {
		if bytes.Contains(encoded, []byte(forbidden)) {
			t.Fatalf("resetCredits leaked backend field %q: %s", forbidden, encoded)
		}
	}

	// consumeResetCredit validation and RPC execution.
	acct := desktopAccount{Email: "user@example.test", ID: "ws-1"}
	grant := fullAccess(acct.key())
	g := gateway{peers: []device{{ID: "phone"}}, updated: time.Now()}

	reqID := random(16)
	if err := (action{Kind: "consumeResetCredit", RequestID: reqID}).validate(); err != nil {
		t.Fatalf("valid consumeResetCredit rejected: %v", err)
	}
	if err := (action{Kind: "consumeResetCredit", Entry: "bad", RequestID: reqID}).validate(); err == nil {
		t.Fatal("consumeResetCredit with entry should be rejected")
	}

	var gotIdempotency string
	wantOutcome := "reset"
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					IdempotencyKey string `json:"idempotencyKey"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "account/rateLimitResetCredit/consume":
				gotIdempotency = req.Params.IdempotencyKey
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"outcome": wantOutcome}})
			}
		}
	})
	defer cleanup()

	// Denied without ResetCredit flag.
	if _, err := g.consumeResetCreditWithRPC(c, "phone", access{Scope: "*", Account: acct.key()}, action{Kind: "consumeResetCredit", RequestID: reqID}); err != errDenied {
		t.Fatalf("expected errDenied without ResetCredit grant, got %v", err)
	}

	for _, outcome := range []string{"reset", "nothingToReset", "noCredit", "alreadyRedeemed"} {
		wantOutcome = outcome
		g.updated = time.Now()
		res, err := g.consumeResetCreditWithRPC(c, "phone", grant, action{Kind: "consumeResetCredit", RequestID: reqID})
		if err != nil || res.Outcome != outcome || gotIdempotency != reqID {
			t.Fatalf("consumeResetCredit(%s) failed: res=%+v err=%v key=%q", outcome, res, err, gotIdempotency)
		}
		if !g.updated.IsZero() {
			t.Fatal("consumeResetCredit did not invalidate overview cache")
		}
	}
}

func TestSavedSessionsAndCockpitRefreshWithOpaqueHandles(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "primary@example.test", ID: "ws-main"}
	grantSwitch := access{Scope: "*", Account: acct.key(), CockpitQuotas: true, AccountSwitch: true}
	grantReadOnly := access{Scope: "*", Account: acct.key(), CockpitQuotas: true, AccountSwitch: false}
	g := gateway{dir: t.TempDir()}

	mockCLI := &mockRefreshCockpit{
		rows: []cockpitAccount{
			{ID: "cockpit-cur", Email: "primary@example.test", Plan: "pro"},
			{ID: "cockpit-secret-id-2", Email: "backup@corp.test", Plan: "plus"},
		},
		remainingPct: 50,
		refreshPct:   80,
	}
	g.cockpit.readerFactory = func() cockpitReader { return mockCLI }
	g.cockpit.refreshCooldown = 80 * time.Millisecond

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
			case "accountSession/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"activeSessionId":                 "raw-session-active",
					"supportsChatgptAccountSwitching": true,
					"sessions": []wire{
						{
							"sessionId":                  "raw-session-active",
							"email":                      "primary@example.test",
							"isActive":                   true,
							"selectedWorkspaceAccountId": "ws-main",
							"workspaces": []wire{
								{"accountId": "ws-main", "kind": "personal", "canAccessWithSession": true},
								{"accountId": "ws-team-secret", "name": "Acme Eng", "kind": "workspace", "canAccessWithSession": true},
								{"accountId": "ws-sso-blocked", "name": "Locked Org", "kind": "workspace", "canAccessWithSession": false},
								{"accountId": "ws-deact", "name": "Old Org", "kind": "workspace", "canAccessWithSession": true, "isDeactivated": true},
								{"accountId": "ws-gov", "name": "Gov Org", "kind": "workspace", "canAccessWithSession": true, "isFedrampCompliantWorkspace": true},
							},
						},
						{
							"sessionId": "raw-session-second",
							"email":     "second@domain.test",
							"isActive":  false,
							"workspaces": []wire{
								{"accountId": "ws-second-secret", "kind": "personal", "canAccessWithSession": true},
							},
						},
					},
				}})
			}
		}
	})
	defer cleanup()

	// Denied without AccountSwitch or CockpitQuotas.
	if _, err := g.savedSessions(c, access{Scope: "*", Account: acct.key()}); err != errDenied {
		t.Fatalf("expected errDenied for sessions without grant, got %v", err)
	}

	// Read-only grant gets masked sessions with NO switchHandles.
	roSessions, err := g.savedSessions(c, grantReadOnly)
	if err != nil || !roSessions.Supported || len(roSessions.Sessions) != 3 {
		t.Fatalf("unexpected read-only sessions: %+v err=%v", roSessions, err)
	}
	for _, row := range roSessions.Sessions {
		if row.SwitchHandle != "" {
			t.Fatalf("read-only grant received switchHandle: %+v", row)
		}
	}

	// Switch-enabled grant gets opaque handles on non-current rows only.
	swSessions, err := g.savedSessions(c, grantSwitch)
	if err != nil || !swSessions.Supported || len(swSessions.Sessions) != 3 {
		t.Fatalf("unexpected switch sessions: %+v err=%v", swSessions, err)
	}
	if !swSessions.Sessions[0].Current || swSessions.Sessions[0].Label != "primary@example.test" || swSessions.Sessions[0].SwitchHandle != "" {
		t.Fatalf("current session row mismatch: %+v", swSessions.Sessions[0])
	}
	if swSessions.Sessions[1].Current || swSessions.Sessions[1].Label != "primary@example.test" || swSessions.Sessions[1].Workspace != "Acme Eng" || !validSwitchHandle(swSessions.Sessions[1].SwitchHandle) {
		t.Fatalf("workspace session row mismatch: %+v", swSessions.Sessions[1])
	}
	if swSessions.Sessions[2].Current || swSessions.Sessions[2].Label != "second@domain.test" || !validSwitchHandle(swSessions.Sessions[2].SwitchHandle) {
		t.Fatalf("second session row mismatch: %+v", swSessions.Sessions[2])
	}
	rawSessionsJSON, _ := json.Marshal(swSessions)
	for _, secret := range []string{"raw-session-active", "raw-session-second", "ws-main", "ws-team-secret", "ws-second-secret", "Locked Org", "Old Org", "Gov Org"} {
		if bytes.Contains(rawSessionsJSON, []byte(secret)) {
			t.Fatalf("sessions payload leaked sensitive value %q: %s", secret, rawSessionsJSON)
		}
	}

	// Cockpit cached read vs live refresh rate limit + per-device handle filtering.
	repRO, err := g.cockpitQuotasWithRefresh(t.Context(), c, grantReadOnly, false)
	if err != nil || repRO.CurrentLabel != "primary@example.test" || len(repRO.Backups) != 1 || repRO.Backups[0].Label != "backup@corp.test" || repRO.Backups[0].SwitchHandle != "" || repRO.Backups[0].Primary.Used != 50 {
		t.Fatalf("cockpit read-only mismatch: %+v err=%v", repRO, err)
	}
	// Cache hit for switch-enabled device STILL delivers valid opaque switchHandle!
	repSW, err := g.cockpitQuotasWithRefresh(t.Context(), c, grantSwitch, false)
	if err != nil || len(repSW.Backups) != 1 || !validSwitchHandle(repSW.Backups[0].SwitchHandle) {
		t.Fatalf("cockpit switch-enabled cache hit missing handle: %+v err=%v", repSW, err)
	}
	rawCockpitJSON, _ := json.Marshal(repSW)
	for _, secret := range []string{"cockpit-secret-id-2"} {
		if bytes.Contains(rawCockpitJSON, []byte(secret)) {
			t.Fatalf("cockpit payload leaked %q: %s", secret, rawCockpitJSON)
		}
	}

	// Live refresh=1 calls quotaRefresh (--refresh) and updates quota to 20% used (80% remaining).
	repRefreshed, err := g.cockpitQuotasWithRefresh(t.Context(), c, grantSwitch, true)
	if err != nil || repRefreshed.RefreshAfter != 0 || mockCLI.refreshCalls.Load() != 1 || repRefreshed.Backups[0].Primary.Used != 20 {
		t.Fatalf("cockpit refresh=1 failed: %+v err=%v calls=%d", repRefreshed, err, mockCLI.refreshCalls.Load())
	}
	// Immediate second refresh=1 hits rate limit: returns cached report + refreshAfter > 0 without new CLI call.
	repLimited, err := g.cockpitQuotasWithRefresh(t.Context(), c, grantSwitch, true)
	if err != nil || repLimited.RefreshAfter <= 0 || mockCLI.refreshCalls.Load() != 1 {
		t.Fatalf("cockpit refresh cooldown not enforced: %+v err=%v calls=%d", repLimited, err, mockCLI.refreshCalls.Load())
	}
	// After cooldown elapses, refresh=1 invokes CLI again.
	time.Sleep(90 * time.Millisecond)
	repAgain, err := g.cockpitQuotasWithRefresh(t.Context(), c, grantSwitch, true)
	if err != nil || repAgain.RefreshAfter != 0 || mockCLI.refreshCalls.Load() != 2 {
		t.Fatalf("cockpit refresh after cooldown failed: %+v err=%v calls=%d", repAgain, err, mockCLI.refreshCalls.Load())
	}
}

func TestDualEngineAccountSwitchSafetyAndAtomicRebind(t *testing.T) {
	acctOld := desktopAccount{Type: "chatgpt", Email: "old@example.test", ID: "ws-old"}
	acctNew := desktopAccount{Type: "chatgpt", Email: "new@example.test", ID: "ws-new"}

	setupGateway := func(t *testing.T) (*gateway, string, string, access) {
		t.Helper()
		g := &gateway{
			dir:     t.TempDir(),
			updated: time.Now(),
			last:    map[string]lastSync{},
			cached:  Overview{Connected: true, desktop: true, account: acctOld.key()},
		}
		g.issue()
		_, dev1, err := g.pair(g.offer.Code, "iphone-1")
		if err != nil {
			t.Fatal(err)
		}
		g.issue()
		_, dev2, err := g.pair(g.offer.Code, "iphone-2")
		if err != nil {
			t.Fatal(err)
		}
		return g, dev1, dev2, g.access(dev1)
	}

	t.Run("BlocksWhenActiveThreadRunning", func(t *testing.T) {
		g, dev1, _, grant1 := setupGateway(t)
		handle := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
			engine:    "native",
			sessionID: "sess-2",
			accountID: "ws-new",
		})
		switchedCalled := false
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
				case "thread/list":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
						"data": []wire{{"id": "t-busy", "status": wire{"type": "active"}}},
					}})
				case "accountSession/switch":
					switchedCalled = true
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
				}
			}
		})
		defer cleanup()
		c.watchingAccount = true

		if _, err := g.switchAccountWithRPC(c, dev1, grant1, action{Kind: "switchAccount", Entry: handle, RequestID: random(16)}); err != errChanged {
			t.Fatalf("expected errChanged with active thread, got %v", err)
		}
		if switchedCalled {
			t.Fatal("accountSession/switch was invoked while a thread was active")
		}
		if g.access(dev1).Account != acctOld.key() {
			t.Fatal("grant changed despite active-thread block")
		}
	})

	t.Run("NativeSilentSwitchAndAtomicRebind", func(t *testing.T) {
		g, dev1, dev2, grant1 := setupGateway(t)
		oldVersion1 := grant1.version()
		oldGrant2 := g.access(dev2)
		handle := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
			engine:    "native",
			sessionID: "sess-2",
			accountID: "ws-new",
		})

		currentAcct := acctOld
		var gotAllowBrowser any
		c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
			for {
				var req struct {
					ID     int
					Method string
					Params wire
				}
				if ws.ReadJSON(&req) != nil {
					return
				}
				switch req.Method {
				case "thread/list":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t-idle", "status": wire{"type": "idle"}}}}})
				case "account/read":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": currentAcct}})
				case "accountSession/switch":
					gotAllowBrowser = req.Params["allowBrowserLogin"]
					currentAcct = acctNew
					// Emit account/updated BEFORE response to prove watchingAccount handling does not break confirmation.
					_ = ws.WriteJSON(wire{"method": "account/updated", "params": wire{}})
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"activeSessionId": "sess-2", "sessions": []wire{}}})
				}
			}
		})
		defer cleanup()
		c.watchingAccount = true
		g.cockpit.pollInterval = 5 * time.Millisecond

		res, err := g.switchAccountWithRPC(c, dev1, grant1, action{Kind: "switchAccount", Entry: handle, RequestID: random(16)})
		if err != nil {
			t.Fatalf("native switch failed: %v", err)
		}
		if gotAllowBrowser != false {
			t.Fatalf("allowBrowserLogin must be false, got %#v", gotAllowBrowser)
		}
		if res.Outcome != "switched" || res.GrantVersion == "" || res.GrantVersion == oldVersion1 {
			t.Fatalf("unexpected switch response: %+v (oldVersion=%q)", res, oldVersion1)
		}
		// All paired devices seamlessly follow the new desktop account on subsequent polls,
		// while the switch response immediately returns the updated GrantVersion.
		g.cached.account = acctNew.key()
		g.updated = time.Now()
		if got1 := g.access(dev1); got1.Account != acctNew.key() || got1.version() != res.GrantVersion {
			t.Fatalf("dev1 grant not updated for new account: %+v", got1)
		}
		if got2 := g.access(dev2); got2.Account != acctNew.key() || got2.version() == oldGrant2.version() {
			t.Fatalf("dev2 should also follow new active account with new version: got=%+v old=%+v", got2, oldGrant2)
		}
		// Reloading from peers.json preserves full access for the new active desktop account.
		reloaded, _, err := load(g.dir)
		if err != nil {
			t.Fatalf("reload gateway: %v", err)
		}
		reloaded.cached = Overview{Connected: true, desktop: true, account: acctNew.key()}
		reloaded.updated = time.Now()
		if reloaded.access(dev1).Account != acctNew.key() || reloaded.access(dev1).version() != res.GrantVersion {
			t.Fatalf("reloaded grant mismatch: access=%+v", reloaded.access(dev1))
		}
		// Old handle must be cleared after switch.
		if _, ok := g.cockpit.lookupSwitchHandle(acctOld.key(), handle); ok {
			t.Fatal("stale switch handle survived account switch")
		}
	})

	t.Run("NativeSwitchRejectsAuthURLBothCases", func(t *testing.T) {
		for name, payload := range map[string]wire{
			"snake_case": {"auth_url": "https://auth.example.test", "login_id": "login-1"},
			"camelCase":  {"authUrl": "https://auth.example.test", "loginId": "login-2"},
		} {
			t.Run(name, func(t *testing.T) {
				g, dev1, _, grant1 := setupGateway(t)
				handle := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
					engine:    "native",
					sessionID: "sess-sso",
					accountID: "ws-sso",
				})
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
						case "thread/list":
							_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
						case "account/read":
							_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acctOld}})
						case "accountSession/switch":
							_ = ws.WriteJSON(wire{"id": req.ID, "result": payload})
						}
					}
				})
				defer cleanup()
				c.watchingAccount = true

				if _, err := g.switchAccountWithRPC(c, dev1, grant1, action{Kind: "switchAccount", Entry: handle, RequestID: random(16)}); err != errChanged {
					t.Fatalf("expected errChanged on %s auth_url response, got %v", name, err)
				}
				if g.access(dev1) != grant1 {
					t.Fatal("grant was modified despite auth_url rejection")
				}
			})
		}
	})

	t.Run("CockpitSwitchPollsAndAtomicallyRebinds", func(t *testing.T) {
		g, dev1, dev2, grant1 := setupGateway(t)
		oldGrant2 := g.access(dev2)
		handle := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
			engine:    "cockpit",
			cockpitID: "backup-acct-42",
		})
		mockCLI := &mockRefreshCockpit{}
		g.cockpit.switcherFactory = func() cockpitSwitcher { return mockCLI }
		g.cockpit.pollInterval = 5 * time.Millisecond
		g.cockpit.pollTimeout = 300 * time.Millisecond

		var polls atomic.Int32
		g.cockpit.pollOverview = func() Overview {
			n := polls.Add(1)
			if n < 3 {
				// Desktop restarting: transiently offline or old account.
				return Overview{Connected: false}
			}
			return Overview{Connected: true, desktop: true, account: acctNew.key(), pid: 999}
		}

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
				case "thread/list":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t1", "status": wire{"type": "idle"}}}}})
				case "account/read":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acctOld}})
				}
			}
		})
		defer cleanup()
		c.watchingAccount = true

		res, err := g.switchAccountWithRPC(c, dev1, grant1, action{Kind: "switchAccount", Entry: handle, RequestID: random(16)})
		if err != nil {
			t.Fatalf("cockpit switch failed: %v", err)
		}
		if mockCLI.switchCalls.Load() != 1 || mockCLI.lastSwitchID != "backup-acct-42" {
			t.Fatalf("cockpit CLI switch not called properly: calls=%d id=%q", mockCLI.switchCalls.Load(), mockCLI.lastSwitchID)
		}
		if polls.Load() < 3 {
			t.Fatalf("expected polling until new desktop live, got %d polls", polls.Load())
		}
		if res.Outcome != "switched" || res.GrantVersion == "" || res.GrantVersion == grant1.version() {
			t.Fatalf("unexpected cockpit switch response: %+v", res)
		}
		// Simulate refreshed overview cache now reflecting the newly switched desktop account.
		g.cached = Overview{Connected: true, desktop: true, account: acctNew.key(), pid: 999}
		g.updated = time.Now()
		if g.access(dev1).Account != acctNew.key() || g.access(dev1).version() != res.GrantVersion || g.access(dev2).Account != acctNew.key() || g.access(dev2) == oldGrant2 {
			t.Fatalf("post-switch full access mismatch: dev1=%+v dev2=%+v", g.access(dev1), g.access(dev2))
		}
	})

	t.Run("CockpitSwitchFailureOrTimeoutDoesNotRebind", func(t *testing.T) {
		g, dev1, _, grant1 := setupGateway(t)
		handle := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
			engine:    "cockpit",
			cockpitID: "backup-fail",
		})
		mockCLI := &mockRefreshCockpit{switchErr: errors.New("cli failed")}
		g.cockpit.switcherFactory = func() cockpitSwitcher { return mockCLI }
		g.cockpit.pollInterval = 5 * time.Millisecond
		g.cockpit.pollTimeout = 40 * time.Millisecond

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
				case "thread/list":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				case "account/read":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acctOld}})
				}
			}
		})
		defer cleanup()

		if _, err := g.switchAccountWithRPC(c, dev1, grant1, action{Kind: "switchAccount", Entry: handle, RequestID: random(16)}); err != errDesktopUnavailable {
			t.Fatalf("expected errDesktopUnavailable on CLI failure, got %v", err)
		}
		if g.accessFor(dev1, acctOld.key()) != grant1 {
			t.Fatal("grant changed after failed Cockpit switch")
		}

		// Also verify timeout when CLI succeeds but desktop never arrives on new account.
		mockCLI.switchErr = nil
		g.cockpit.pollOverview = func() Overview {
			return Overview{Connected: true, desktop: true, account: acctOld.key()}
		}
		handle2 := g.cockpit.registerSwitchHandle(grant1.Account, switchTarget{
			engine:    "cockpit",
			cockpitID: "backup-timeout",
		})
		c2, cleanup2 := dialTestWS(t, func(ws *websocket.Conn) {
			for {
				var req struct {
					ID     int
					Method string
				}
				if ws.ReadJSON(&req) != nil {
					return
				}
				switch req.Method {
				case "thread/list":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				case "account/read":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acctOld}})
				}
			}
		})
		defer cleanup2()
		if _, err := g.switchAccountWithRPC(c2, dev1, grant1, action{Kind: "switchAccount", Entry: handle2, RequestID: random(16)}); err != errDesktopUnavailable {
			t.Fatalf("expected errDesktopUnavailable on poll timeout, got %v", err)
		}
		if g.accessFor(dev1, acctOld.key()) != grant1 {
			t.Fatal("grant changed after poll timeout")
		}
	})

	t.Run("SwitchAccountValidationAndAuthGates", func(t *testing.T) {
		if err := (action{Kind: "switchAccount", Entry: "short", RequestID: random(16)}).validate(); err == nil {
			t.Fatal("short switchHandle accepted")
		}
		if err := (action{Kind: "switchAccount", Entry: "bad handle with spaces!!", RequestID: random(16)}).validate(); err == nil {
			t.Fatal("invalid characters in switchHandle accepted")
		}
		g, dev1, _, grant1 := setupGateway(t)
		if _, err := g.switchAccountWithRPC(nil, dev1, access{Scope: "*", Account: grant1.Account, AccountSwitch: false}, action{Kind: "switchAccount", Entry: random(24)}); err != errDenied {
			t.Fatalf("expected errDenied without AccountSwitch grant, got %v", err)
		}
		if _, err := g.switchAccountWithRPC(nil, dev1, grant1, action{Kind: "switchAccount", Entry: random(24)}); err != errChanged {
			t.Fatalf("expected errChanged for unknown handle, got %v", err)
		}
	})
}
