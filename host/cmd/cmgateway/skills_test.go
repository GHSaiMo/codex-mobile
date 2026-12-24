package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestPersonalSkillPermissions(t *testing.T) {
	user := skill{Name: "build", Path: fixturePath("/workspace/personal/build/SKILL.md"), Scope: "user", Enabled: true}
	req := action{Kind: "disableSkill", RequestID: random(16), Thread: "one", Entry: user.key(), Version: user.revision()}
	if req.validate() != nil {
		t.Fatal("invalid request")
	}
	for _, s := range []skill{
		{Path: user.Path, Scope: "repo"}, {Path: user.Path, Scope: "system"}, {Path: user.Path, Scope: "admin"},
		{Path: user.Path, Scope: "user", PluginID: "other"}, {Path: "relative/SKILL.md", Scope: "user"},
	} {
		if s.revision() != "" {
			t.Errorf("offered configuration for %v", s.Scope)
		}
	}
	for _, a := range []access{{Account: "owner", Scope: "*", Files: true, Goals: true}, {Account: "owner", Scope: "one", SkillAdmin: true}} {
		g := gateway{peers: []device{{ID: "p", Access: a}}}
		if _, err := g.mutate("p", a, req); err != errDenied {
			t.Errorf("unexpected permission %v", err)
		}
	}
	req.Text = user.Path
	if req.validate() != errInput {
		t.Fatal("accepted a path")
	}
	req.Text = ""
	req.Skills = []string{user.key()}
	if req.validate() != errInput {
		t.Fatal("accepted unrelated skill input")
	}
}

func TestSkillConfigurationReadback(t *testing.T) {
	for _, tc := range []string{"ok", "stale", "lostGrant", "unconfirmed"} {
		t.Run(tc, func(t *testing.T) {
			s := skill{Name: "build", Path: fixturePath("/workspace/personal/build/SKILL.md"), Scope: "user", Enabled: true}
			input := action{Kind: "disableSkill", RequestID: random(16), Entry: s.key(), Version: s.revision()}
			a := access{Account: digest([]byte("\x00user@example.org\x00\x00")), Scope: "*", SkillAdmin: true}
			g := gateway{peers: []device{{ID: "mobile", Access: a}}}
			if tc == "lostGrant" {
				g.peers[0].Access.SkillAdmin = false
			}
			if tc == "stale" {
				s.Description = "updated"
			}
			writes := make(chan struct{}, 2)
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				ws, err := up.Upgrade(w, r, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer ws.Close()
				for {
					var req struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					var result wire
					switch req.Method {
					case "skills/list":
						if req.Params["forceReload"] != true {
							t.Error("stale catalog")
						}
						result = wire{"data": []wire{{"skills": []skill{s}}}}
					case "account/read":
						result = wire{"account": wire{"email": "user@example.org"}}
					case "skills/config/write":
						if len(req.Params) != 2 || req.Params["path"] != s.Path || req.Params["enabled"] != false {
							t.Error("wrong target")
						}
						writes <- struct{}{}
						if tc != "unconfirmed" {
							s.Enabled = false
						}
						result = wire{"effectiveEnabled": false}
					default:
						t.Error("unexpected", req.Method)
						return
					}
					if err := ws.WriteJSON(wire{"id": req.ID, "result": result}); err != nil {
						return
					}
				}
			}))
			defer srv.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer ws.Close()
			_, err = g.updateSkill(&rpc{ws: ws}, "mobile", a, input)
			if (err == nil) != (tc == "ok") {
				t.Errorf("wrong result %v", err)
			}
			want := 0
			if tc == "ok" || tc == "unconfirmed" {
				want = 1
			}
			if len(writes) != want {
				t.Errorf("writes %d, want %d", len(writes), want)
			}
		})
	}
}
