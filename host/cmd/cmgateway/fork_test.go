package main

import (
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestBranchScope(t *testing.T) {
	a := action{Kind: "fork", Thread: "parent", Turn: "selected", RequestID: random(16)}
	if a.validate() != nil {
		t.Fatal("rejected branch")
	}
	limited := access{Account: "owner", Scope: "parent"}
	g := gateway{peers: []device{{ID: "user", Access: limited}}}
	if _, e := g.mutate("user", limited, a); e != errDenied {
		t.Fatal("single-thread grant expanded")
	}
	a.Project = "other"
	if a.validate() != errInput {
		t.Fatal("project override")
	}
	a.Project = ""
	a.Turn = ""
	if a.validate() != errInput {
		t.Fatal("missing fork point")
	}
}
func TestForkThroughSelectedTurn(t *testing.T) {
	for _, tail := range []string{"selected", "later"} {
		t.Run(tail, func(t *testing.T) {
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				ws, err := up.Upgrade(w, r, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer ws.Close()
				for _, method := range []string{"thread/read", "account/read", "thread/fork", "thread/turns/list", "thread/list"} {
					var req struct {
						Method string
						Params wire
						ID     int
					}
					if ws.ReadJSON(&req) != nil || req.Method != method {
						t.Error("unexpected method", method)
						return
					}
					var payload wire
					switch method {
					case "account/read":
						payload = wire{"account": wire{"email": "user@example.test"}}
					case "thread/read":
						payload = wire{"thread": wire{"id": "parent", "cwd": fixturePath("/workspace")}}
					case "thread/fork":
						p := req.Params
						if len(p) != 5 || p["threadId"] != "parent" || p["cwd"] != fixturePath("/workspace") || p["lastTurnId"] != "selected" || p["deferGoalContinuation"] != true || p["excludeTurns"] != true {
							t.Error("invalid fork", p)
						}
						payload = wire{"thread": wire{"id": "child", "forkedFromId": "parent"}}
					case "thread/turns/list":
						if req.Params["threadId"] != "child" {
							t.Error("parent history")
						}
						payload = wire{"data": []wire{{"id": tail, "status": "completed"}}}
					default:
						payload = wire{"data": []wire{{"id": "child"}}}
					}
					ws.WriteJSON(wire{"id": req.ID, "result": payload})
					if method == "thread/turns/list" && tail != "selected" {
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
			grant := access{Account: desktopAccount{Email: "user@example.test"}.key(), Scope: "*"}
			g := gateway{peers: []device{{ID: "user", Access: grant}}}
			a := action{Kind: "fork", Thread: "parent", Turn: "selected"}
			result, err := g.fork(&rpc{ws: ws}, "user", grant, a)
			if tail == "selected" {
				if err != nil || result.Thread != "child" || result.Turn != "selected" {
					t.Fatal(err, result)
				}
			} else if err == nil {
				t.Fatal("accepted a fork that included later turns")
			}
		})
	}
}
