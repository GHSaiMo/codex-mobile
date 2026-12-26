package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestAccountReadAPIKeyAndCustomProviders(t *testing.T) {
	boolPtr := func(v bool) *bool { return &v }

	cases := []struct {
		name           string
		raw            string
		wantNonEmpty   bool
		wantNonChatGPT bool
	}{
		{
			name:           "chatgpt with email",
			raw:            `{"account":{"type":"chatgpt","email":"dev@example.test","workspaceName":"Team"},"userId":"u-1","requiresOpenaiAuth":true}`,
			wantNonEmpty:   true,
			wantNonChatGPT: false,
		},
		{
			name:           "chatgpt without email but with userId",
			raw:            `{"account":{"type":"chatgpt","email":null},"userId":"u-no-email","requiresOpenaiAuth":true}`,
			wantNonEmpty:   true,
			wantNonChatGPT: false,
		},
		{
			name:           "openai apiKey login",
			raw:            `{"account":{"type":"apiKey"},"userId":null,"requiresOpenaiAuth":true}`,
			wantNonEmpty:   true,
			wantNonChatGPT: true,
		},
		{
			name:           "amazonBedrock login",
			raw:            `{"account":{"type":"amazonBedrock","usesCodexManagedCredentials":true},"userId":null,"requiresOpenaiAuth":true}`,
			wantNonEmpty:   true,
			wantNonChatGPT: true,
		},
		{
			name:           "gcp login",
			raw:            `{"account":{"type":"gcp"},"userId":null,"requiresOpenaiAuth":true}`,
			wantNonEmpty:   true,
			wantNonChatGPT: true,
		},
		{
			name:           "custom provider requiresOpenaiAuth=false",
			raw:            `{"account":null,"userId":null,"requiresOpenaiAuth":false}`,
			wantNonEmpty:   true,
			wantNonChatGPT: true,
		},
		{
			name:           "logged out default openai provider",
			raw:            `{"account":null,"userId":null,"requiresOpenaiAuth":true}`,
			wantNonEmpty:   false,
			wantNonChatGPT: false,
		},
		{
			name:           "legacy empty account without requiresOpenaiAuth",
			raw:            `{"account":{}}`,
			wantNonEmpty:   false,
			wantNonChatGPT: false,
		},
	}

	keys := map[string]string{}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			var reply accountReadReply
			if err := json.Unmarshal([]byte(tc.raw), &reply); err != nil {
				t.Fatalf("unmarshal: %v", err)
			}
			id := reply.identity()
			k := id.key()
			if (k != "") != tc.wantNonEmpty {
				t.Fatalf("key()=%q wantNonEmpty=%v (identity=%+v)", k, tc.wantNonEmpty, id)
			}
			if id.isNonChatGPT() != tc.wantNonChatGPT {
				t.Fatalf("isNonChatGPT()=%v want=%v (identity=%+v)", id.isNonChatGPT(), tc.wantNonChatGPT, id)
			}
			if k != "" {
				if prev, dup := keys[k]; dup {
					t.Fatalf("key collision between %q and %q", prev, tc.name)
				}
				keys[k] = tc.name
			}
		})
	}

	// Verify exact legacy hash preservation for email-based ChatGPT accounts.
	reply := accountReadReply{
		Account:            &desktopAccount{Type: "chatgpt", Email: "a@example.test", WorkspaceName: "ws", ID: "one"},
		RequiresOpenaiAuth: boolPtr(true),
	}
	wantLegacy := digest([]byte("chatgpt\x00a@example.test\x00ws\x00one"))
	if got := reply.identity().key(); got != wantLegacy {
		t.Fatalf("legacy ChatGPT key mismatch: got %q want %q", got, wantLegacy)
	}
}

func TestAPIKeyQuotaAndUsageGracefulFallback(t *testing.T) {
	for _, tc := range []struct {
		name      string
		acctReply wire
		wantOK    bool
	}{
		{
			name:      "apiKey mode returns graceful API summary and empty usage",
			acctReply: wire{"account": wire{"type": "apiKey"}, "requiresOpenaiAuth": true},
			wantOK:    true,
		},
		{
			name:      "custom provider mode returns graceful API summary and empty usage",
			acctReply: wire{"account": nil, "requiresOpenaiAuth": false},
			wantOK:    true,
		},
		{
			name:      "chatgpt account still propagates RPC errors",
			acctReply: wire{"account": wire{"type": "chatgpt", "email": "user@example.test"}, "requiresOpenaiAuth": true},
			wantOK:    false,
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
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
						_ = ws.WriteJSON(wire{"id": req.ID, "result": tc.acctReply})
					case "account/rateLimits/read":
						_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32600, "message": "chatgpt authentication required to read rate limits"}})
					case "account/usage/read":
						_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32600, "message": "chatgpt authentication required to read token usage"}})
					}
				}
			})
			defer cleanup()

			q, err := c.currentQuota()
			if tc.wantOK {
				if err != nil {
					t.Fatalf("currentQuota() unexpected err: %v", err)
				}
				if q.Plan != "api" || q.Primary != nil || q.Secondary != nil || q.Updated == 0 {
					t.Fatalf("unexpected API quota fallback: %+v", q)
				}
			} else if err == nil {
				t.Fatalf("expected error for chatgpt RPC failure, got %+v", q)
			}

			u, err := c.usageHistory(fullAccess("any-acct"))
			if tc.wantOK {
				if err != nil {
					t.Fatalf("usageHistory() unexpected err: %v", err)
				}
				if u.Days == nil || len(u.Days) != 0 {
					t.Fatalf("expected empty usage history, got %+v", u)
				}
			} else if err == nil {
				t.Fatalf("expected error for chatgpt usage RPC failure, got %+v", u)
			}
		})
	}
}

func TestDefaultFullAccessMigrationAndSeamlessAccountSwitch(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}

	// Simulate a legacy peers.json written by an older version with empty Access (overview-only)
	// and neither FullAccess nor Restricted fields.
	tok := random(32)
	legacyID := "legacy-phone-1"
	legacyPeers := []map[string]any{
		{
			"ID":      legacyID,
			"Name":    "Old iPhone",
			"Digest":  digest([]byte(tok)),
			"Access":  map[string]any{},
			"Created": time.Now().UTC().Format(time.RFC3339),
		},
	}
	raw, _ := json.Marshal(legacyPeers)
	if err := os.WriteFile(filepath.Join(stateDir(dir), "peers.json"), raw, 0600); err != nil {
		t.Fatal(err)
	}

	// Reloading upgrades legacy unrestricted pairings to default full access.
	g, _, err = load(dir)
	if err != nil {
		t.Fatal(err)
	}
	apiKeyAcct := desktopAccount{Type: "apiKey"}.key()
	chatgptAcct := desktopAccount{Type: "chatgpt", Email: "u@example.test"}.key()
	g.updated = time.Now()
	g.cached = Overview{
		Host:      "MyMac",
		Connected: true,
		desktop:   true,
		account:   apiKeyAcct,
		Projects:  []Project{{ID: "p1", Name: "Demo"}},
		Chats:     []Chat{{ID: "t1", Title: "API Chat"}},
	}

	fetchState := func() (int, Overview) {
		r := httptest.NewRequest(http.MethodGet, "https://gateway/v1/state", nil)
		r.RemoteAddr = "127.0.0.1:41234"
		r.Header.Set("Authorization", "Bearer "+tok)
		w := httptest.NewRecorder()
		g.mobile(w, r)
		var ov Overview
		if w.Code == 200 {
			if err := json.Unmarshal(w.Body.Bytes(), &ov); err != nil {
				t.Fatalf("unmarshal state: %v", err)
			}
		}
		return w.Code, ov
	}

	code, ov := fetchState()
	if code != 200 || ov.AccountChanged || ov.Scope != "*" || ov.GrantVersion == "" {
		t.Fatalf("legacy device under API key failed: code=%d ov=%+v", code, ov)
	}
	if !ov.Review || !ov.Changes || !ov.PatchApproval || !ov.Goals || !ov.Files || !ov.Workspace ||
		!ov.SkillAdmin || !ov.MCPAdmin || !ov.MCPDetails || !ov.TurnSpeed || !ov.CockpitQuotas ||
		!ov.AccountSwitch || !ov.ResetCredit || !ov.UsageHistory || !ov.PluginLifecycle ||
		!ov.PluginAdmin || !ov.Compact || !ov.MemoryAdmin || !ov.Schedules || !ov.ScheduleAdmin ||
		!ov.TerminalCommands || !ov.TerminalStop {
		t.Fatalf("expected all 22 capability flags enabled by default: %+v", ov)
	}
	vAPI := ov.GrantVersion

	// Switching desktop from API key to ChatGPT must NOT lock out the device,
	// while still changing GrantVersion so stale requests get 409 Conflict.
	g.cached.account = chatgptAcct
	staleReq := httptest.NewRequest(http.MethodPost, "https://gateway/v1/action", http.NoBody)
	staleReq.RemoteAddr = "127.0.0.1:41234"
	staleReq.Header.Set("Authorization", "Bearer "+tok)
	staleReq.Header.Set("X-Modex-Grant", vAPI)
	staleRec := httptest.NewRecorder()
	g.mobile(staleRec, staleReq)
	if staleRec.Code != http.StatusConflict {
		t.Fatalf("stale X-Modex-Grant across account switch got %d, want 409", staleRec.Code)
	}

	code, ov2 := fetchState()
	if code != 200 || ov2.AccountChanged || ov2.Scope != "*" || ov2.GrantVersion == "" || ov2.GrantVersion == vAPI {
		t.Fatalf("expected seamless switch with fresh GrantVersion: code=%d ov=%+v prev=%q", code, ov2, vAPI)
	}

	// Desktop offline returns 503 rather than resetting client scope to overview-only.
	g.cached = Overview{Host: "MyMac"}
	if code, _ := fetchState(); code != http.StatusServiceUnavailable {
		t.Fatalf("offline desktop got %d, want 503", code)
	}
}
