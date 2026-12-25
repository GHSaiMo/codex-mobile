package main

import (
	"context"
	"encoding/json"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestPermissionGrantAndActions(t *testing.T) {
	req := action{Kind: "start", Thread: "chat", Text: "example", RequestID: random(16),
		Permission: &permissionChange{Mode: "full", Version: strings.Repeat("v", 64)}}
	if req.validate() != nil {
		t.Fatal("valid change")
	}
	for _, a := range []access{
		{Account: "a", Scope: "*", Review: true, PatchApproval: true},
		{Account: "a", Scope: "*", PermissionModes: true},
		{Account: "a", Scope: "*", FullAccess: true},
		{Account: "a", Scope: "chat", PermissionModes: true, FullAccess: true},
	} {
		g := gateway{peers: []device{{ID: "phone", Access: a}}}
		if _, err := g.mutate("phone", a, req); err != errDenied {
			t.Fatal("unexpected permission", err)
		}
	}
	for _, kind := range []string{"steer", "interrupt", "enqueue", "rename", "fork", "compact", "moveQueuedUp", "review", "schedule", "goal", "skill"} {
		bad := req
		bad.Kind = kind
		if bad.validatePermission() != errInput {
			t.Fatal(kind)
		}
	}
	for _, mode := range []string{"", ":danger-full-access", "custom", "Full", "never"} {
		req.Permission.Mode = mode
		if req.validate() != errInput {
			t.Fatal(mode)
		}
	}
	req.Permission = &permissionChange{Mode: "readOnly"}
	if req.validate() != errInput {
		t.Fatal("unversioned change")
	}
}

func TestPermissionProjection(t *testing.T) {
	for _, p := range permissionPresets {
		var n notification
		raw, _ := json.Marshal(wire{"method": "thread/settings/updated", "params": wire{
			"threadId": "c", "threadSettings": wire{"cwd": "private directory", "approvalPolicy": p.policy,
				"activePermissionProfile": wire{"id": p.profile}, "approvalsReviewer": "private"}}})
		if json.Unmarshal(raw, &n) != nil {
			t.Fatal("decode")
		}
		e := n.event("c")
		v, _ := json.Marshal(e)
		if e["settings"].(wire)["permission"] != p.mode || strings.Contains(string(v), "private") || strings.Contains(string(v), p.profile) {
			t.Fatal(string(v))
		}
	}
	s := permissionSettings{ActivePermissionProfile: json.RawMessage(`{"id":"private-custom","extends":":workspace"}`), ApprovalPolicy: json.RawMessage(`"on-request"`)}
	if s.currentPermission() != "custom" {
		t.Fatal("custom profile mapped to built-in")
	}
	s.ActivePermissionProfile = json.RawMessage("null")
	s.Sandbox = json.RawMessage(`{"type":"readOnly","networkAccess":false}`)
	if s.currentPermission() != "readOnly" {
		t.Fatal("legacy read only")
	}
	s.Sandbox = json.RawMessage(`{"type":"readOnly","networkAccess":true}`)
	if s.currentPermission() != "custom" {
		t.Fatal("custom network policy hidden")
	}
	s.Sandbox = nil
	for _, tc := range []struct{ profile, sandbox, want string }{
		{`{"id":":read-only"}`, `{"type":"dangerFullAccess"}`, "custom"},
		{`{"id":":workspace"}`, `{"type":"workspaceWrite","networkAccess":true}`, "custom"},
		{`{"id":"personal","extends":":workspace"}`, `{"type":"workspaceWrite"}`, "custom"},
		{`{}`, `{"type":"readOnly"}`, "custom"},
		{`null`, `{"type":"workspaceWrite","excludeSlashTmp":true}`, "custom"},
		{`null`, `{"type":"workspaceWrite","writableRoots":["extra"]}`, "custom"},
		{`null`, `{"type":"externalSandbox","networkAccess":"enabled"}`, "custom"},
		{`{"id":":workspace"}`, `{"type":"workspaceWrite","writableRoots":["project"]}`, "workspace"},
		{`null`, `{"type":"workspaceWrite"}`, "workspace"},
	} {
		s.ActivePermissionProfile = json.RawMessage(tc.profile)
		s.SandboxPolicy = json.RawMessage(tc.sandbox)
		if got := s.currentPermission(); got != tc.want {
			t.Errorf("%s + %s = %s, want %s", tc.profile, tc.sandbox, got, tc.want)
		}
	}
}

func TestPermissionCatalog(t *testing.T) {
	for _, scenario := range []string{"limited", "full", "blockedProfile", "restrictedPolicy", "cycle", "duplicate", "failure", "missing"} {
		t.Run(scenario, func(t *testing.T) {
			call := func(method string, params, result any) error {
				switch method {
				case "configRequirements/read":
					if scenario == "missing" {
						return nil
					}
					if scenario == "restrictedPolicy" {
						return json.Unmarshal([]byte(`{"requirements":{"allowedApprovalPolicies":["on-request",{"granular":{}}]}}`), result)
					}
					return json.Unmarshal([]byte(`{"requirements":null}`), result)
				case "permissionProfile/list":
					if params.(wire)["cwd"] != "root" {
						t.Fatal("unscoped lookup")
					}
					if scenario == "failure" {
						return errRPC
					}
					if params.(wire)["cursor"] == nil {
						return json.Unmarshal([]byte(`{"data":[{"id":":workspace","allowed":true},{"id":"custom","allowed":true}],"nextCursor":"next"}`), result)
					}
					switch scenario {
					case "cycle":
						return json.Unmarshal([]byte(`{"data":[],"nextCursor":"next"}`), result)
					case "duplicate":
						return json.Unmarshal([]byte(`{"data":[{"id":":workspace","allowed":false}]}`), result)
					}
					b, _ := json.Marshal(wire{"data": []wire{{"id": ":danger-full-access", "allowed": scenario != "blockedProfile"}, {"id": ":read-only", "allowed": true}}})
					return json.Unmarshal(b, result)
				}
				t.Fatal(method)
				return nil
			}
			opts, err := permissionChoices(call, "root", scenario != "limited")
			switch scenario {
			case "cycle", "duplicate", "failure", "missing":
				if err == nil || len(opts) > 0 {
					t.Fatal("partial catalog", opts, err)
				}
			default:
				want := []string{"readOnly", "workspace"}
				if scenario == "full" {
					want = append(want, "full")
				}
				if err != nil || !slices.Equal(want, opts) {
					t.Fatal(opts, err)
				}
			}
		})
	}
}

// Exercise the same preview, grant/queue checks and submission as the phone.
// Only the App Server side is synthetic. There must be no separate policy write.
func TestPermissionSubmission(t *testing.T) {
	for _, scenario := range []string{"start", "standalone", "create", "inherit", "stale", "wrongTarget", "revoked", "restricted", "busy", "queue", "settingsChanged", "otherAccount", "oldDesktop",
		"newBusy", "newQueued", "newUnsupported", "standaloneStale", "missingQueue", "incompleteTurns", "unknownStatus", "movedTurn", "changedRoots"} {
		t.Run(scenario, func(t *testing.T) {
			home := t.TempDir()
			t.Setenv("HOME", home)
			t.Setenv("USERPROFILE", home)
			account := desktopAccount{Email: "example@example.test"}
			a := access{Account: account.key(), Scope: "*", PermissionModes: true, FullAccess: true, Binding: "first"}
			g := gateway{peers: []device{{ID: "phone", Access: a}}}
			req := action{Kind: "start", Thread: "chat", Turn: "old", RequestID: random(16), Text: "hello"}
			switch scenario {
			case "standalone", "standaloneStale", "newBusy", "newQueued", "newUnsupported":
				req.Kind, req.Thread, req.Turn = "standalone", "", ""
			case "create":
				req.Kind, req.Thread, req.Turn, req.Project = "create", "", "", "project"
			}
			success := slices.Contains([]string{"start", "standalone", "create", "inherit"}, scenario)
			withOwnerProbe(t, func(ws *websocket.Conn) {
				resumes, lists := 0, 0
				for {
					var q struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&q) != nil {
						return
					}
					var result any
					switch q.Method {
					case "thread/resume":
						resumes++
						settings := wire{"thread": wire{"id": "chat"}, "cwd": home, "approvalPolicy": "on-request", "activePermissionProfile": wire{"id": ":read-only"}}
						if scenario == "stale" && resumes > 1 {
							settings["approvalPolicy"] = "never"
						}
						if scenario == "changedRoots" && resumes > 1 {
							settings["runtimeWorkspaceRoots"] = []string{home}
						}
						if scenario == "oldDesktop" {
							delete(settings, "activePermissionProfile")
						}
						result = settings
					case "project/list":
						result = wire{"data": []wire{{"id": "project", "roots": []wire{{"path": home}}}}}
					case "thread/start":
						if (!success && !strings.HasPrefix(scenario, "new")) || q.Params["permissions"] != nil || q.Params["approvalPolicy"] != nil {
							t.Error("unexpected early override")
						}
						status := "idle"
						if scenario == "newBusy" {
							status = "active"
						}
						created := wire{"thread": wire{"id": "chat", "status": wire{"type": status}, "turns": []wire{}}, "cwd": q.Params["cwd"], "activePermissionProfile": nil, "approvalPolicy": "on-request"}
						if scenario == "newUnsupported" {
							delete(created, "activePermissionProfile")
						}
						result = created
					case "configRequirements/read":
						result = wire{"requirements": nil}
					case "permissionProfile/list":
						lists++
						if (req.Kind != "standalone" || lists > 1) && q.Params["cwd"] == nil {
							t.Error("missing project check")
						}
						result = wire{"data": []wire{{"id": ":workspace", "allowed": true}, {"id": ":read-only", "allowed": true}, {"id": ":danger-full-access", "allowed": lists == 1 || scenario != "restricted"}}}
					case "thread/queue/list":
						result = wire{"data": []wire{}}
						if scenario == "missingQueue" {
							result = wire{}
						}
						if scenario == "queue" || scenario == "newQueued" {
							result = wire{"data": []wire{{"id": "job", "input": []wire{{"type": "text", "text": "pending"}}}}}
						}
					case "account/read":
						who := account
						if scenario == "otherAccount" {
							who.ID = "other"
						}
						result = wire{"account": who}
					case "thread/turns/list":
						if scenario == "revoked" {
							g.mu.Lock()
							g.peers[0].Access.FullAccess = false
							g.mu.Unlock()
						}
						if scenario == "settingsChanged" {
							ws.WriteJSON(wire{"method": "thread/settings/updated", "params": wire{"threadId": "chat"}})
						}
						status := "completed"
						if scenario == "busy" {
							status = "inProgress"
						}
						if scenario == "unknownStatus" {
							status = "pending"
						}
						id := "old"
						if scenario == "movedTurn" {
							id = "other"
						}
						result = wire{"data": []wire{{"id": id, "status": status}}}
						if scenario == "incompleteTurns" {
							result = wire{}
						}
					case "turn/start":
						if !success || q.Params["threadId"] != "chat" || q.Params["sandboxPolicy"] != nil || q.Params["approvalsReviewer"] != nil {
							t.Error("wrong destination or policy")
						}
						if scenario == "inherit" {
							if q.Params["permissions"] != nil || q.Params["approvalPolicy"] != nil {
								t.Error("changed inherited permissions")
							}
						} else if q.Params["permissions"] != ":danger-full-access" || q.Params["approvalPolicy"] != "never" {
							t.Error("wrong preset")
						}
						result = wire{"turn": wire{"id": "new"}}
					default:
						t.Errorf("unexpected RPC %s", q.Method)
						return
					}
					if ws.WriteJSON(wire{"id": q.ID, "result": result}) != nil || q.Method == "turn/start" {
						return
					}
				}
			}, func(c *rpc) {
				if scenario != "inherit" {
					preview, err := c.previewPermissions(a, req.Thread, req.Project)
					if scenario == "oldDesktop" {
						if err == nil {
							t.Fatal("missing profile capability")
						}
						return
					}
					if err != nil || !slices.Contains(preview.Choices, "full") {
						t.Fatal(preview, err)
					}
					req.Permission = &permissionChange{Mode: "full", Version: preview.Version}
					if scenario == "wrongTarget" || scenario == "standaloneStale" {
						req.Permission.Version = strings.Repeat("0", 64)
					}
				}
				if req.validate() != nil {
					t.Fatal("invalid fixture")
				}
				input, _ := req.input(nil)
				receipt, err := g.submit(c, "phone", a, req, input)
				if success && (err != nil || receipt.Turn != "new" || receipt.Thread != "chat") {
					t.Fatal(receipt, err)
				}
				if !success && err == nil {
					t.Fatal("unsafe submission")
				}
				if scenario == "standaloneStale" {
					dirs, err := os.ReadDir(standalonePath(home))
					if err != nil || len(dirs) != 0 {
						t.Fatal("empty draft left on disk", err)
					}
				}
			})
		})
	}
}

func TestPermissionGrantsAreOptIn(t *testing.T) {
	var old device
	if json.Unmarshal([]byte(`{"Access":{"Scope":"*","Review":true,"Changes":true,"PatchApproval":true}}`), &old) != nil || old.Access.PermissionModes || old.Access.FullAccess {
		t.Fatal("legacy grant expanded")
	}
	g := gateway{peers: []device{{ID: "phone"}}, dir: t.TempDir(), updated: time.Now(), cached: Overview{desktop: true, account: "user"}}
	for _, grant := range []access{{Scope: "*", FullAccess: true}, {Scope: "*", PermissionModes: true, FullAccess: true}, {Scope: "*", PermissionModes: true}, {}} {
		if err := g.grantAccess("phone", grant); err != nil {
			t.Fatal(err)
		}
		loaded, _, err := load(g.dir)
		if err != nil {
			t.Fatal(err)
		}
		got := loaded.access("phone")
		if got.PermissionModes != grant.PermissionModes || got.FullAccess != (grant.PermissionModes && grant.FullAccess) || got.Review {
			t.Fatal("incorrect saved permissions", got)
		}
	}
}

// Use the actual local panel form, including the two independent opt-ins.
// Removing and restoring the grants must invalidate the earlier preview.
func TestPermissionPanelRegrant(t *testing.T) {
	g := gateway{dir: t.TempDir(), admin: random(16), cached: Overview{desktop: true, account: "user"}, updated: time.Now(), last: map[string]lastSync{}}
	g.issue()
	token, id, err := g.pair(g.offer.Code, "test")
	if err != nil {
		t.Fatal(err)
	}
	saveGrant := func(switchMode, full bool) access {
		t.Helper()
		fields := url.Values{"action": {"access"}, "scope": {"*"}, "review": {"once"}, "id": {id}}
		if switchMode {
			fields.Set("permissions", "switch")
		}
		if full {
			fields.Set("fullAccess", "allow")
		}
		local := &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: 8000}
		r := httptest.NewRequest("POST", "http://"+local.String()+"/"+g.admin, strings.NewReader(fields.Encode()))
		r.Header.Set("Content-Type", "application/x-www-form-urlencoded")
		w := httptest.NewRecorder()
		g.control(w, r.WithContext(context.WithValue(r.Context(), http.LocalAddrContextKey, local)))
		a := g.access(id)
		if w.Code != http.StatusSeeOther || !a.Review || a.PermissionModes != switchMode || a.FullAccess != (switchMode && full) {
			t.Fatal("wrong grant", w.Code)
		}
		var fragment strings.Builder
		if err := panel.Execute(&fragment, wire{"Peers": g.peers, "Account": a.Account, "Shared": true, "Last": g.last}); err != nil {
			t.Fatal(err)
		}
		for key, expected := range map[string]bool{"permissions": a.PermissionModes, "fullAccess": a.FullAccess} {
			_, after, ok := strings.Cut(fragment.String(), "name="+key+" ")
			input, _, _ := strings.Cut(after, ">")
			if !ok || strings.Contains(input, "checked") != expected {
				t.Fatal("panel", key)
			}
		}
		return a
	}
	saveGrant(false, true)
	first := saveGrant(true, true)
	if saveGrant(true, true) != first {
		t.Fatal("saving identical grants discarded the revision")
	}
	for _, keepMode := range []bool{true, false} {
		saveGrant(keepMode, false)
		renewed := saveGrant(true, true)
		if renewed.version() == first.version() {
			t.Fatal("old selection revived")
		}
		r := httptest.NewRequest("POST", "https://gateway/v1/action", strings.NewReader("{}"))
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-Modex-Grant", first.version())
		r.RemoteAddr = "127.0.0.1:8000"
		w := httptest.NewRecorder()
		g.mobile(w, r)
		if w.Code != http.StatusConflict {
			t.Fatal("stale request reached action validation", w.Code)
		}
		first = renewed
	}
}
