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

func TestAccountChangeClearsOverview(t *testing.T) {
	owner := desktopAccount{Type: "chatgpt", Email: "a@example.test", WorkspaceName: "ws", ID: "one"}
	if owner.key() != digest([]byte("chatgpt\x00a@example.test\x00ws\x00one")) ||
		(desktopAccount{}).key() != "" {
		t.Fatal("account key changed across an upgrade")
	}
	other := owner
	other.ID = "two"
	g := gateway{last: make(map[string]lastSync), dir: t.TempDir(), updated: time.Now()}
	g.cached = Overview{Connected: true, desktop: true, account: owner.key(), Chats: []Chat{{ID: "test"}}}
	g.issue()
	token, id, err := g.pair(g.offer.Code, "phone")
	if err != nil {
		t.Fatal(err)
	}
	state := func() Overview {
		t.Helper()
		r := httptest.NewRequest("GET", "https://gateway/v1/state", nil)
		r.RemoteAddr = "127.0.0.1:10002"
		r.Header.Set("Authorization", "Bearer "+token)
		res := httptest.NewRecorder()
		g.mobile(res, r)
		var s Overview
		if res.Code != 200 || json.Unmarshal(res.Body.Bytes(), &s) != nil || s.Chats == nil || s.Projects == nil {
			t.Fatal("incompatible snapshot", res.Code)
		}
		return s
	}
	for _, scope := range []string{"test", "*"} {
		if err := g.grantAccess(id, access{Scope: scope, CockpitQuotas: true, TurnSpeed: true}); err != nil {
			t.Fatal(err)
		}
		grant := g.access(id)
		g.cached.account = other.key()
		g.cached.Projects = []Project{{ID: "other", Name: "private project"}}
		g.cached.Chats = []Chat{{ID: "other", Title: "private title"}}
		g.cached.Cursor = "private cursor"
		g.cached.ProjectsPartial = true
		s := state()
		if !s.AccountChanged || s.Scope != "" || s.Connected || s.Cursor != "" || s.CockpitQuotas || s.TurnSpeed ||
			s.ProjectsPartial || len(s.Chats) != 0 || len(s.Projects) != 0 || g.access(id) != grant {
			t.Fatal("data or capabilities exposed after account change")
		}
		g.cached = Overview{Connected: true, desktop: true, account: owner.key(), Projects: []Project{}, Chats: []Chat{{ID: "test"}}}
		s = state()
		if s.AccountChanged || !s.Connected || s.Scope != scope || len(s.Chats) != 1 ||
			s.CockpitQuotas != (scope == "*") || s.TurnSpeed != (scope == "*") {
			t.Fatal("did not restore original scope")
		}
	}
}

func TestRepeatedScopeAfterRebinding(t *testing.T) {
	g := gateway{dir: t.TempDir(), updated: time.Now(), last: map[string]lastSync{},
		cached: Overview{Connected: true, desktop: true, account: "owner-A"}}
	g.issue()
	token, id, err := g.pair(g.offer.Code, "private-test")
	if err != nil {
		t.Fatal(err)
	}
	get := func(path, method, version string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, "https://gateway/v1/"+path, strings.NewReader("{}"))
		r.Header.Set("Authorization", "Bearer "+token)
		r.Header.Set("X-Modex-Grant", version)
		r.RemoteAddr = "127.0.0.1:12036"
		w := httptest.NewRecorder()
		g.mobile(w, r)
		return w
	}
	version := func() string {
		t.Helper()
		w := get("state", "GET", "")
		var s Overview
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &s) != nil || s.GrantVersion == "" || s.Scope != "*" || strings.Contains(w.Body.String(), "owner-") {
			t.Fatal("missing or identifying version")
		}
		return s.GrantVersion
	}
	if err = g.setAccess(id, "*"); err != nil {
		t.Fatal(err)
	}
	first := version()
	if err = g.grantAccess(id, access{Scope: "*", CockpitQuotas: true}); err != nil || version() != first {
		t.Fatal("same owner lost the binding")
	}
	// A simulated restart must keep the revision stable.
	other, _, err := load(g.dir)
	if err != nil || other.access(id).version() != first {
		t.Fatal("lost version on restart", err)
	}
	g.cached.account = "owner-B"
	if err = g.grantAccess(id, access{Scope: "*", CockpitQuotas: true}); err != nil {
		t.Fatal(err)
	}
	next := version()
	if first == next || next == "legacy" {
		t.Fatal("reused another owner's token")
	}
	for _, path := range []string{"action", "threads", "events?thread=example"} {
		method := "GET"
		if path == "action" {
			method = "POST"
		}
		w := get(path, method, first)
		if w.Code != 409 || w.Body.Len() != 0 {
			t.Fatal("stale request reached another owner", path, w.Code)
		}
	}
	// Matching and legacy clients must still pass ordinary input validation.
	for _, v := range []string{next, ""} {
		if w := get("action", "POST", v); w.Code != 400 {
			t.Fatal("incorrect precondition result", w.Code)
		}
	}
	if err = g.setAccess(id, ""); err != nil || g.access(id).version() != "" {
		t.Fatal("grant version survived removal")
	}
	if (access{Account: "owner", Scope: "*"}).version() != "legacy" {
		t.Fatal("existing grant incompatible")
	}
}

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
	// Newly paired devices default to full access (Multigravity parity).
	if def := g.access(id); def.Scope != "*" || !def.Review || !def.Workspace || !def.AccountSwitch {
		t.Fatalf("expected default full access after pair, got %+v", def)
	}
	// Explicitly restricting to overview-only blocks conversation endpoints with 403.
	if err := g.setAccess(id, ""); err != nil {
		t.Fatal(err)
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
	for _, method := range []string{"item/reasoning/textDelta", "item/reasoning/summaryTextDelta"} {
		n.Method = method
		evt := n.event("a")
		item, ok := evt["item"].(entry)
		if evt == nil || evt["kind"] != "delta" || !ok || item.Role != "reasoning" || item.Text != "partial" {
			t.Fatalf("%s: unexpected event %+v", method, evt)
		}
	}
	n.Method = "item/commandExecution/outputDelta"
	if n.event("a") != nil {
		t.Fatal("command output delta leaked without grant")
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

func TestDisplayActivitySummaries(t *testing.T) {
	cases := []struct {
		raw  string
		want string
	}{
		{`{"type":"imageView","id":"i1","path":"/private/secret/shot.png"}`, "查看图像"},
		{`{"type":"imageGeneration","id":"i2","savedPath":"/private/out.png","status":"completed"}`, "生成图像"},
		{`{"type":"sleep","id":"i3","durationMs":1500}`, "等待"},
		{`{"type":"commandExecution","id":"c1","command":"cat /private","commandActions":[{"type":"read","path":"/private"}]}`, "读取文件"},
		{`{"type":"commandExecution","id":"c2","command":"ls /private","commandActions":[{"type":"listFiles","path":"/private"}]}`, "浏览目录"},
		{`{"type":"commandExecution","id":"c3","command":"rg secret","commandActions":[{"type":"search","query":"secret"}]}`, "搜索代码"},
		{`{"type":"commandExecution","id":"c4","command":"mix","commandActions":[{"type":"read"},{"type":"search"}]}`, "运行命令"},
	}
	for _, tc := range cases {
		e, ok := display(json.RawMessage(tc.raw), "t1")
		if !ok || e.Role != "activity" || e.Text != tc.want {
			t.Fatalf("raw=%s got=(%v,%+v) want=%q", tc.raw, ok, e, tc.want)
		}
		out, _ := json.Marshal(e)
		if strings.Contains(string(out), "private") || strings.Contains(string(out), "secret") {
			t.Fatalf("leaked private detail: %s", out)
		}
	}
}

func TestDisplayUserMessageTrimsTrailingBlankLines(t *testing.T) {
	raw := `{"type":"userMessage","id":"u1","content":[{"type":"text","text":"看看 readme\n\n"},{"type":"text","text":"   \n"}]}`
	e, ok := display(json.RawMessage(raw), "t1")
	if !ok || e.Role != "user" || e.Text != "看看 readme" {
		t.Fatalf("got=(%v,%q) want=(true,%q)", ok, e.Text, "看看 readme")
	}
}

func TestCheckThreadVisibleBridgesFreshThreadLag(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}.key()
	otherAcct := desktopAccount{Type: "chatgpt", Email: "other@example.test"}.key()

	makeRPC := func(t *testing.T, archived bool, accountEmail string) (*rpc, func()) {
		t.Helper()
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			up := websocket.Upgrader{}
			ws, err := up.Upgrade(w, r, nil)
			if err != nil {
				return
			}
			defer ws.Close()
			for {
				var req struct {
					Method string
					Params wire
					ID     int
				}
				if ws.ReadJSON(&req) != nil {
					return
				}
				switch req.Method {
				case "thread/list":
					ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				case "thread/read":
					ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": req.Params["threadId"], "archived": archived}}})
				case "account/read":
					ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": wire{"type": "chatgpt", "email": accountEmail}}})
				}
			}
		}))
		ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
		if err != nil {
			s.Close()
			t.Fatal(err)
		}
		return &rpc{ws: ws}, func() { ws.Close(); s.Close() }
	}

	g := &gateway{}
	fullGrant := access{Scope: "*", Account: acct}
	singleGrant := access{Scope: "fresh-1", Account: acct}

	// Unregistered thread must stay denied when thread/list returns empty.
	c1, close1 := makeRPC(t, false, "owner@example.test")
	defer close1()
	if err := g.checkThreadVisible(c1, fullGrant, "unknown-1"); err != errDenied {
		t.Fatalf("unknown thread got %v, want errDenied", err)
	}

	// Recently created thread under the same full-scope account bridges indexing lag.
	g.rememberThread("fresh-1", acct)
	if err := g.checkThreadVisible(c1, fullGrant, "fresh-1"); err != nil {
		t.Fatalf("fresh thread got %v, want nil", err)
	}

	// Single-thread scope or different account must remain denied.
	if err := g.checkThreadVisible(c1, singleGrant, "fresh-1"); err != errDenied {
		t.Fatalf("single scope got %v, want errDenied", err)
	}
	if err := g.checkThreadVisible(c1, access{Scope: "*", Account: otherAcct}, "fresh-1"); err != errDenied {
		t.Fatalf("other account got %v, want errDenied", err)
	}

	// Archived thread must be rejected even if remembered.
	c2, close2 := makeRPC(t, true, "owner@example.test")
	defer close2()
	if err := g.checkThreadVisible(c2, fullGrant, "fresh-1"); err != errDenied {
		t.Fatalf("archived thread got %v, want errDenied", err)
	}

	// Account switch on desktop must be rejected even if remembered.
	c3, close3 := makeRPC(t, false, "other@example.test")
	defer close3()
	if err := g.checkThreadVisible(c3, fullGrant, "fresh-1"); err != errDenied {
		t.Fatalf("switched account got %v, want errDenied", err)
	}

	// Forgetting a thread immediately revokes the temporary bridge.
	g.forgetThread("fresh-1")
	if err := g.checkThreadVisible(c1, fullGrant, "fresh-1"); err != errDenied {
		t.Fatalf("forgotten thread got %v, want errDenied", err)
	}
}
