package main

import (
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestGoalMutations(t *testing.T) {
	version := goalVersion(nil)
	b := int64(123)
	save := goalChange{Operation: "save", Objective: "review", Budget: &b, Version: version}
	args, err := save.parameters("thread", nil)
	if err != nil || args["status"] != "paused" || args["origin"] != "user" || args["threadId"] != "thread" {
		t.Fatal(args, err)
	}
	req := action{Thread: "thread", RequestID: random(16), Kind: "goal", Goal: &save}
	if req.validate() != nil {
		t.Fatal("save")
	}
	grant := access{Account: "a", Scope: "*"}
	g := gateway{peers: []device{{ID: "test"}}}
	if _, err = g.mutate("test", grant, req); err != errDenied {
		t.Fatal("goal permission missing")
	}
	req.Kind = "start"
	if req.validate() == nil {
		t.Fatal("appended to turn")
	}
	current := &objective{Objective: "review", TokenBudget: &b, Status: "paused"}
	if _, err = save.parameters("thread", current); err != errChanged {
		t.Fatal("stale draft")
	}
	for _, status := range []string{"paused", "active", "complete", "budgetLimited", "usageLimited", "blocked", "unknown"} {
		current.Status = status
		for _, op := range []string{"activate", "pause", "clear", "resume", "save"} {
			m := goalChange{Operation: op, Version: goalVersion(current)}
			if op == "save" {
				m.Objective = "other"
			}
			args, err = m.parameters("thread", current)
			resting := status == "paused" || status == "budgetLimited" || status == "blocked" || status == "usageLimited"
			valid := ((op == "activate" || op == "save") && resting) || (op == "clear" && (resting || status == "complete")) || (op == "pause" && status == "active")
			if (err == nil) != valid {
				t.Fatal(status, op, err)
			}
			if op == "activate" && valid && (args["status"] != "active" || len(args) != 3) {
				t.Fatal("changed goal on resume")
			}
		}
	}
	current.Status = "paused"
	current.TokensUsed = b
	activate := goalChange{Operation: "activate", Version: goalVersion(current)}
	if _, err = activate.parameters("thread", current); err == nil {
		t.Fatal("budget exhausted")
	}
	b = -1
	if save.valid() {
		t.Fatal("negative budget")
	}
}

func TestGoalDetailsDoNotResubscribe(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for _, method := range []string{"thread/goal/get", "thread/backgroundTerminals/list", "thread/goal/get", "thread/backgroundTerminals/list", "thread/goal/get", "account/read", "thread/goal/set"} {
			var call struct {
				ID     int
				Method string
				Params wire
			}
			if ws.ReadJSON(&call) != nil || call.Method != method || (method != "account/read" && call.Params["threadId"] != "t") {
				t.Error("unexpected operation", call.Method, method)
				return
			}
			payload := wire{"goal": nil}
			if method == "account/read" {
				payload = wire{"account": wire{"email": "user@example.test"}}
			}
			if method == "thread/goal/set" {
				if call.Params["origin"] != "user" || call.Params["status"] != "paused" || call.Params["objective"] != "saved" {
					t.Error("bad request")
				}
				payload["goal"] = wire{"threadId": "t", "status": "paused", "objective": "saved"}
			}
			ws.WriteJSON(wire{"id": call.ID, "result": payload})
		}
	}))
	defer s.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	a := access{Scope: "t", Account: desktopAccount{Email: "user@example.test"}.key()}
	out, err := c.details("t", a)
	if err != nil || out["goalVersion"] != nil {
		t.Fatal("read only")
	}
	a.Goals = true
	out, err = c.details("t", a)
	if err != nil || out["goalVersion"] != goalVersion(nil) {
		t.Fatal("version")
	}
	full := fullAccess(a.Account)
	g := gateway{peers: []device{{ID: "phone"}}}
	req := action{Thread: "t", RequestID: random(16), Kind: "goal", Goal: &goalChange{Version: goalVersion(nil), Operation: "save", Objective: "saved"}}
	if _, err = g.updateObjective(&c, "phone", full, req); err != nil {
		t.Fatal(err)
	}
}
