package main

import (
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestChatStatusProjection(t *testing.T) {
	source := threadSummary{ID: "one", Name: "review", ForkedFromID: "private-parent"}
	source.Status.Type = "active"
	source.Status.ActiveFlags = []string{"waitingOnApproval", "waitingOnUserInput"}
	source.GitInfo.Branch = "topic/architecture"
	var state readReceipt
	state.FirstUnread = &struct{ Type string }{"turn"}
	row := source.listCard(nil, state)
	if row.State != "question" || !row.Active || !row.Unread || !row.Fork || row.Branch != "topic/architecture" {
		t.Fatal(row)
	}
	row.PendingQuestionIDs = []string{"pending"}
	original := []Chat{row}
	for _, a := range []access{{}, {Scope: "*", Workspace: true, Files: true}, {Account: "test", Scope: "other", Workspace: true, Files: true}} {
		v := visibleCards(original, a)
		if len(v) != 1 || v[0].Unread || v[0].Branch != "" || v[0].Fork || v[0].State != "" || v[0].PendingQuestionIDs != nil || !v[0].Active {
			t.Fatal("unrelated chat leaked metadata", v)
		}
	}
	if !reflect.DeepEqual(original[0], row) {
		t.Fatal("peer mutated cached overview")
	}
	a := access{Account: "test", Scope: "one"}
	if v := visibleCards(original, a)[0]; v.Branch != "" || !v.Unread || v.State != "question" {
		t.Fatal(v)
	}
	a.Files = true
	a.Workspace = true
	if v := visibleCards(original, a); !reflect.DeepEqual(v, original) {
		t.Fatal(v)
	}
	source.Status.ActiveFlags = []string{"waitingOnApproval"}
	if source.listCard(nil, readReceipt{}).State != "approval" {
		t.Fatal("approval missing")
	}
	source.Status.ActiveFlags = []string{"unrecognized"}
	if source.listCard(nil, readReceipt{}).State != "running" {
		t.Fatal("unexpected active flag")
	}
	for key, want := range map[string]string{"notLoaded": "", "systemError": "error", "idle": "idle", "future": ""} {
		source.Status.Type = key
		v := source.listCard(nil, readReceipt{})
		if v.State != want || v.Unread || v.Active {
			t.Fatal("bad inactive state", key, v)
		}
	}
	for _, b := range []string{"/Users/local/project", "C:\\repo", "branch\nsecond", "name\u202Ebranch", "git@example.invalid:org/name"} {
		source.GitInfo.Branch = b
		if source.listCard(nil, readReceipt{}).Branch != "" {
			t.Fatal("unsafe branch name", b)
		}
	}
	if v := visibleCards(nil, access{}); v == nil {
		t.Fatal("expected an empty array")
	}
}

func TestOrganizeChatDeleteMoveAndReadState(t *testing.T) {
	acct := desktopAccount{Email: "user@example.test"}
	grant := fullAccess(acct.key())
	g := gateway{peers: []device{{ID: "phone"}}}

	// Validate action rules
	if err := (action{Kind: "delete", Thread: "t1", RequestID: random(16)}).validate(); err != nil {
		t.Fatal("delete validate:", err)
	}
	if err := (action{Kind: "delete", Thread: "t1", Text: "extra", RequestID: random(16)}).validate(); err == nil {
		t.Fatal("delete should reject text")
	}
	if err := (action{Kind: "moveProject", Thread: "t1", Project: "p1", RequestID: random(16)}).validate(); err != nil {
		t.Fatal("moveProject validate:", err)
	}
	if err := (action{Kind: "moveProject", Thread: "t1", Project: "", RequestID: random(16)}).validate(); err != nil {
		t.Fatal("moveProject detach validate:", err)
	}
	if err := (action{Kind: "moveProject", Thread: "t1", Project: "p1", Text: "bad", RequestID: random(16)}).validate(); err == nil {
		t.Fatal("moveProject should reject text")
	}
	for _, kind := range []string{"markRead", "markUnread"} {
		if err := (action{Kind: kind, Thread: "t1", RequestID: random(16)}).validate(); err != nil {
			t.Fatal(kind, err)
		}
	}

	var calls []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID         string   `json:"threadId"`
					IncludedIDs      []string `json:"includedThreadIds"`
					Archived         bool     `json:"archived"`
					ProjectID        *string  `json:"projectId"`
					ExpectedRevision string   `json:"expectedRevision"`
					Operation        struct {
						Type string `json:"type"`
					} `json:"operation"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "project/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "proj-a", "name": "A"}}}})
			case "thread/list":
				tid := ""
				if len(req.Params.IncludedIDs) == 1 {
					tid = req.Params.IncludedIDs[0]
				}
				var data []wire
				readStates := wire{}
				if !req.Params.Archived && tid == "t-idle" {
					data = []wire{{"id": "t-idle", "status": wire{"type": "idle"}}}
					readStates["t-idle"] = wire{"revision": "rev-1", "firstUnread": wire{"type": "threadStart"}}
				} else if !req.Params.Archived && tid == "t-active" {
					data = []wire{{"id": "t-active", "status": wire{"type": "active"}}}
				} else if req.Params.Archived && tid == "t-arch" {
					data = []wire{{"id": "t-arch", "status": wire{"type": "notLoaded"}}}
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": data, "readStates": readStates}})
			case "thread/delete":
				calls = append(calls, "delete:"+req.Params.ThreadID)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			case "thread/metadata/update":
				pid := "<nil>"
				if req.Params.ProjectID != nil {
					pid = *req.Params.ProjectID
				}
				calls = append(calls, "move:"+req.Params.ThreadID+"->"+pid)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			case "thread/readState/update":
				calls = append(calls, "readState:"+req.Params.ThreadID+":"+req.Params.ExpectedRevision+":"+req.Params.Operation.Type)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"readState": wire{"revision": "rev-2"}}})
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := &rpc{ws: ws}

	// Active thread cannot be deleted
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "delete", Thread: "t-active"}); err != errChanged {
		t.Fatalf("expected errChanged deleting active thread, got %v", err)
	}
	// Idle thread deleted via thread/delete
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "delete", Thread: "t-idle"}); err != nil {
		t.Fatalf("delete idle failed: %v", err)
	}
	// Archived thread deleted via thread/delete (falls back to archived=true lookup)
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "delete", Thread: "t-arch"}); err != nil {
		t.Fatalf("delete archived failed: %v", err)
	}
	// Move to valid project & detach to standalone; unknown project rejected
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveProject", Thread: "t-idle", Project: "proj-a"}); err != nil {
		t.Fatalf("moveProject valid failed: %v", err)
	}
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveProject", Thread: "t-idle", Project: ""}); err != nil {
		t.Fatalf("moveProject detach failed: %v", err)
	}
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "moveProject", Thread: "t-idle", Project: "missing"}); err != errChanged {
		t.Fatalf("expected errChanged for unknown project, got %v", err)
	}
	// Mark read & unread using readStates revision
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "markRead", Thread: "t-idle"}); err != nil {
		t.Fatalf("markRead failed: %v", err)
	}
	if _, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "markUnread", Thread: "t-idle"}); err != nil {
		t.Fatalf("markUnread failed: %v", err)
	}
	// Marking an already-read thread (firstUnread == nil) is an idempotent no-op with zero write RPCs.
	if res, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "markRead", Thread: "t-active"}); err != nil || res.Thread != "t-active" {
		t.Fatalf("idempotent markRead on already-read thread failed: res=%+v err=%v", res, err)
	}
	want := []string{
		"delete:t-idle",
		"delete:t-arch",
		"move:t-idle->proj-a",
		"move:t-idle->",
		"readState:t-idle:rev-1:read",
		"readState:t-idle:rev-1:unread",
	}
	if !reflect.DeepEqual(calls, want) {
		t.Fatalf("unexpected RPC sequence:\n got: %v\nwant: %v", calls, want)
	}
}

func TestOrganizeChatRename(t *testing.T) {
	acct := desktopAccount{Email: "user@example.test"}
	grant := fullAccess(acct.key())
	g := gateway{peers: []device{{ID: "phone"}}}

	if err := (action{Kind: "rename", Thread: "t1", Text: "  New Title  ", RequestID: random(16)}).validate(); err != nil {
		t.Fatalf("valid rename rejected: %v", err)
	}
	if err := (action{Kind: "rename", Thread: "t1", Text: "   ", RequestID: random(16)}).validate(); err == nil {
		t.Fatal("blank rename should be rejected")
	}
	if err := (action{Kind: "rename", Thread: "t1", Text: "ok", Project: "p1", RequestID: random(16)}).validate(); err == nil {
		t.Fatal("rename with project should be rejected")
	}
	if err := (action{Kind: "rename", Thread: "t1", Text: strings.Repeat("a", 513), RequestID: random(16)}).validate(); err == nil {
		t.Fatal("overlong rename should be rejected")
	}

	var calls []string
	flakyAttempts := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		upgrader := websocket.Upgrader{}
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID    string   `json:"threadId"`
					Name        string   `json:"name"`
					IncludedIDs []string `json:"includedThreadIds"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": wire{"email": acct.Email}}})
			case "thread/list":
				tid := ""
				if len(req.Params.IncludedIDs) == 1 {
					tid = req.Params.IncludedIDs[0]
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": tid, "status": wire{"type": "notLoaded"}}}}})
			case "thread/name/set":
				calls = append(calls, req.Params.ThreadID+"="+req.Params.Name)
				if req.Params.ThreadID == "t-retry" && flakyAttempts == 0 {
					flakyAttempts++
					_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32000, "message": "rollout file is empty"}})
					continue
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			}
		}
	}))
	defer server.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(server.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := &rpc{ws: ws}

	if res, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "rename", Thread: "t-1", Text: "  Refined Title  "}); err != nil || res.Thread != "t-1" {
		t.Fatalf("rename failed: res=%+v err=%v", res, err)
	}
	if res, err := g.organizeChatWithRPC(c, "phone", grant, action{Kind: "rename", Thread: "t-retry", Text: "Retry Title"}); err != nil || res.Thread != "t-retry" {
		t.Fatalf("retryable rename failed: res=%+v err=%v", res, err)
	}
	want := []string{
		"t-1=Refined Title",
		"t-retry=Retry Title",
		"t-retry=Retry Title",
	}
	if !reflect.DeepEqual(calls, want) {
		t.Fatalf("unexpected rename RPCs:\n got: %v\nwant: %v", calls, want)
	}
}
