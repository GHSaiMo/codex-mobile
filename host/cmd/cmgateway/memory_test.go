package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestMemoryInputAndGrants(t *testing.T) {
	req := action{Kind: "inheritMemory", Entry: "feature", RequestID: random(16), Version: digest([]byte("revision"))}
	for _, k := range []string{"enableMemory", "disableMemory", "inheritMemory"} {
		for _, e := range []string{"feature", "use", "generate"} {
			a := req
			a.Entry = e
			a.Kind = k
			if a.validate() != nil {
				t.Fatal(e, k)
			}
		}
	}
	for _, edit := range []func(*action){
		func(a *action) { a.Entry = "memories.use_memories" },
		func(a *action) { a.Entry = "mcp_servers.x.enabled" },
		func(a *action) { a.Kind = "resetMemory" },
		func(a *action) { a.Version = "" },
		func(a *action) { a.Text = "1" },
		func(a *action) { a.Thread = "chat" },
		func(a *action) { a.Schedule = &suggestion{} },
		func(a *action) { a.Reply = &reviewReply{} },
		func(a *action) { a.Goal = &goalChange{} },
		func(a *action) { a.Skills = []string{"inject"} },
	} {
		a := req
		edit(&a)
		if a.validate() != errInput {
			t.Fatalf("unexpected request accepted %+v", a)
		}
	}
	for _, a := range []access{{Scope: "*", Account: "test"}, {Scope: "one", Account: "test", MemoryAdmin: true}, {Scope: "*", MemoryAdmin: true}} {
		g := gateway{peers: []device{{ID: "p", Access: a}}}
		if _, err := g.mutate("p", a, req); err != errDenied {
			t.Fatal("missing grant")
		}
	}
}

func TestMemoryConfigRoundTrip(t *testing.T) {
	for _, variant := range []string{"readOnly", "save", "inherit", "changed", "conflict", "override", "badReadback", "badVersion", "noIndex", "noPrefs", "duplicate", "unversioned", "revoke"} {
		t.Run(variant, func(t *testing.T) {
			written := make(chan struct{}, 2)
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				ws, err := up.Upgrade(w, r, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer ws.Close()
				saved := false
				for {
					var req struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					msg := wire{"id": req.ID}
					switch req.Method {
					case "account/read":
						msg["result"] = wire{"account": wire{"email": "test"}}
					case "memory/status":
						msg["result"] = wire{"v2Ready": true, "v2ConsolidatedThreads": 3, "unrelated": "sensitive"}
						if variant == "noIndex" {
							msg["error"] = wire{"code": -1}
						}
					case "config/read":
						if req.Params["includeLayers"] != true || req.Params["excludeOrigins"] != true {
							t.Error("wrong config read")
						}
						version := "sensitive-version"
						if variant == "unversioned" {
							version = ""
						}
						usage := wire{"use_memories": false}
						if saved {
							version = "sensitive-new"
							if variant == "inherit" {
								delete(usage, "use_memories")
							} else if variant != "badReadback" {
								usage["use_memories"] = true
							}
						}
						cfg := wire{"features": wire{"memories": false}, "memories": usage, "instructions": "sensitive"}
						layer := wire{"name": wire{"type": "user", "file": "sensitive-path"}, "version": version, "config": cfg}
						layers := []wire{layer}
						if variant == "duplicate" {
							layers = append(layers, layer)
						}
						msg["result"] = wire{"config": cfg, "layers": layers}
						if variant == "noPrefs" {
							msg["error"] = wire{"code": -1}
						}
					case "config/value/write":
						select {
						case written <- struct{}{}:
						default:
							t.Error("write repeated")
						}
						value, ok := req.Params["value"]
						if !ok || len(req.Params) != 4 || req.Params["keyPath"] != "memories.use_memories" || req.Params["expectedVersion"] != "sensitive-version" || req.Params["mergeStrategy"] != "replace" || (variant == "inherit" && value != nil) || (variant != "inherit" && value != true) {
							t.Error("unexpected parameters", req.Params)
						}
						result := wire{"status": "ok", "version": "sensitive-new"}
						if variant == "conflict" {
							msg["error"] = wire{"data": wire{"config_write_error_code": "configVersionConflict"}}
						}
						if variant == "override" {
							result["overriddenMetadata"] = wire{"value": "other"}
						}
						if variant == "badVersion" {
							result["version"] = "different"
						}
						msg["result"] = result
						saved = true
					default:
						t.Error("unexpected request", req.Method)
						return
					}
					if ws.WriteJSON(msg) != nil {
						return
					}
				}
			}))
			defer s.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer ws.Close()
			c := rpc{ws: ws}
			a := access{Scope: "*", Account: c.accountKey(), MemoryAdmin: variant != "readOnly"}
			rows, err := c.memoryRows(a)
			if err != nil || len(rows) != 1 {
				t.Fatal(err)
			}
			row := rows[0]
			serialized, _ := json.Marshal(rows)
			if strings.Contains(string(serialized), "sensitive") {
				t.Fatal("private settings disclosed")
			}
			if variant != "noIndex" && (!row.Enabled || *row.Memory.Count != 3) {
				t.Fatal("readiness")
			}
			if variant != "duplicate" && variant != "noPrefs" && (*row.Memory.User.Feature || row.Memory.User.Generate != nil) {
				t.Fatal("user preference")
			}
			switch variant {
			case "readOnly", "noIndex", "noPrefs", "duplicate", "unversioned":
				if row.Version != "" {
					t.Fatal("edit granted without metadata")
				}
				return
			}
			req := action{Kind: "enableMemory", RequestID: random(16), Entry: "use", Version: row.Version}
			if variant == "inherit" {
				req.Kind = "inheritMemory"
			}
			if variant == "changed" {
				req.Version = digest([]byte("old"))
			}
			g := gateway{peers: []device{{ID: "p", Access: a}}}
			if variant == "revoke" {
				g.peers[0].Access.MemoryAdmin = false
			}
			_, err = g.updateMemory(&c, "p", a, req)
			wantWrites := 1
			switch variant {
			case "changed", "revoke":
				wantWrites = 0
				if err != errChanged && err != errDenied {
					t.Error("stale or revoked", err)
				}
			case "conflict":
				if err != errChanged {
					t.Error("missing CAS conflict", err)
				}
			case "save", "inherit":
				if err != nil {
					t.Error(err)
				}
			default:
				if err == nil {
					t.Error("unconfirmed state accepted")
				}
			}
			if len(written) != wantWrites {
				t.Error("wrong number of writes")
			}
		})
	}
}
