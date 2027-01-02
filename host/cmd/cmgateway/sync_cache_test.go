package main

import (
	"compress/gzip"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestFastRedactionMatchesReference(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)

	cases := []string{
		"",
		"normal stdout line 1\nline 2 without any secrets",
		"path inside " + home + "/work/file.py and /Users/otheruser/dev/a.go",
		"C:\\Users\\alice\\project\\secret.txt",
		"Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.signature123",
		"authorization=abcdef0123456789ABCDEF",
		"API_KEY=\"sk-proj-1234567890abcdef\"",
		"my_secret_token=superSecretValue12345",
		"password='p@ssword123' flag=true count=null",
		"ghp_1234567890abcdef123456 and AKIA1234567890ABCDEF",
		"before -----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA\n-----END RSA PRIVATE KEY----- after",
		"dangling -----BEGIN EC PRIVATE KEY-----\nMHcCAQEEI",
		"control\x00chars\r\nand\u200bbidi\ttab",
	}

	for i, tc := range cases {
		gotDetail := cleanToolDetail(tc, maxToolDetailBytes)
		gotOut := cleanToolOutput(tc, maxToolOutputBytes)
		if strings.Contains(gotDetail, "sk-proj-1234567890abcdef") ||
			strings.Contains(gotDetail, "superSecretValue12345") ||
			strings.Contains(gotDetail, "p@ssword123") ||
			strings.Contains(gotDetail, "MIIEowIBAAKCAQEA") ||
			strings.Contains(gotDetail, "MHcCAQEEI") ||
			strings.Contains(gotDetail, "ghp_1234567890abcdef123456") ||
			strings.Contains(gotDetail, "AKIA1234567890ABCDEF") ||
			strings.Contains(gotDetail, home) ||
			strings.Contains(gotDetail, "/Users/otheruser") ||
			strings.Contains(gotDetail, "C:\\Users\\alice") {
			t.Fatalf("case %d leaked secret/home in detail: %q", i, gotDetail)
		}
		if strings.Contains(gotOut, "sk-proj-1234567890abcdef") ||
			strings.Contains(gotOut, "superSecretValue12345") ||
			strings.Contains(gotOut, "p@ssword123") ||
			strings.Contains(gotOut, "MIIEowIBAAKCAQEA") ||
			strings.Contains(gotOut, "MHcCAQEEI") ||
			strings.Contains(gotOut, home) {
			t.Fatalf("case %d leaked secret/home in output: %q", i, gotOut)
		}
	}

	// Secret straddling maxToolOutputBytes boundary must still be redacted before final truncation.
	pad := strings.Repeat("a", maxToolOutputBytes-12) + " "
	boundary := pad + "sk-proj-9999888877776666 " + strings.Repeat("z", 10000)
	cleaned := cleanToolOutput(boundary, maxToolOutputBytes)
	if strings.Contains(cleaned, "sk-proj") || strings.Contains(cleaned, "9999") {
		t.Fatalf("boundary secret leaked: tail=%q", cleaned[len(cleaned)-32:])
	}
	if !strings.Contains(cleaned, "[REDACTED]") {
		t.Fatalf("expected [REDACTED] near boundary, got tail=%q", cleaned[len(cleaned)-32:])
	}
	tightPad := strings.Repeat("a", maxToolOutputBytes-5) + " "
	tightCleaned := cleanToolOutput(tightPad+"sk-proj-9999888877776666 "+strings.Repeat("z", 10000), maxToolOutputBytes)
	if strings.Contains(tightCleaned, "sk-p") || strings.Contains(tightCleaned, "9999") {
		t.Fatalf("tight boundary secret leaked: tail=%q", tightCleaned[len(tightCleaned)-20:])
	}
}

func TestWindowedHistoryAndDeferredOutputAndItemRead(t *testing.T) {
	fullGrant := access{Account: "acc1", Scope: "*"}
	limitedGrant := access{Account: "acc1", Scope: "t1"} // allowsCommandDetails() == false

	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
				Params map[string]any
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"itemsRevision": "REV-1",
						"nextCursor":    "older-turns-cur",
						"data": []wire{
							{
								"id": "turn-2", "status": "inProgress", "startedAt": 200,
								"items": []wire{
									{"id": "u2", "type": "userMessage", "content": []wire{{"type": "text", "text": "Build Nanjing"}}},
									{"id": "a2", "type": "agentMessage", "text": "Latest update"},
								},
							},
							{
								"id": "turn-1", "status": "completed", "startedAt": 100,
								"items": []wire{
									{"id": "u1", "type": "userMessage", "content": []wire{{"type": "text", "text": "First prompt"}}},
									{"id": "a1", "type": "agentMessage", "text": "First answer"},
								},
							},
						},
					},
				})
			case "thread/items/list":
				turnID, _ := req.Params["turnId"].(string)
				if turnID == "turn-2" {
					// Return descending newest items + nextCursor simulating a huge active turn.
					_ = ws.WriteJSON(wire{
						"id": req.ID,
						"result": wire{
							"nextCursor": "items-cur-2",
							"data": []wire{
								{
									"turnId": "turn-2", "outputDeferred": false,
									"item": wire{"id": "a2", "type": "agentMessage", "text": "Latest update"},
								},
								{
									"turnId": "turn-2", "outputDeferred": true,
									"item": wire{"id": "cmd-99", "type": "commandExecution", "status": "completed", "command": "echo ok", "aggregatedOutput": ""},
								},
							},
						},
					})
				} else {
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}, "nextCursor": ""}})
				}
			case "thread/items/read":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"data": []wire{
							{
								"turnId": "turn-2", "outputDeferred": false,
								"item": wire{"id": "cmd-99", "type": "commandExecution", "status": "completed", "command": "echo ok", "aggregatedOutput": "full output API_KEY=sk-proj-secret12345678"},
							},
						},
					},
				})
			}
		}
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := &rpc{ws: ws, pid: 42}

	h, err := c.historyWindowedFor("t1", fullGrant, 200)
	if err != nil {
		t.Fatal(err)
	}
	if h.ItemsRevision != "REV-1" || h.Cursor != "older-turns-cur" || len(h.Turns) != 2 {
		t.Fatalf("unexpected history header: %+v", h)
	}
	// Chronological order: turn-1 first (summary + HasMoreItems), turn-2 second (u2 prepended + cmd-99 deferred + a2).
	t1, t2 := h.Turns[0], h.Turns[1]
	if t1.ID != "turn-1" || !t1.HasMoreItems || len(t1.Items) != 2 {
		t.Fatalf("unexpected turn-1: %+v", t1)
	}
	if t2.ID != "turn-2" || !t2.HasMoreItems || t2.ItemsCursor != "items-cur-2" || len(t2.Items) != 3 {
		t.Fatalf("unexpected turn-2: %+v", t2)
	}
	if t2.Items[0].ID != "u2" || t2.Items[1].ID != "cmd-99" || !t2.Items[1].OutputDeferred || t2.Items[2].ID != "a2" {
		t.Fatalf("unexpected turn-2 items: %+v", t2.Items)
	}

	// Single-item lazy hydration redacts secrets for full grant and hides command output for limited grant.
	hydrated, err := c.readSingleItem("t1", "turn-2", "cmd-99", fullGrant)
	if err != nil {
		t.Fatal(err)
	}
	if hydrated.OutputDeferred || !strings.Contains(hydrated.ToolOutput, "[REDACTED]") || strings.Contains(hydrated.ToolOutput, "secret12345678") {
		t.Fatalf("unexpected hydrated item: %+v", hydrated)
	}
	limitedItem, err := c.readSingleItem("t1", "turn-2", "cmd-99", limitedGrant)
	if err != nil {
		t.Fatal(err)
	}
	if limitedItem.ToolOutput != "" || limitedItem.ToolDetail != "" || limitedItem.OutputDeferred {
		t.Fatalf("limited grant leaked command details: %+v", limitedItem)
	}
}

func TestEventsIncrementalSyncAndGrantIsolation(t *testing.T) {
	var turnsFullCalls atomic.Int32
	var itemsListCalls atomic.Int32
	var currentRev atomic.Value
	currentRev.Store("REV-A")
	var currentStatus atomic.Value
	currentStatus.Store("idle")

	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
				Params map[string]any
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			rev := currentRev.Load().(string)
			status := currentStatus.Load().(string)
			switch req.Method {
			case "collaborationMode/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"mode": "default"}, {"mode": "plan"}}}})
			case "thread/resume":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"thread":        wire{"id": "t1", "status": wire{"type": status}},
						"itemsRevision": rev,
						"model":         "gpt-6.3",
					},
				})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": wire{"type": "chatgpt", "email": "u@test", "id": "acc1"}}})
			case "thread/turns/list":
				view, _ := req.Params["itemsView"].(string)
				if view == "full" {
					turnsFullCalls.Add(1)
				}
				turnStatus := "completed"
				if status == "active" {
					turnStatus = "inProgress"
				}
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"itemsRevision": rev,
						"data": []wire{
							{
								"id": "turn-1", "status": turnStatus, "startedAt": 100,
								"items": []wire{
									{"id": "u1", "type": "userMessage", "content": []wire{{"type": "text", "text": "hello"}}},
									{"id": "a1", "type": "agentMessage", "text": "world"},
								},
							},
						},
					},
				})
			case "thread/items/read":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"data": []wire{
							{"turnId": "turn-1", "item": wire{"id": "a1", "type": "agentMessage", "text": "world"}},
						},
					},
				})
			case "thread/items/list":
				itemsListCalls.Add(1)
				if req.Params["sortDirection"] == "asc" {
					_ = ws.WriteJSON(wire{
						"id": req.ID,
						"result": wire{
							"data": []wire{
								{"turnId": "turn-1", "item": wire{"id": "a2", "type": "agentMessage", "text": "delta msg"}},
							},
						},
					})
				} else {
					_ = ws.WriteJSON(wire{
						"id": req.ID,
						"result": wire{
							"data": []wire{
								{"turnId": "turn-1", "item": wire{"id": "a1", "type": "agentMessage", "text": "world"}},
								{"turnId": "turn-1", "item": wire{"id": "u1", "type": "userMessage", "content": []wire{{"type": "text", "text": "hello"}}}},
							},
						},
					})
				}
			}
		}
	}))
	defer s.Close()

	accKey := (desktopAccount{Type: "chatgpt", Email: "u@test", ID: "acc1"}).key()
	g := &gateway{
		dir:     t.TempDir(),
		last:    map[string]lastSync{},
		updated: time.Now(),
		cached:  Overview{Connected: true, desktop: true, account: accKey},
		peers:   []device{{ID: "dev-full"}},
	}

	openOnce := func(devID, query string) map[string]any {
		t.Helper()
		ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
		if err != nil {
			t.Fatal(err)
		}
		c := &rpc{ws: ws, pid: 777}
		req := httptest.NewRequest("GET", "https://gateway/v1/events?"+query, nil)
		req.RemoteAddr = "127.0.0.1:12345"
		rec := httptest.NewRecorder()
		// Close upstream WS shortly after first frame so g.events exits cleanly.
		go func() {
			time.Sleep(40 * time.Millisecond)
			ws.Close()
		}()
		g.events(rec, req, c, devID, g.access(devID), "t1")
		line := strings.SplitN(strings.TrimSpace(rec.Body.String()), "\n", 2)[0]
		var evt map[string]any
		if err := json.Unmarshal([]byte(line), &evt); err != nil {
			t.Fatalf("bad event %q: %v", rec.Body.String(), err)
		}
		return evt
	}

	// 1. Cold open with itemWindow=200 -> returns windowed snapshot with grant-scoped itemsRevision.
	e1 := openOnce("dev-full", "thread=t1&itemWindow=200")
	if e1["kind"] != "snapshot" || e1["itemsRevision"] != "v3:REV-A:11" {
		t.Fatalf("expected snapshot with v3:REV-A:11, got %v", e1)
	}
	if turnsFullCalls.Load() != 0 {
		t.Fatalf("windowed open should not call itemsView=full, got %d", turnsFullCalls.Load())
	}

	// 2. Re-open unchanged idle thread with matching sinceRev -> returns sync(unchanged=true) with ZERO items/list calls!
	beforeItems := itemsListCalls.Load()
	e2 := openOnce("dev-full", "thread=t1&itemWindow=200&sinceRev=v3:REV-A:11&anchorTurn=turn-1&anchorItem=a1")
	if e2["kind"] != "sync" || e2["unchanged"] != true || e2["itemsRevision"] != "v3:REV-A:11" {
		t.Fatalf("expected sync unchanged, got %v", e2)
	}
	if itemsListCalls.Load() != beforeItems {
		t.Fatalf("unchanged idle sync should make zero items/list calls")
	}

	// 3. Refresh older message projections (legacy & v2) and mismatched grants, even with a valid anchor.
	for _, rev := range []string{"REV-A:11", "v2:REV-A:11", "v3:REV-A:00"} {
		eMismatch := openOnce("dev-full", "thread=t1&itemWindow=200&sinceRev="+rev+"&anchorTurn=turn-1&anchorItem=a1")
		if eMismatch["kind"] != "snapshot" || eMismatch["itemsRevision"] != "v3:REV-A:11" {
			t.Fatalf("expected a fresh snapshot for %s, got %v", rev, eMismatch)
		}
	}

	// 4. Thread becomes active and advances to REV-B -> anchorTurn + anchorItem yields incremental sync delta!
	currentStatus.Store("active")
	currentRev.Store("REV-B")
	active := openOnce("dev-full", "thread=t1&itemWindow=200&anchorTurn=turn-1&anchorItem=a1")
	if active["kind"] != "sync" || active["turn"] == nil || active["itemsRevision"] != "" {
		t.Fatalf("anchor alone must not upgrade cached history: %v", active)
	}
	e3 := openOnce("dev-full", "thread=t1&itemWindow=200&sinceRev=v3:REV-A:11&anchorTurn=turn-1&anchorItem=a1")
	if e3["kind"] != "sync" || e3["unchanged"] == true || e3["itemsRevision"] != "v3:REV-B:11" {
		t.Fatalf("expected incremental delta sync, got %v", e3)
	}
	deltaTurn, _ := e3["turn"].(map[string]any)
	items, _ := deltaTurn["items"].([]any)
	if len(items) != 2 {
		t.Fatalf("expected anchor + 1 new item in delta sync, got %v", deltaTurn)
	}
}

func TestJsonOutReqGzip(t *testing.T) {
	payload := map[string]string{"blob": strings.Repeat("compressible-data-", 200)}

	// With Accept-Encoding: gzip -> compressed response.
	req := httptest.NewRequest("GET", "https://gateway/v1/history", nil)
	req.Header.Set("Accept-Encoding", "gzip, deflate")
	rec := httptest.NewRecorder()
	jsonOutReq(rec, req, payload)
	if rec.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("expected gzip encoding, got %q", rec.Header().Get("Content-Encoding"))
	}
	gr, err := gzip.NewReader(rec.Body)
	if err != nil {
		t.Fatal(err)
	}
	defer gr.Close()
	raw, err := io.ReadAll(gr)
	if err != nil {
		t.Fatal(err)
	}
	var decoded map[string]string
	if err := json.Unmarshal(raw, &decoded); err != nil || decoded["blob"] != payload["blob"] {
		t.Fatalf("gzip roundtrip mismatch: %v", err)
	}

	// Without Accept-Encoding -> raw JSON.
	reqPlain := httptest.NewRequest("GET", "https://gateway/v1/history", nil)
	recPlain := httptest.NewRecorder()
	jsonOutReq(recPlain, reqPlain, payload)
	if recPlain.Header().Get("Content-Encoding") != "" {
		t.Fatalf("unexpected Content-Encoding: %q", recPlain.Header().Get("Content-Encoding"))
	}
}

func TestCachedAppliedChangesHitsByRevision(t *testing.T) {
	var fullListCalls atomic.Int32
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
				Params map[string]any
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			if req.Method == "thread/turns/list" {
				if req.Params["itemsView"] == "notLoaded" {
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"itemsRevision": "REV-CHG-1", "data": []wire{{"id": "turn-1"}}}})
					continue
				}
				fullListCalls.Add(1)
				patch := wire{"type": "fileChange", "id": "fc1", "status": "completed", "changes": []wire{{"path": "a.go", "diff": "+hi\n", "kind": wire{"type": "add"}}}}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "turn-1", "status": "completed", "items": []wire{patch}}}}})
			}
		}
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := &rpc{ws: ws, pid: 99}
	g := &gateway{}
	grant := access{Account: "acc1", Scope: "*", Changes: true}

	p1, err := g.cachedAppliedChanges(c, grant, "t1", "")
	if err != nil || len(p1.Items) != 1 {
		t.Fatalf("first call failed: %v %+v", err, p1)
	}
	p2, err := g.cachedAppliedChanges(c, grant, "t1", "")
	if err != nil || len(p2.Items) != 1 {
		t.Fatalf("second call failed: %v %+v", err, p2)
	}
	if fullListCalls.Load() != 1 {
		t.Fatalf("expected second appliedChanges to hit revision cache (1 full call), got %d", fullListCalls.Load())
	}
}

func TestRPCReadLimitRestoredAfterLargeCall(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			payload := strings.Repeat("x", 2048)
			_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"blob": payload}})
		}
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()

	c := &rpc{ws: ws, pid: 101, defaultReadLimit: 512}
	// Large RPC method temporarily lifts the limit (128 MiB) and must succeed.
	var largeOut map[string]string
	if err := c.call("thread/turns/list", wire{}, &largeOut); err != nil {
		t.Fatalf("large RPC failed: %v", err)
	}
	// Subsequent ordinary RPC must enforce defaultReadLimit again (512 bytes < 2048-byte response).
	var smallOut map[string]string
	err = c.call("account/read", wire{}, &smallOut)
	if !errors.Is(err, websocket.ErrReadLimit) {
		t.Fatalf("expected websocket.ErrReadLimit after read limit restoration, got %v", err)
	}
}

func TestEventsActiveDeltaSyncDoesNotDuplicateReplayedItem(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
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
				Params map[string]any
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "collaborationMode/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"mode": "default"}, {"mode": "plan"}}}})
			case "thread/resume":
				// Emit an in-flight streaming delta BEFORE replying to thread/resume.
				_ = ws.WriteJSON(wire{
					"method": "item/agentMessage/delta",
					"params": wire{"threadId": "t1", "turnId": "turn-1", "itemId": "stream-2", "delta": "hello live"},
				})
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"thread":        wire{"id": "t1", "status": wire{"type": "active"}},
						"itemsRevision": "REV-LIVE",
					},
				})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": wire{"type": "chatgpt", "email": "u@test", "id": "acc1"}}})
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"itemsRevision": "REV-LIVE",
						"data":          []wire{{"id": "turn-1", "status": "inProgress", "startedAt": 100}},
					},
				})
			case "thread/items/read":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"data": []wire{{"turnId": "turn-1", "item": wire{"id": "a1", "type": "agentMessage", "text": "anchor"}}},
					},
				})
			case "thread/items/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}, "nextCursor": ""}})
			}
		}
	}))
	defer s.Close()

	accKey := (desktopAccount{Type: "chatgpt", Email: "u@test", ID: "acc1"}).key()
	g := &gateway{
		dir:     t.TempDir(),
		last:    map[string]lastSync{},
		updated: time.Now(),
		cached:  Overview{Connected: true, desktop: true, account: accKey},
		peers:   []device{{ID: "dev-full"}},
	}

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	c := &rpc{ws: ws, pid: 888}
	req := httptest.NewRequest("GET", "https://gateway/v1/events?thread=t1&itemWindow=200&anchorTurn=turn-1&anchorItem=a1", nil)
	req.RemoteAddr = "127.0.0.1:12345"
	rec := httptest.NewRecorder()
	go func() {
		time.Sleep(50 * time.Millisecond)
		ws.Close()
	}()
	g.events(rec, req, c, "dev-full", g.access("dev-full"), "t1")

	lines := strings.Split(strings.TrimSpace(rec.Body.String()), "\n")
	syncHasStream := false
	dupItemEvents := 0
	for _, line := range lines {
		var evt map[string]any
		if err := json.Unmarshal([]byte(line), &evt); err != nil {
			t.Fatalf("invalid ndjson %q: %v", line, err)
		}
		if evt["kind"] == "sync" {
			turnMap, _ := evt["turn"].(map[string]any)
			items, _ := turnMap["items"].([]any)
			for _, raw := range items {
				if it, ok := raw.(map[string]any); ok && it["id"] == "stream-2" && it["text"] == "hello live" {
					syncHasStream = true
				}
			}
		}
		if evt["kind"] == "item" {
			if it, ok := evt["item"].(map[string]any); ok && it["id"] == "stream-2" {
				dupItemEvents++
			}
		}
	}
	if !syncHasStream {
		t.Fatalf("expected merged partial item stream-2 inside sync payload, body=%s", rec.Body.String())
	}
	if dupItemEvents != 0 {
		t.Fatalf("expected 0 duplicate item events after active delta sync merge, got %d; body=%s", dupItemEvents, rec.Body.String())
	}
}

func TestRPCNullErrorAndHooksListTransportError(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		var req struct {
			ID     int
			Method string
		}
		if ws.ReadJSON(&req) != nil {
			return
		}
		// Explicitly include "error": null alongside result.
		_ = ws.WriteJSON(wire{"id": req.ID, "error": nil, "result": wire{"ok": true}})
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	c := &rpc{ws: ws, pid: 102}
	var out struct{ OK bool }
	if err := c.call("ping/test", wire{}, &out); err != nil || !out.OK {
		t.Fatalf("expected error:null to succeed, got err=%v out=%+v", err, out)
	}

	// Transport failure on hooks/list must return an error rather than swallowing it as empty slice.
	ws.Close()
	if _, err := c.hooksList(nil); err == nil {
		t.Fatal("expected transport error from hooksList on closed socket")
	}
}

func TestWindowedHistoryDefersOutputForEarlierTurns(t *testing.T) {
	fullGrant := access{Account: "acc1", Scope: "*"}
	var threadWideSawDeferOutput atomic.Bool

	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		for {
			var req struct {
				ID     int
				Method string
				Params map[string]any
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"itemsRevision": "REV-EARLIER",
						"data": []wire{
							{"id": "turn-2", "status": "completed", "startedAt": 200},
							{"id": "turn-1", "status": "completed", "startedAt": 100},
						},
					},
				})
			case "thread/items/list":
				turnID, _ := req.Params["turnId"].(string)
				if turnID == "turn-2" {
					// Small latest turn (< itemWindow, no nextCursor) triggers thread-wide RPC for earlier turns.
					_ = ws.WriteJSON(wire{
						"id": req.ID,
						"result": wire{
							"data": []wire{
								{"turnId": "turn-2", "item": wire{"id": "a2", "type": "agentMessage", "text": "done"}},
							},
						},
					})
					continue
				}
				if deferMap, ok := req.Params["deferOutput"].(map[string]any); ok && deferMap["commandExecution"] == true && deferMap["mcpToolCall"] == true {
					threadWideSawDeferOutput.Store(true)
				}
				_ = ws.WriteJSON(wire{
					"id": req.ID,
					"result": wire{
						"data": []wire{
							{"turnId": "turn-2", "item": wire{"id": "a2", "type": "agentMessage", "text": "done"}},
							{
								"turnId":         "turn-1",
								"outputDeferred": true,
								"item":           wire{"id": "cmd-old", "type": "commandExecution", "status": "completed", "command": "make test"},
							},
						},
					},
				})
			}
		}
	}))
	defer s.Close()

	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := &rpc{ws: ws, pid: 103}

	h, err := c.historyWindowedFor("t1", fullGrant, 200)
	if err != nil {
		t.Fatal(err)
	}
	if !threadWideSawDeferOutput.Load() {
		t.Fatal("thread-wide thread/items/list RPC must pass deferOutput for earlier turns")
	}
	if len(h.Turns) != 2 || len(h.Turns[0].Items) != 1 || !h.Turns[0].Items[0].OutputDeferred {
		t.Fatalf("expected earlier turn command item to preserve OutputDeferred=true, got %+v", h.Turns)
	}
}
