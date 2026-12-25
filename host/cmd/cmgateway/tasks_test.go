package main

import (
	"encoding/json"
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestQueueVersionAndTurn(t *testing.T) {
	a := action{Kind: "enqueue", Thread: "one", Turn: "today", Text: "test", RequestID: random(16)}
	live := rawTurn{ID: "today", Status: "inProgress"}
	if a.validate() != nil || a.check(live) != nil || a.check(rawTurn{ID: "today", Status: "interrupted"}) == nil {
		t.Fatal("enqueue only during current turn")
	}
	a.Kind = "editQueued"
	a.Version = digest([]byte("original"))
	a.Entry = "first"
	q := pending{Items: []queuedMessage{{ID: a.Entry, Version: a.Version, Editable: true}}}
	if a.validate() != nil || !q.matches(a) {
		t.Fatal("editable message rejected")
	}
	q.Items[0].Editable = false
	if q.matches(a) {
		t.Fatal("destructive edit of rich input")
	}
	q.Items[0].Version = digest([]byte("changed"))
	a.Kind = "deleteQueued"
	a.Text = ""
	if q.matches(a) {
		t.Fatal("deleting a concurrent update")
	}
	a.Kind = "startQueued"
	if a.check(live) == nil {
		t.Fatal("starting a queued turn while active")
	}
}
func TestProposedSchedules(t *testing.T) {
	s := suggestion{Name: "Review", Frequency: "weekly", Hour: 9, Minute: 30, Weekday: 5, Interval: 2}
	if s.rule() != "FREQ=WEEKLY;BYDAY=FR;BYHOUR=9;BYMINUTE=30" {
		t.Fatal(s.rule())
	}
	s.Frequency = "hourly"
	if s.rule() != "FREQ=HOURLY;INTERVAL=2;BYMINUTE=30" {
		t.Fatal(s.rule())
	}
	s.Frequency = "weekly;BYMONTH=12"
	if s.rule() != "" {
		t.Fatal("rule injection")
	}
	s.Frequency = "weekdays"
	s.Hour = 24
	if s.rule() != "" {
		t.Fatal("invalid time")
	}
}
func TestPreviewOnly(t *testing.T) {
	// Exercise the exact protocol against a fake server. No scheduler is touched.
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, e := up.Upgrade(w, r, nil)
		if e != nil {
			t.Error(e)
			return
		}
		defer ws.Close()
		for _, method := range []string{"mcpServerStatus/list", "account/read", "mcpServer/tool/call"} {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID, Server, Tool string
					Arguments              map[string]any
				}
			}
			if ws.ReadJSON(&req) != nil || req.Method != method {
				t.Error("unexpected method", req.Method)
				return
			}
			var result any
			if method == "account/read" {
				result = wire{"account": wire{"email": "user@example.test"}}
			} else if method == "mcpServerStatus/list" {
				result = json.RawMessage(`{"data":[{"name":"codex_app","tools":{"automation_update":{"inputSchema":{"$defs":{"kind":{"const":"heartbeat"},"mode":{"enum":["create","suggested_create"]}}}}}}]}`)
			} else {
				p := req.Params
				if p.ThreadID != "one" || p.Server != "codex_app" || p.Tool != "automation_update" ||
					p.Arguments["mode"] != "suggested_create" || p.Arguments["destination"] != "thread" || p.Arguments["status"] != "PAUSED" || p.Arguments["targetThreadId"] != nil {
					t.Error("invalid proposal", p)
					return
				}
				result = wire{"isError": false, "content": []wire{{"type": "text", "text": "card"}}}
			}
			if ws.WriteJSON(wire{"id": req.ID, "result": result}) != nil {
				return
			}
		}
	}))
	defer s.Close()
	ws, _, e := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if e != nil {
		t.Fatal(e)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	grant := access{Scope: "*", Account: desktopAccount{Email: "user@example.test"}.key()}
	g := gateway{peers: []device{{ID: "device", Access: grant}}}
	a := action{Kind: "schedule", Thread: "one", RequestID: random(16), Text: "check", Schedule: &suggestion{Name: "Review", Frequency: "weekly", Weekday: 1, Interval: 1}}
	if a.validate() != nil {
		t.Fatal("schedule validation")
	}
	if _, e = g.propose(&c, "device", access{Scope: "one", Account: "owner"}, a); e != errDenied {
		t.Fatal("scoped proposal")
	}
	if _, e = g.propose(&c, "device", grant, a); e != nil {
		t.Fatal(e)
	}
}
func TestChatManagementRequiresFullAccess(t *testing.T) {
	grant := access{Scope: "one", Account: "owner"}
	g := gateway{peers: []device{{ID: "phone", Access: grant}}}
	for _, kind := range []string{"archive", "unarchive", "rename", "delete", "moveProject", "markRead", "markUnread"} {
		a := action{Kind: kind, Thread: "one", RequestID: random(16)}
		if kind == "rename" {
			a.Text = "new title"
		}
		if kind == "moveProject" {
			a.Project = "proj-1"
		}
		if _, e := g.mutate("phone", grant, a); e != errDenied {
			t.Fatal("scoped account management", kind, e)
		}
	}
}

func TestSkillSelection(t *testing.T) {
	available := []skill{{Name: "local", Path: "/private/skill.md", Enabled: true}, {Name: "disabled", Path: "/private/not-enabled.md"}}
	a := action{Kind: "steer", Text: "use skill", Turn: "running", Thread: "one", Skills: []string{available[0].key()}, RequestID: random(16)}
	input, e := a.input(available)
	if a.validate() != nil || e != nil || len(input) != 2 || input[1]["path"] != available[0].Path || input[1]["type"] != "skill" {
		t.Fatal("input mapping")
	}
	for _, keys := range [][]string{{available[0].Path}, {available[1].key()}, {available[0].key(), available[0].key()}} {
		a.Skills = keys
		if _, e = a.input(available); e != errChanged {
			t.Fatal("unresolved selection")
		}
	}
}
func TestBrowseFiltering(t *testing.T) {
	hit := threadSummary{ID: "one", Cwd: "/work/repo", Preview: "  subject\nbody text"}
	card := hit.card(nil)
	if card.Title != "subject" || card.Project != "" || card.ID != "one" {
		t.Fatal(card)
	}
	hit.Name = strings.Repeat("测", 60)
	if len([]rune(hit.card(nil).Title)) != 55 {
		t.Fatal("Unicode truncation")
	}
	// Reject overlong terms before connecting to the desktop.
	if _, e := new(rpc).browse(strings.Repeat("x", 513), "", false, nil); e != errInput {
		t.Fatal("long query")
	}
}
