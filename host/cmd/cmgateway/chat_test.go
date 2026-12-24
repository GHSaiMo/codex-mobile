package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestConversationPermissions(t *testing.T) {
	g := gateway{last: make(map[string]lastSync), dir: t.TempDir(), updated: time.Now(), cached: Overview{desktop: true, account: "owner", Chats: []Chat{{ID: "one"}, {ID: "two"}}}}
	g.issue()
	tok, id, e := g.pair(g.offer.Code, "phone")
	if e != nil {
		t.Fatal(e)
	}
	check := func(path string, want int) {
		t.Helper()
		r := httptest.NewRequest("GET", "https://gateway/v1/"+path, nil)
		r.RemoteAddr = "127.0.0.1:10002"
		r.Header.Set("Authorization", "Bearer "+tok)
		w := httptest.NewRecorder()
		g.mobile(w, r)
		if want == 503 && w.Body.Len() != 0 {
			t.Fatal("unavailable desktop leaked data")
		}
		if w.Code != want {
			t.Fatalf("%s: got %d, want %d", path, w.Code, want)
		}
	}
	check("history?thread=one", 403)
	check("outline?thread=one", 403)
	if g.setAccess(id, "missing") == nil {
		t.Fatal("unknown thread allowed")
	}
	if err := g.setAccess(id, "one"); err != nil {
		t.Fatal(err)
	}
	scoped := g.access(id)
	if !scoped.permits("one") || scoped.permits("") || scoped.permits("two") {
		t.Fatal("thread access scope")
	}
	live := g.cached
	for _, offline := range []Overview{{}, {desktop: true}, {Connected: true, account: "owner"}} {
		g.cached = offline
		check("state", 503)
		check("events?thread=one", 503)
		check("history?thread=one", 503)
		check("events?thread=two", 403)
	}
	g.cached = live
	if g.access(id) != scoped {
		t.Fatal("lost grant on reconnect")
	}
	check("state", 200)
	check("history?thread=two", 403)
	check("outline?thread=two", 403)
	if _, err := g.mutate(id, scoped, action{Kind: "standalone", Text: "Hi", RequestID: random(16)}); err != errDenied {
		t.Fatal("standalone requires all conversations", err)
	}
	check("changes?thread=one", 403)
	if scoped.Goals || scoped.Review || scoped.Changes {
		t.Fatal("implicit grant")
	}
	if err := g.grantAccess(id, access{Scope: "one", Changes: true}); err != nil || !g.access(id).Changes || g.access(id).Review {
		t.Fatal("separate read access")
	}
	check("changes?thread=two", 403)
	if err := g.grantAccess(id, access{Scope: "one", Review: true}); err != nil || !g.access(id).Review || g.access(id).Changes {
		t.Fatal("separate review access")
	}
	if err := g.setAccess(id, "one"); err != nil || g.access(id) != scoped {
		t.Fatal("revocation")
	}
	check("library?kind=skills", 403)
	check("events?thread=two", 403)
	request := action{Kind: "start", Text: "test", Thread: "two", RequestID: random(16)}
	if _, e := g.mutate(id, scoped, request); e != errDenied {
		t.Fatal(e)
	}
	if err := g.setAccess(id, "*"); err != nil {
		t.Fatal(err)
	}
	if !g.access(id).permits("") {
		t.Fatal("missing library access")
	}
	g.cached.account = "someone else"
	check("events?thread=one", 403)
	check("library?kind=skills", 403)
	if err := g.setAccess(id, ""); err != nil {
		t.Fatal(err)
	}
	check("history?thread=one", 403)
	check("outline?thread=one", 403)
	if err := g.revoke(id); err != nil {
		t.Fatal(err)
	}
	check("history?thread=one", 401)
}
func TestMutationTurnGuard(t *testing.T) {
	one := rawTurn{ID: "one", Status: "inProgress"}
	done := rawTurn{ID: "one", Status: "completed"}
	two := rawTurn{ID: "two", Status: "inProgress"}
	for _, kind := range []string{"interrupt", "steer", "start"} {
		a := action{Kind: kind, Thread: "chat", Turn: "one", Text: "go", RequestID: random(16)}
		if kind == "interrupt" {
			a.Text = ""
		}
		if a.validate() != nil || a.check(two) != errChanged {
			t.Fatal(kind)
		}
		if (a.check(one) == nil) != (kind != "start") || (a.check(done) == nil) != (kind == "start") {
			t.Fatal("incorrect transition", kind)
		}
		if kind != "start" {
			a.Model = "another"
			if a.validate() != errInput {
				t.Fatal("unexpected override")
			}
			a.Model = ""
			a.Turn = ""
			if a.validate() != errInput {
				t.Fatal("unbound mutation")
			}
		}
	}
	for _, invalid := range []action{{Kind: "create", Text: "go"}, {Kind: "start", Thread: "a", Text: " "}, {Kind: "arbitrary", Thread: "a", Text: "go"}} {
		invalid.RequestID = random(16)
		if invalid.validate() != errInput {
			t.Fatal("accepted invalid input", invalid.Kind)
		}
	}
	var g gateway
	if !g.claim("key") || g.claim("key") {
		t.Fatal("mutation replay")
	}
	g.requests["expired"] = time.Now().Add(-time.Second)
	if !g.claim("expired") {
		t.Fatal("expired nonce")
	}
}
func TestPublicNotifications(t *testing.T) {
	var n notification
	n.Method = "item/agentMessage/delta"
	n.Params.ThreadID = "a"
	n.Params.TurnID = "t"
	n.Params.ItemID = "i"
	n.Params.Delta = "partial"
	if n.event("b") != nil || n.event("a")["kind"] != "delta" {
		t.Fatal("delta scope")
	}
	n.Method = "item/reasoning/textDelta"
	if n.event("a") != nil {
		t.Fatal("reasoning leaked")
	}
	n.Method = "item/completed"
	for _, raw := range []string{
		`{"type":"functionCallOutput","id":"a","output":"private"}`,
		`{"type":"commandExecution","id":"b","command":"private","aggregatedOutput":"private"}`,
		`{"type":"mcpToolCall","id":"c","arguments":"private","result":"private","server":"one","tool":"two"}`,
		`{"type":"userMessage","id":"d","content":[{"type":"localImage","path":"private"},{"type":"text","text":"public"}]}`,
	} {
		n.Params.Item = json.RawMessage(raw)
		out, _ := json.Marshal(n.event("a"))
		if strings.Contains(string(out), "private") {
			t.Fatal("tool data forwarded")
		}
	}
}

func TestHistoryAcrossRPC(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		var req struct {
			ID     int
			Method string
			Params struct {
				ThreadID, Cursor, ItemsView, SortDirection string
				DeferImages                                bool
			}
		}
		if ws.ReadJSON(&req) != nil || req.Method != "thread/turns/list" || req.Params.ThreadID != "chat" || req.Params.Cursor != "page" || req.Params.ItemsView != "full" || req.Params.SortDirection != "desc" || !req.Params.DeferImages {
			t.Error("history request")
			return
		}
		ws.WriteJSON(wire{"method": "thread/status/changed", "params": wire{}})
		ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "later", "status": "interrupted"}, {"id": "earlier", "items": []wire{{"type": "userMessage", "id": "q", "content": []wire{{"type": "text", "text": "hello"}}}}}}, "nextCursor": "next"}})
	}))
	defer s.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	h, err := c.history("chat", "page")
	if err != nil || h.Cursor != "next" || len(h.Turns) != 2 || h.Turns[0].ID != "earlier" || h.Turns[1].Status != "interrupted" || len(h.Turns[0].Items) != 1 || h.Turns[0].Items[0].Text != "hello" {
		t.Fatal(h, err)
	}
}
