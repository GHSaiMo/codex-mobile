package main

import (
	"bytes"
	"encoding/json"
	"image"
	"image/jpeg"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func dialTestWS(t *testing.T, handler func(*websocket.Conn)) (*rpc, func()) {
	t.Helper()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		handler(ws)
	}))
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(srv.URL, "http"), nil)
	if err != nil {
		srv.Close()
		t.Fatal(err)
	}
	return &rpc{ws: ws}, func() {
		ws.Close()
		srv.Close()
	}
}

func makeTestJPEG(t *testing.T) []byte {
	t.Helper()
	var buf bytes.Buffer
	if err := jpeg.Encode(&buf, image.NewRGBA(image.Rect(0, 0, 2, 2)), nil); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestOverviewMetadataAndScoping(t *testing.T) {
	owner := desktopAccount{Type: "chatgpt", Email: "owner@example.test", ID: "acct-1"}.key()
	archivedCount := 7
	g := gateway{
		last:     make(map[string]lastSync),
		dir:      t.TempDir(),
		hostname: "dev-mac",
		updated:  time.Now(),
		cached: Overview{
			Host:            "dev-mac",
			Platform:        runtime.GOOS,
			GatewayVersion:  gatewayVersion,
			Connected:       true,
			desktop:         true,
			account:         owner,
			ArchivedCount:   &archivedCount,
			ActiveTerminals: 3,
			threadTerminals: map[string]int{"t1": 1, "t2": 2},
			Projects:        []Project{},
			Chats: []Chat{
				{ID: "t1", Title: "One", Created: 1700000100, Updated: 1700000200, Active: true, State: "approval", QueuedCount: 2, RunningCommand: true},
				{ID: "t2", Title: "Two", Created: 1700000050, Updated: 1700000150, Active: true, State: "question", QueuedCount: 1, RunningCommand: true},
				{ID: "t3", Title: "Three", Created: 1700000010, Updated: 1700000020, State: "idle"},
			},
		},
	}
	g.issue()
	token, id, err := g.pair(g.offer.Code, "iphone")
	if err != nil {
		t.Fatal(err)
	}
	fetchState := func() (Overview, map[string]any) {
		t.Helper()
		r := httptest.NewRequest("GET", "https://gateway/v1/state", nil)
		r.RemoteAddr = "127.0.0.1:12345"
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		g.mobile(w, r)
		if w.Code != 200 {
			t.Fatalf("GET /v1/state got %d", w.Code)
		}
		var ov Overview
		var raw map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &ov); err != nil {
			t.Fatal(err)
		}
		if err := json.Unmarshal(w.Body.Bytes(), &raw); err != nil {
			t.Fatal(err)
		}
		return ov, raw
	}

	// Default after pairing: full access immediately without manual checkbox grants.
	ov, raw := fetchState()
	if ov.Platform != runtime.GOOS || ov.GatewayVersion != gatewayVersion {
		t.Fatalf("missing host metadata: platform=%q ver=%q", ov.Platform, ov.GatewayVersion)
	}
	if ov.Scope != "*" || !ov.Review || !ov.Changes || !ov.PatchApproval || !ov.Workspace || !ov.AccountSwitch || !ov.ResetCredit {
		t.Fatalf("newly paired device did not receive default full access: %+v", ov)
	}
	if ov.ArchivedCount == nil || *ov.ArchivedCount != 7 || ov.ActiveTerminals != 3 || ov.PendingAttention != 2 {
		t.Fatalf("default full access missing metadata: archived=%v terms=%d attn=%d", ov.ArchivedCount, ov.ActiveTerminals, ov.PendingAttention)
	}

	// Explicit overview-only restriction (empty scope): strips archivedCount, activeTerminals, pendingAttention, queuedCount, runningCommand.
	if err := g.setAccess(id, ""); err != nil {
		t.Fatal(err)
	}
	ov, raw = fetchState()
	if ov.ArchivedCount != nil || ov.ActiveTerminals != 0 || ov.PendingAttention != 0 {
		t.Fatalf("overview-only leaked metadata: %+v", ov)
	}
	if _, has := raw["archivedCount"]; has {
		t.Fatal("archivedCount should be omitted when scope is empty")
	}
	for _, ch := range ov.Chats {
		if ch.QueuedCount != 0 || ch.RunningCommand || ch.State != "" {
			t.Fatalf("overview-only leaked chat metadata: %+v", ch)
		}
		if ch.Created == 0 {
			t.Fatalf("created timestamp missing on chat %s", ch.ID)
		}
	}

	// Single-thread scope: only sees t1's attention/terminals/queue/runningCommand; never t2 or archivedCount.
	if err := g.setAccess(id, "t1"); err != nil {
		t.Fatal(err)
	}
	ov, _ = fetchState()
	if ov.ArchivedCount != nil || ov.ActiveTerminals != 1 || ov.PendingAttention != 1 {
		t.Fatalf("single-thread scope mismatch: archived=%v terms=%d attn=%d", ov.ArchivedCount, ov.ActiveTerminals, ov.PendingAttention)
	}
	if ov.Chats[0].QueuedCount != 2 || !ov.Chats[0].RunningCommand || ov.Chats[0].State != "approval" {
		t.Fatalf("single-thread permitted chat stripped: %+v", ov.Chats[0])
	}
	if ov.Chats[1].QueuedCount != 0 || ov.Chats[1].RunningCommand || ov.Chats[1].State != "" {
		t.Fatalf("single-thread leaked sibling chat: %+v", ov.Chats[1])
	}

	// Full scope: receives all metadata including archivedCount, total activeTerminals, pendingAttention=2.
	if err := g.setAccess(id, "*"); err != nil {
		t.Fatal(err)
	}
	ov, _ = fetchState()
	if ov.ArchivedCount == nil || *ov.ArchivedCount != 7 || ov.ActiveTerminals != 3 || ov.PendingAttention != 2 {
		t.Fatalf("full scope mismatch: archived=%v terms=%d attn=%d", ov.ArchivedCount, ov.ActiveTerminals, ov.PendingAttention)
	}
	if ov.Chats[1].QueuedCount != 1 || !ov.Chats[1].RunningCommand {
		t.Fatalf("full scope missing chat runtime flags: %+v", ov.Chats[1])
	}
}

func TestBrowseSortArchivedAndEnrichOverview(t *testing.T) {
	var seenSorts []string
	var seenArchived []bool
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params wire
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "thread/list":
				if sk, ok := req.Params["sortKey"].(string); ok {
					seenSorts = append(seenSorts, sk)
				}
				arch, _ := req.Params["archived"].(bool)
				seenArchived = append(seenArchived, arch)
				if arch {
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
						"data": []wire{
							{"id": "arch-1", "name": "Old Chat", "createdAt": 1700000010, "updatedAt": 1700000090, "status": wire{"type": "notLoaded"}},
							{"id": "arch-2", "name": "Older Chat", "createdAt": 1700000005, "updatedAt": 1700000020, "status": wire{"type": "notLoaded"}},
						},
					}})
				} else {
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
						"data": []wire{
							{"id": "live-1", "name": "Active Chat", "createdAt": 1700001000, "updatedAt": 1700002000, "status": wire{"type": "active", "activeFlags": []string{"waitingOnApproval"}}},
						},
					}})
				}
			case "thread/loaded/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []string{"live-1"}}})
			case "thread/backgroundTerminals/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{
					{"itemId": "i1", "processId": "p1", "command": "go test"},
					{"itemId": "i2", "processId": "p2", "command": "npm run dev"},
				}}})
			case "thread/queue/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{
					{"id": "q1", "input": []wire{{"type": "text", "text": "next"}}},
					{"id": "q2", "input": []wire{{"type": "text", "text": "after"}}},
				}}})
			}
		}
	})
	defer cleanup()

	// Invalid sort rejected immediately.
	if _, err := c.browseSorted("", "", false, "invalid_sort", nil); err != errInput {
		t.Fatalf("expected errInput for invalid sort, got %v", err)
	}
	if _, err := c.browseSorted("", "", false, "section_position", nil); err != errInput {
		t.Fatalf("expected errInput for disallowed sortKey, got %v", err)
	}

	// Default sort uses updated_at; created_at forwards created_at.
	activePage, err := c.browseSorted("", "", false, "", nil)
	if err != nil || len(activePage.Chats) != 1 || activePage.Chats[0].Created != 1700001000 || activePage.Chats[0].IsArchived {
		t.Fatalf("active browse mismatch: page=%+v err=%v", activePage, err)
	}
	archPage, err := c.browseSorted("", "", true, "created_at", nil)
	if err != nil || len(archPage.Chats) != 2 || !archPage.Chats[0].IsArchived || !archPage.Chats[1].IsArchived || archPage.Chats[0].Created != 1700000010 {
		t.Fatalf("archived browse mismatch: page=%+v err=%v", archPage, err)
	}
	if !reflect.DeepEqual(seenSorts, []string{"updated_at", "created_at"}) {
		t.Fatalf("unexpected sortKeys: %v", seenSorts)
	}

	// Archived count via lightweight thread/list(archived:true, limit:50).
	cnt := c.archivedCount()
	if cnt == nil || *cnt != 2 {
		t.Fatalf("expected archivedCount=2, got %v", cnt)
	}

	// Enrich overview populates queuedCount, runningCommand, and activeTerminals count.
	totalTerms, perThread := c.enrichOverview(activePage.Chats)
	if totalTerms != 2 || perThread["live-1"] != 2 || activePage.Chats[0].QueuedCount != 2 || !activePage.Chats[0].RunningCommand {
		t.Fatalf("enrichOverview mismatch: terms=%d per=%v chat=%+v", totalTerms, perThread, activePage.Chats[0])
	}
	if countPendingAttention(activePage.Chats) != 1 {
		t.Fatalf("expected pendingAttention=1")
	}
}

func TestArchivedHistoryPreviewAndWriteBlocks(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	fullGrant := access{Scope: "*", Account: acct.key()}
	singleGrant := access{Scope: "arch-1", Account: acct.key()}
	otherAcctGrant := access{Scope: "*", Account: desktopAccount{Type: "chatgpt", Email: "other@example.test"}.key()}

	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID    string   `json:"threadId"`
					IncludedIDs []string `json:"includedThreadIds"`
					Archived    bool     `json:"archived"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "thread/list":
				tid := ""
				if len(req.Params.IncludedIDs) == 1 {
					tid = req.Params.IncludedIDs[0]
				}
				var data []wire
				if req.Params.Archived && tid == "arch-1" {
					data = []wire{{"id": "arch-1", "status": wire{"type": "notLoaded"}}}
				} else if !req.Params.Archived && tid == "live-1" {
					data = []wire{{"id": "live-1", "status": wire{"type": "idle"}}}
				}
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": data}})
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"data": []wire{{
						"id": "turn-1", "status": "completed", "startedAt": 1700000100,
						"items": []wire{
							{"type": "userMessage", "id": "u1", "content": []wire{{"type": "text", "text": "archived hello"}}},
							{"type": "agentMessage", "id": "a1", "text": "archived reply"},
						},
					}},
					"nextCursor": "older-cursor",
				}})
			}
		}
	})
	defer cleanup()

	g := &gateway{peers: []device{{ID: "dev", Access: fullGrant}}}

	// Archived read-only preview check succeeds ONLY for Scope:"*", matching account, archived thread.
	if err := g.checkArchivedThreadVisible(c, fullGrant, "arch-1"); err != nil {
		t.Fatalf("expected archived thread visible for full grant, got %v", err)
	}
	if err := g.checkArchivedThreadVisible(c, singleGrant, "arch-1"); err != errDenied {
		t.Fatalf("single-thread grant must not preview archived thread, got %v", err)
	}
	if err := g.checkArchivedThreadVisible(c, otherAcctGrant, "arch-1"); err != errDenied {
		t.Fatalf("other account must not preview archived thread, got %v", err)
	}
	if err := g.checkArchivedThreadVisible(c, fullGrant, "live-1"); err != errDenied {
		t.Fatalf("active thread must not pass archived-only visibility check, got %v", err)
	}

	// Normal thread visibility strictly rejects archived threads (blocking start/steer/enqueue/fork/events).
	if err := g.checkThreadVisible(c, fullGrant, "arch-1"); err != errDenied {
		t.Fatalf("archived thread must stay denied on normal checkThreadVisible, got %v", err)
	}
	// Revert directly against an archived thread is also rejected.
	if _, err := g.revert(c, "dev", fullGrant, action{Kind: "revert", Thread: "arch-1", Turn: "turn-1"}); err != errDenied {
		t.Fatalf("revert on archived thread must return errDenied, got %v", err)
	}

	// Paginated history read on archived thread works read-only.
	h, err := c.historyFor("arch-1", "", fullGrant)
	if err != nil || h.Cursor != "older-cursor" || len(h.Turns) != 1 || len(h.Turns[0].Items) != 2 || h.Turns[0].Items[0].Text != "archived hello" {
		t.Fatalf("archived history mismatch: h=%+v err=%v", h, err)
	}

	// HTTP-level check: GET /v1/history?thread=arch-1&archived=1 rejected for non-full scope;
	// GET /v1/threads?sort=bad rejected with 400 before dialing.
	gw := gateway{
		last:    make(map[string]lastSync),
		dir:     t.TempDir(),
		updated: time.Now(),
		cached:  Overview{Connected: true, desktop: true, account: acct.key(), Chats: []Chat{{ID: "live-1"}}},
	}
	gw.issue()
	tok, devID, err := gw.pair(gw.offer.Code, "iphone")
	if err != nil {
		t.Fatal(err)
	}
	if err := gw.setAccess(devID, "live-1"); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest("GET", "https://gateway/v1/history?thread=arch-1&archived=1", nil)
	req.RemoteAddr = "127.0.0.1:10002"
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	gw.mobile(rec, req)
	if rec.Code != 403 {
		t.Fatalf("expected 403 for single-thread archived history preview, got %d", rec.Code)
	}
	if err := gw.setAccess(devID, "*"); err != nil {
		t.Fatal(err)
	}
	badSort := httptest.NewRequest("GET", "https://gateway/v1/threads?sort=bad", nil)
	badSort.RemoteAddr = "127.0.0.1:10002"
	badSort.Header.Set("Authorization", "Bearer "+tok)
	rec = httptest.NewRecorder()
	gw.mobile(rec, badSort)
	if rec.Code != 400 {
		t.Fatalf("expected 400 for invalid sort query param, got %d", rec.Code)
	}
}

func TestReasoningAndRichToolsWithGating(t *testing.T) {
	full := access{Scope: "*", Account: "acct-1"}
	limited := access{Scope: "t1", Account: "acct-1"}
	limitedCmd := access{Scope: "t1", Account: "acct-1", TerminalCommands: true}

	home, _ := os.UserHomeDir()
	sampleHomePath := filepath.Join(home, "Projects", "secret-repo")

	// 1. Reasoning item: prefers summary, falls back to content, redacts home prefix.
	rSummary := json.RawMessage(`{"type":"reasoning","id":"rs1","summary":["Check /Users/alice/app","Verify step"],"content":["ignored raw"]}`)
	e, ok := displayFor(rSummary, "turn-1", full)
	if !ok || e.Role != "reasoning" || strings.Contains(e.Text, "/Users/alice") || !strings.Contains(e.Text, "~/app") || !strings.Contains(e.Text, "Verify step") {
		t.Fatalf("reasoning summary mismatch: ok=%v e=%+v", ok, e)
	}
	rContent := json.RawMessage(`{"type":"reasoning","id":"rs2","summary":[],"content":["Thinking about ` + filepath.ToSlash(sampleHomePath) + `"]}`)
	e, ok = displayFor(rContent, "turn-1", limited)
	if !ok || e.Role != "reasoning" || (home != "" && strings.Contains(e.Text, home)) || !strings.Contains(e.Text, "~/Projects/secret-repo") {
		t.Fatalf("reasoning content mismatch: ok=%v e=%+v", ok, e)
	}

	// 2. commandExecution: rich details for full or TerminalCommands, scrubbed for limited, 4KB output cap, exitCode=0 preserved in JSON!
	longOut := strings.Repeat("输出行abc\n", 1000) // > 4KB multibyte UTF-8
	cmdRaw, _ := json.Marshal(wire{
		"type":             "commandExecution",
		"id":               "cmd-1",
		"status":           "completed",
		"command":          "rg needle /Users/alice/work",
		"commandActions":   []wire{{"type": "search", "query": "needle"}},
		"aggregatedOutput": "found in /Users/alice/work/main.go\n" + longOut,
		"exitCode":         0,
		"durationMs":       int64(345),
	})
	eFull, ok := displayFor(cmdRaw, "turn-1", full)
	if !ok || eFull.ToolKind != "command" || eFull.Text != "搜索代码" || eFull.ToolExitCode == nil || *eFull.ToolExitCode != 0 || eFull.ToolDurationMs == nil || *eFull.ToolDurationMs != 345 {
		t.Fatalf("commandExecution full metadata mismatch: %+v", eFull)
	}
	if !strings.Contains(eFull.ToolDetail, "~/work") || strings.Contains(eFull.ToolDetail, "/Users/alice") {
		t.Fatalf("command detail home path not redacted: %q", eFull.ToolDetail)
	}
	if eFull.ToolQuery != "needle" {
		t.Fatalf("command search query missing: %q", eFull.ToolQuery)
	}
	if len(eFull.ToolOutput) > maxToolOutputBytes+len("…") || !strings.HasSuffix(eFull.ToolOutput, "…") || strings.Contains(eFull.ToolOutput, "/Users/alice") {
		t.Fatalf("command output cap/redaction failed: len=%d", len(eFull.ToolOutput))
	}
	rawJSON, _ := json.Marshal(eFull)
	if !strings.Contains(string(rawJSON), `"toolExitCode":0`) {
		t.Fatalf("zero exitCode must be serialized, got %s", rawJSON)
	}

	// Limited grant without TerminalCommands must NOT receive ToolDetail/ToolOutput/ToolQuery.
	eLim, ok := displayFor(cmdRaw, "turn-1", limited)
	if !ok || eLim.ToolKind != "command" || eLim.ToolDetail != "" || eLim.ToolOutput != "" || eLim.ToolQuery != "" {
		t.Fatalf("limited grant leaked command details: %+v", eLim)
	}
	// Single-thread grant with TerminalCommands receives redacted command details.
	eLimCmd, ok := displayFor(cmdRaw, "turn-1", limitedCmd)
	if !ok || eLimCmd.ToolDetail == "" || eLimCmd.ToolOutput == "" {
		t.Fatalf("TerminalCommands grant missing command details: %+v", eLimCmd)
	}

	// 3. webSearch: query + safe URL without query token for full, stripped for limited.
	webRaw := json.RawMessage(`{"type":"webSearch","id":"ws-1","query":"go race detector","action":{"type":"openPage","url":"https://docs.example.com/guide?token=secret123#top"}}`)
	eWeb, ok := displayFor(webRaw, "turn-1", full)
	if !ok || eWeb.ToolKind != "webSearch" || eWeb.ToolQuery != "go race detector" || eWeb.ToolDetail != "docs.example.com/guide" || strings.Contains(eWeb.ToolDetail, "secret123") {
		t.Fatalf("webSearch mismatch: %+v", eWeb)
	}
	eWebLim, _ := displayFor(webRaw, "turn-1", limited)
	if eWebLim.ToolQuery != "" || eWebLim.ToolDetail != "" {
		t.Fatalf("limited grant leaked webSearch: %+v", eWebLim)
	}

	// 4. mcpToolCall: scrubs sensitive keys and redacts home paths; limited grant leaks nothing.
	mcpRaw := json.RawMessage(`{"type":"mcpToolCall","id":"mcp-1","server":"github","tool":"search","status":"completed","durationMs":120,"arguments":{"q":"modex","api_key":"topsecret","path":"/Users/alice/repo"},"result":{"content":[{"type":"text","text":"matched /Users/alice/repo/a.go"}]}}`)
	eMCP, ok := displayFor(mcpRaw, "turn-1", full)
	if !ok || eMCP.ToolKind != "mcp" || eMCP.ToolDurationMs == nil || *eMCP.ToolDurationMs != 120 {
		t.Fatalf("mcpToolCall mismatch: %+v", eMCP)
	}
	if strings.Contains(eMCP.ToolDetail, "topsecret") || !strings.Contains(eMCP.ToolDetail, "[REDACTED]") || strings.Contains(eMCP.ToolDetail, "/Users/alice") {
		t.Fatalf("mcpToolCall args not scrubbed: %q", eMCP.ToolDetail)
	}
	if !strings.Contains(eMCP.ToolOutput, "~/repo/a.go") || strings.Contains(eMCP.ToolOutput, "/Users/alice") {
		t.Fatalf("mcpToolCall output not redacted: %q", eMCP.ToolOutput)
	}
	eMCPLim, _ := displayFor(mcpRaw, "turn-1", limited)
	if eMCPLim.ToolDetail != "" || eMCPLim.ToolOutput != "" {
		t.Fatalf("limited grant leaked mcpToolCall: %+v", eMCPLim)
	}

	// 5. collabAgentToolCall & subAgentActivity.
	collabRaw := json.RawMessage(`{"type":"collabAgentToolCall","id":"ca-1","tool":"spawnAgent","model":"gpt-5","prompt":"inspect /Users/alice/code","agentsStates":{"a1":{"status":"completed","message":"done in /Users/alice/code"}}}`)
	eCollab, ok := displayFor(collabRaw, "turn-1", full)
	if !ok || eCollab.ToolKind != "subAgent" || !strings.Contains(eCollab.ToolDetail, "spawnAgent") || strings.Contains(eCollab.ToolDetail, "/Users/alice") || !strings.Contains(eCollab.ToolOutput, "~/code") {
		t.Fatalf("collabAgentToolCall mismatch: %+v", eCollab)
	}
	if eCollabLim, _ := displayFor(collabRaw, "turn-1", limited); eCollabLim.ToolDetail != "" || eCollabLim.ToolOutput != "" {
		t.Fatalf("limited grant leaked collabAgentToolCall: %+v", eCollabLim)
	}

	subRaw := json.RawMessage(`{"type":"subAgentActivity","id":"sa-1","kind":"started","agentPath":"/Users/alice/sub","model":"gpt-5"}`)
	eSub, ok := displayFor(subRaw, "turn-1", full)
	if !ok || eSub.ToolKind != "subAgent" || !strings.Contains(eSub.ToolDetail, "~/sub") || strings.Contains(eSub.ToolDetail, "/Users/alice") {
		t.Fatalf("subAgentActivity mismatch: %+v", eSub)
	}
	if eSubLim, _ := displayFor(subRaw, "turn-1", limited); eSubLim.ToolDetail != "" {
		t.Fatalf("limited grant leaked subAgentActivity: %+v", eSubLim)
	}
}

func TestCommandOutputDeltaAndLimiter(t *testing.T) {
	full := access{Scope: "*", Account: "acct-1"}
	limited := access{Scope: "t1", Account: "acct-1"}
	var n notification
	n.Method = "item/commandExecution/outputDelta"
	n.Params.ThreadID = "t1"
	n.Params.TurnID = "turn-1"
	n.Params.ItemID = "cmd-1"
	n.Params.Delta = "running /Users/alice/proj\n"

	if n.eventFor("t1", limited) != nil {
		t.Fatal("outputDelta leaked to limited grant")
	}
	evt := n.eventFor("t1", full)
	if evt == nil || evt["kind"] != "delta" {
		t.Fatalf("unexpected outputDelta event: %+v", evt)
	}
	item := evt["item"].(entry)
	if item.Role != "activity" || item.ToolKind != "command" || item.Text != "" || item.ToolOutput != "running ~/proj\n" {
		t.Fatalf("unexpected outputDelta item: %+v", item)
	}

	// Cumulative outputLimiter caps total bytes per item at maxToolOutputBytes.
	var limiter outputLimiter
	chunk := wire{"kind": "delta", "turnId": "turn-1", "item": entry{ID: "cmd-1", Role: "activity", ToolKind: "command", ToolOutput: strings.Repeat("x", 3000)}}
	got1, ok1 := limiter.trim(chunk)
	if !ok1 || len(got1["item"].(entry).ToolOutput) != 3000 {
		t.Fatalf("first chunk rejected: ok=%v", ok1)
	}
	chunk2 := wire{"kind": "delta", "turnId": "turn-1", "item": entry{ID: "cmd-1", Role: "activity", ToolKind: "command", ToolOutput: strings.Repeat("y", 2000)}}
	got2, ok2 := limiter.trim(chunk2)
	if !ok2 || len(got2["item"].(entry).ToolOutput) != maxToolOutputBytes-3000+len("…") {
		t.Fatalf("second chunk not trimmed to remaining cap: ok=%v len=%d", ok2, len(got2["item"].(entry).ToolOutput))
	}
	chunk3 := wire{"kind": "delta", "turnId": "turn-1", "item": entry{ID: "cmd-1", Role: "activity", ToolKind: "command", ToolOutput: "more"}}
	if _, ok3 := limiter.trim(chunk3); ok3 {
		t.Fatal("third chunk should be dropped once cap reached")
	}
}

func TestTurnErrorKindClassification(t *testing.T) {
	cases := []struct {
		name string
		err  *rawTurnError
		want string
	}{
		{"nil", nil, ""},
		{"codex_context", &rawTurnError{Message: "raw detail", CodexErrorInfo: json.RawMessage(`"contextWindowExceeded"`)}, "context_overflow"},
		{"codex_rate", &rawTurnError{Message: "raw detail", CodexErrorInfo: json.RawMessage(`"rateLimitExceeded"`)}, "rate_limit"},
		{"codex_auth", &rawTurnError{Message: "raw detail", CodexErrorInfo: json.RawMessage(`"unauthorized"`)}, "auth_required"},
		{"codex_network_obj", &rawTurnError{Message: "raw detail", CodexErrorInfo: json.RawMessage(`{"responseStreamDisconnected":{"httpStatusCode":503}}`)}, "network"},
		{"codex_http_429", &rawTurnError{Message: "raw detail", CodexErrorInfo: json.RawMessage(`{"httpConnectionFailed":{"httpStatusCode":429}}`)}, "rate_limit"},
		{"msg_context", &rawTurnError{Message: "This model's maximum context length is 128000 tokens"}, "context_overflow"},
		{"msg_rate", &rawTurnError{Message: "HTTP 429 Too Many Requests: quota exceeded"}, "rate_limit"},
		{"msg_auth", &rawTurnError{Message: "401 Unauthorized: invalid API key"}, "auth_required"},
		{"msg_network", &rawTurnError{Message: "dial tcp: i/o timeout"}, "network"},
		{"msg_unknown", &rawTurnError{Message: "unexpected internal panic /Users/alice/secret"}, "unknown"},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			rt := rawTurn{ID: "t1", Status: "failed", Error: tc.err}
			v := rt.viewFor(access{Scope: "*", Account: "acct-1"})
			if v.ErrorKind != tc.want {
				t.Fatalf("got ErrorKind=%q want %q", v.ErrorKind, tc.want)
			}
			if tc.err != nil {
				if len(v.Items) != 1 || v.Items[0].Role != "error" || v.Items[0].Text != "本轮执行失败，请在电脑上查看详情。" {
					t.Fatalf("Chinese safe display message broken: %+v", v.Items)
				}
				encoded, _ := json.Marshal(v)
				if strings.Contains(string(encoded), "raw detail") || strings.Contains(string(encoded), "secret") {
					t.Fatalf("raw error leaked: %s", encoded)
				}
			}
		})
	}
}

func TestEventsTitleChangedAndForkParentID(t *testing.T) {
	// 1. thread/name/updated emits changed + title; thread/status/changed emits changed without title.
	var n notification
	if err := json.Unmarshal([]byte(`{"method":"thread/name/updated","params":{"threadId":"t1","threadName":"  Refactored Gateway\n"}}`), &n); err != nil {
		t.Fatal(err)
	}
	evt := n.eventFor("t1", access{Scope: "*", Account: "a"})
	if evt == nil || evt["kind"] != "changed" || evt["title"] != "Refactored Gateway" {
		t.Fatalf("thread/name/updated mismatch: %+v", evt)
	}
	n.Method = "thread/status/changed"
	evt = n.eventFor("t1", access{Scope: "*", Account: "a"})
	if evt == nil || evt["kind"] != "changed" || evt["title"] != nil {
		t.Fatalf("thread/status/changed mismatch: %+v", evt)
	}

	// 2. resumeSettings captures forkedFromID and events snapshot emits forkParentId for full grant.
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	full := access{Scope: "*", Account: acct.key()}
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "collaborationMode/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"mode": "default"}, {"mode": "plan"}}}})
			case "thread/resume":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"thread": wire{"id": "child-1", "forkedFromId": "parent-99"},
					"model":  "gpt-5",
				}})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				// Close after snapshot so g.events terminates cleanly.
				return
			}
		}
	})
	defer cleanup()

	g := &gateway{peers: []device{{ID: "dev", Access: full}}}
	req := httptest.NewRequest("GET", "https://gateway/v1/events?thread=child-1", nil)
	req.RemoteAddr = "127.0.0.1:12345"
	rec := httptest.NewRecorder()
	g.events(rec, req, c, "dev", full, "child-1")
	line := strings.Split(strings.TrimSpace(rec.Body.String()), "\n")[0]
	var snap map[string]any
	if err := json.Unmarshal([]byte(line), &snap); err != nil {
		t.Fatalf("invalid snapshot JSON %q: %v", line, err)
	}
	if snap["kind"] != "snapshot" || snap["isFork"] != true || snap["forkParentId"] != "parent-99" {
		t.Fatalf("snapshot missing forkParentId: %+v", snap)
	}

	// 3. Limited single-thread grant must NOT receive forkParentId on snapshot.
	single := access{Scope: "child-1", Account: acct.key()}
	cLim, cleanupLim := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "collaborationMode/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
			case "thread/resume":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": "child-1", "forkedFromId": "parent-99"}}})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "thread/turns/list":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				return
			}
		}
	})
	defer cleanupLim()
	gLim := &gateway{peers: []device{{ID: "dev", Access: single}}}
	recLim := httptest.NewRecorder()
	gLim.events(recLim, req, cLim, "dev", single, "child-1")
	lineLim := strings.Split(strings.TrimSpace(recLim.Body.String()), "\n")[0]
	var snapLim map[string]any
	if err := json.Unmarshal([]byte(lineLim), &snapLim); err != nil {
		t.Fatalf("invalid limited snapshot JSON: %v", err)
	}
	if _, has := snapLim["forkParentId"]; has {
		t.Fatalf("limited grant leaked forkParentId: %+v", snapLim)
	}

	// 4. pendingText merges unpersisted reasoning deltas on initial connect.
	var pending pendingText
	pending.observe("live", entry{ID: "r1", Role: "reasoning", Text: "Step 1 "}, true)
	pending.observe("live", entry{ID: "r1", Role: "reasoning", Text: "Step 2"}, true)
	h := history{Turns: []turn{{ID: "live", Status: "inProgress", Items: []entry{}}}}
	pending.merge(h)
	if len(h.Turns[0].Items) != 1 || h.Turns[0].Items[0].Role != "reasoning" || h.Turns[0].Items[0].Text != "Step 1 Step 2" {
		t.Fatalf("pendingText failed to merge reasoning: %+v", h.Turns[0].Items)
	}
}

func TestRevertAction(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	full := access{Scope: "*", Account: acct.key()}
	limited := access{Scope: "t-idle", Account: acct.key()}

	// Validation rules.
	valid := action{Kind: "revert", Thread: "t-idle", Turn: "turn-2", RequestID: random(16)}
	if err := valid.validate(); err != nil {
		t.Fatalf("valid revert rejected: %v", err)
	}
	for _, mutate := range []func(*action){
		func(a *action) { a.Thread = "" },
		func(a *action) { a.Turn = "" },
		func(a *action) { a.Text = "extra" },
		func(a *action) { a.Project = "p1" },
		func(a *action) { a.Model = "m1" },
		func(a *action) { a.Entry = "e1" },
		func(a *action) { a.Version = "v1" },
		func(a *action) { a.Speed = &turnSpeed{Model: "m1", Tier: "priority"} },
		func(a *action) { a.Mode = &modeChange{From: "default", To: "plan"} },
	} {
		cp := valid
		mutate(&cp)
		if cp.validate() != errInput {
			t.Fatalf("invalid revert accepted: %+v", cp)
		}
	}

	// Single-thread scope denied at mutate().
	gLim := gateway{peers: []device{{ID: "dev", Access: limited}}}
	if _, err := gLim.mutate("dev", limited, valid); err != errDenied {
		t.Fatalf("expected errDenied for single-thread revert, got %v", err)
	}

	var reverted []string
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID     string   `json:"threadId"`
					BeforeTurnID string   `json:"beforeTurnId"`
					IncludedIDs  []string `json:"includedThreadIds"`
				}
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "thread/list":
				tid := ""
				if len(req.Params.IncludedIDs) == 1 {
					tid = req.Params.IncludedIDs[0]
				}
				switch tid {
				case "t-active":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t-active", "status": wire{"type": "active"}}}}})
				case "t-idle":
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{{"id": "t-idle", "status": wire{"type": "idle"}}}}})
				default:
					_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"data": []wire{}}})
				}
			case "thread/revert":
				reverted = append(reverted, req.Params.ThreadID+":"+req.Params.BeforeTurnID)
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"thread": wire{"id": req.Params.ThreadID}}})
			}
		}
	})
	defer cleanup()

	g := &gateway{peers: []device{{ID: "dev", Access: full}}, updated: time.Now()}
	// Active thread must be rejected with errChanged.
	if _, err := g.revert(c, "dev", full, action{Kind: "revert", Thread: "t-active", Turn: "turn-2"}); err != errChanged {
		t.Fatalf("expected errChanged on active thread revert, got %v", err)
	}
	// Idle thread succeeds and invalidates overview cache.
	res, err := g.revert(c, "dev", full, action{Kind: "revert", Thread: "t-idle", Turn: "turn-2"})
	if err != nil || res.Thread != "t-idle" || res.Turn != "turn-2" {
		t.Fatalf("revert failed: res=%+v err=%v", res, err)
	}
	if !g.updated.IsZero() {
		t.Fatal("revert did not invalidate overview cache")
	}
	if !reflect.DeepEqual(reverted, []string{"t-idle:turn-2"}) {
		t.Fatalf("unexpected revert calls: %v", reverted)
	}
}

func TestReloadMCPAction(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	adminGrant := access{Scope: "*", MCPAdmin: true, Account: acct.key()}
	noAdminGrant := access{Scope: "*", MCPDetails: true, Account: acct.key()}
	scopedGrant := access{Scope: "t1", MCPAdmin: true, Account: acct.key()}

	valid := action{Kind: "reloadMCP", RequestID: random(16)}
	if err := valid.validate(); err != nil {
		t.Fatalf("valid reloadMCP rejected: %v", err)
	}
	for _, mutate := range []func(*action){
		func(a *action) { a.Text = "bad" },
		func(a *action) { a.Turn = "t1" },
		func(a *action) { a.Entry = digest([]byte("x")) },
		func(a *action) { a.Version = digest([]byte("y")) },
		func(a *action) { a.Project = "p1" },
	} {
		cp := valid
		mutate(&cp)
		if cp.validate() != errInput {
			t.Fatalf("invalid reloadMCP accepted: %+v", cp)
		}
	}

	for _, denied := range []access{noAdminGrant, scopedGrant} {
		g := gateway{peers: []device{{ID: "dev", Access: denied}}}
		if _, err := g.mutate("dev", denied, valid); err != errDenied {
			t.Fatalf("expected errDenied for grant %+v, got %v", denied, err)
		}
	}

	reloaded := 0
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
				Params json.RawMessage
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": acct}})
			case "config/mcpServer/reload":
				if string(req.Params) != "null" {
					t.Errorf("expected null params per ClientRequest schema, got %s", req.Params)
				}
				reloaded++
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{}})
			}
		}
	})
	defer cleanup()

	g := &gateway{peers: []device{{ID: "dev", Access: adminGrant}}}
	if _, err := g.reloadMCP(c, "dev", adminGrant, valid); err != nil || reloaded != 1 {
		t.Fatalf("reloadMCP failed: err=%v count=%d", err, reloaded)
	}
}

func TestHooksLibrary(t *testing.T) {
	// 1. Supported hooks/list maps cleanly without leaking paths/commands/secrets.
	var receivedCwds []string
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		var req struct {
			ID     int
			Method string
			Params struct {
				Cwds []string `json:"cwds"`
			}
		}
		if ws.ReadJSON(&req) != nil || req.Method != "hooks/list" {
			t.Error("expected hooks/list")
			return
		}
		receivedCwds = req.Params.Cwds
		_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
			"data": []wire{{
				"cwd":      "/Users/alice/private-workspace",
				"errors":   []wire{{"message": "bad", "path": "/Users/alice/private-error.json"}},
				"warnings": []string{"/Users/alice/warn"},
				"hooks": []wire{
					{
						"key": "hk-1", "eventName": "preToolUse", "handlerType": "command",
						"command": "SECRET_TOKEN=xyz /Users/alice/run.sh",
						"matcher": "Bash", "source": "project",
						"sourcePath": "/Users/alice/private-workspace/.codex/hooks.json",
						"enabled":    true, "timeoutSec": 30, "trustStatus": "trusted",
					},
					{
						"key": "hk-2", "eventName": "postToolUse", "handlerType": "mcpTool",
						"server": "audit", "tool": "log_event",
						"matcher": "/Users/alice/secret_token_matcher",
						"source":  "user", "sourcePath": "/Users/alice/.codex/hooks.json",
						"enabled": false, "timeoutSec": 15, "trustStatus": "untrusted",
					},
				},
			}},
		}})
	})
	defer cleanup()

	roots := projectRoots([]projectRecord{{Roots: []struct{ Path string }{{Path: fixturePath("/workspace/a")}, {Path: fixturePath("/workspace/a")}}}})
	rows, err := c.hooksList(roots)
	if err != nil || len(rows) != 2 || len(receivedCwds) != 1 {
		t.Fatalf("hooksList mismatch: err=%v rows=%+v cwds=%v", err, rows, receivedCwds)
	}
	encoded, _ := json.Marshal(rows)
	text := string(encoded)
	for _, forbidden := range []string{"alice", "SECRET_TOKEN", "run.sh", "private-workspace", "hooks.json", "secret_token_matcher"} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("hooksList leaked %q in %s", forbidden, text)
		}
	}
	if rows[0].Name != "preToolUse · Bash" || !rows[0].Enabled || rows[0].SkillScope != "project" || !strings.Contains(rows[0].Detail, "30s") {
		t.Fatalf("unexpected first hook row: %+v", rows[0])
	}
	if rows[1].Name != "postToolUse" || rows[1].Enabled || rows[1].SkillScope != "user" || !strings.Contains(rows[1].Detail, "MCP · audit/log_event") {
		t.Fatalf("unexpected second hook row: %+v", rows[1])
	}

	// 2. Unsupported hooks/list RPC gracefully returns empty slice (never nil, never error).
	cErr, cleanupErr := dialTestWS(t, func(ws *websocket.Conn) {
		var req struct{ ID int }
		if ws.ReadJSON(&req) != nil {
			return
		}
		_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32601, "message": "method not found"}})
	})
	defer cleanupErr()
	empty, err := cErr.hooksList(nil)
	if err != nil || empty == nil || len(empty) != 0 {
		t.Fatalf("unsupported hooks/list must return empty slice, got rows=%v err=%v", empty, err)
	}

	// 3. HTTP-level check: GET /v1/library?kind=hooks denied for single-thread scope.
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	gw := gateway{
		last:    make(map[string]lastSync),
		dir:     t.TempDir(),
		updated: time.Now(),
		cached: Overview{
			Connected: true, desktop: true, account: acct.key(),
			Chats: []Chat{{ID: "t1"}, {ID: "other-thread"}},
		},
	}
	gw.issue()
	tok, devID, err := gw.pair(gw.offer.Code, "iphone")
	if err != nil {
		t.Fatal(err)
	}
	if err := gw.setAccess(devID, "t1"); err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest("GET", "https://gateway/v1/library?kind=hooks", nil)
	req.RemoteAddr = "127.0.0.1:10002"
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	gw.mobile(rec, req)
	if rec.Code != 403 {
		t.Fatalf("expected 403 for single-thread hooks library, got %d", rec.Code)
	}
}

func TestEnqueueWithImagesRPC(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	grant := access{Scope: "*", Account: acct.key()}
	img := makeTestJPEG(t)
	req := action{
		Kind:      "enqueue",
		Thread:    "t1",
		Turn:      "live-turn",
		RequestID: random(16),
		Images:    [][]byte{img, img, img, img, img, img},
	}
	if err := req.validate(); err != nil {
		t.Fatalf("6-image image-only enqueue failed validation: %v", err)
	}
	input, err := req.input(nil)
	if err != nil || len(input) != 6 {
		t.Fatalf("expected 6 image inputs, got len=%d err=%v", len(input), err)
	}

	var receivedInputLen int
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		var rpcReq struct {
			ID     int
			Method string
			Params struct {
				ThreadID string `json:"threadId"`
				Input    []wire `json:"input"`
			}
		}
		if ws.ReadJSON(&rpcReq) != nil || rpcReq.Method != "thread/queue/add" {
			t.Error("expected thread/queue/add")
			return
		}
		receivedInputLen = len(rpcReq.Params.Input)
		_ = ws.WriteJSON(wire{"id": rpcReq.ID, "result": wire{"queuedSubmission": wire{"id": "q-1"}}})
	})
	defer cleanup()

	g := &gateway{peers: []device{{ID: "dev", Access: grant}}}
	if _, err := g.changeQueue(c, "dev", grant, req, input); err != nil || receivedInputLen != 6 {
		t.Fatalf("enqueue 6 images RPC failed: err=%v len=%d", err, receivedInputLen)
	}
}

func TestInlineSecretRedaction(t *testing.T) {
	full := access{Scope: "*", Account: "acct-1"}

	// 1. commandExecution ToolDetail & ToolOutput redact Bearer/Authorization, API keys, passwords, and PEM keys.
	pemBody := "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEAtestsecretbody\n-----END RSA PRIVATE KEY-----"
	cmdRaw, err := json.Marshal(wire{
		"type":             "commandExecution",
		"id":               "cmd-sec",
		"command":          `curl -H "Authorization: Bearer sk-proj-superSecretToken123456" -H "Cookie: session=abc999" https://api.example.test`,
		"aggregatedOutput": "OPENAI_API_KEY=sk-proj-abc1234567890xyz\nGH=ghp_1234567890abcdef1234567890\nGGL=AIzaSyDummyGoogleKey1234567890123\nAWS=AKIAIOSFODNN7EXAMPLE\nDB_PASSWORD=\"hunter2secret\"\nSAFE_REF=$OPENAI_API_KEY\n" + pemBody,
		"status":           "completed",
	})
	if err != nil {
		t.Fatal(err)
	}
	cmdEntry, ok := displayFor(cmdRaw, "t1", full)
	if !ok {
		t.Fatal("expected commandExecution entry")
	}
	for _, secret := range []string{
		"sk-proj-superSecretToken123456",
		"session=abc999",
		"sk-proj-abc1234567890xyz",
		"ghp_1234567890abcdef1234567890",
		"AIzaSyDummyGoogleKey1234567890123",
		"AKIAIOSFODNN7EXAMPLE",
		"hunter2secret",
		"MIIEowIBAAKCAQEAtestsecretbody",
	} {
		if strings.Contains(cmdEntry.ToolDetail, secret) || strings.Contains(cmdEntry.ToolOutput, secret) {
			t.Fatalf("commandExecution leaked secret %q: detail=%q output=%q", secret, cmdEntry.ToolDetail, cmdEntry.ToolOutput)
		}
	}
	if !strings.Contains(cmdEntry.ToolDetail, "[REDACTED]") || !strings.Contains(cmdEntry.ToolOutput, "[REDACTED PRIVATE KEY]") {
		t.Fatalf("expected redaction markers in detail/output, got detail=%q output=%q", cmdEntry.ToolDetail, cmdEntry.ToolOutput)
	}
	if !strings.Contains(cmdEntry.ToolOutput, "SAFE_REF=$OPENAI_API_KEY") {
		t.Fatalf("shell env placeholder should be preserved, got output=%q", cmdEntry.ToolOutput)
	}

	// 2. MCP plain-text result & error message redaction.
	mcpRaw, err := json.Marshal(wire{
		"type":   "mcpToolCall",
		"id":     "mcp-sec",
		"server": "github",
		"tool":   "fetch",
		"result": wire{
			"content": []wire{{
				"type": "text",
				"text": "token=github_pat_1234567890abcdef123456 glpat-gitlabsecret12345 xoxb-1234567890-slacktoken",
			}},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	mcpEntry, ok := displayFor(mcpRaw, "t1", full)
	if !ok {
		t.Fatal("expected mcpToolCall entry")
	}
	for _, secret := range []string{"github_pat_1234567890abcdef123456", "glpat-gitlabsecret12345", "xoxb-1234567890-slacktoken"} {
		if strings.Contains(mcpEntry.ToolOutput, secret) {
			t.Fatalf("MCP plain-text output leaked %q: %q", secret, mcpEntry.ToolOutput)
		}
	}
	mcpErrOut := formatMCPOutput(nil, "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3OCJ9.sig1234567890", maxToolOutputBytes)
	if strings.Contains(mcpErrOut, "eyJhbGciOiJIUzI1NiJ9") || !strings.Contains(mcpErrOut, "[REDACTED]") {
		t.Fatalf("MCP error message leaked JWT: %q", mcpErrOut)
	}

	// 3. Reasoning & collabAgentToolCall redaction.
	reasonRaw := json.RawMessage(`{"type":"reasoning","id":"r-sec","summary":["Found api_key: myPlaintextSecret99 and -----BEGIN EC PRIVATE KEY-----\ntruncated"]}`)
	reasonEntry, ok := displayFor(reasonRaw, "t1", full)
	if !ok || strings.Contains(reasonEntry.Text, "myPlaintextSecret99") || strings.Contains(reasonEntry.Text, "truncated") {
		t.Fatalf("reasoning leaked secret or dangling PEM: %+v", reasonEntry)
	}
	collabRaw := json.RawMessage(`{"type":"collabAgentToolCall","id":"c-sec","tool":"delegate","prompt":"use token=gho_abcdef1234567890","agentsStates":{"a":{"status":"done","message":"password=topsecretpass"}}}`)
	collabEntry, ok := displayFor(collabRaw, "t1", full)
	if !ok || strings.Contains(collabEntry.ToolDetail, "gho_abcdef1234567890") || strings.Contains(collabEntry.ToolOutput, "topsecretpass") {
		t.Fatalf("collabAgentToolCall leaked secret: %+v", collabEntry)
	}

	// 4. Streaming delta redaction (reasoning & command outputDelta).
	var rDelta notification
	if err := json.Unmarshal([]byte(`{"method":"item/reasoning/textDelta","params":{"threadId":"t1","turnId":"u1","itemId":"r1","delta":"Bearer sk-ant-streamSecret999999"}}`), &rDelta); err != nil {
		t.Fatal(err)
	}
	rEvt := rDelta.eventFor("t1", full)
	rItem := rEvt["item"].(entry)
	if strings.Contains(rItem.Text, "sk-ant-streamSecret999999") || !strings.Contains(rItem.Text, "[REDACTED]") {
		t.Fatalf("reasoning delta leaked secret: %+v", rItem)
	}

	var cDelta notification
	if err := json.Unmarshal([]byte(`{"method":"item/commandExecution/outputDelta","params":{"threadId":"t1","turnId":"u1","itemId":"c1","delta":"API_KEY=supersecret999\n"}}`), &cDelta); err != nil {
		t.Fatal(err)
	}
	cEvt := cDelta.eventFor("t1", full)
	cItem := cEvt["item"].(entry)
	if strings.Contains(cItem.ToolOutput, "supersecret999") || !strings.Contains(cItem.ToolOutput, "[REDACTED]") {
		t.Fatalf("command outputDelta leaked secret: %+v", cItem)
	}
}

func TestActionSixImagesOver7MiBHTTPBody(t *testing.T) {
	acct := desktopAccount{Type: "chatgpt", Email: "owner@example.test"}
	gw := gateway{
		last:    make(map[string]lastSync),
		dir:     t.TempDir(),
		updated: time.Now(),
		cached: Overview{
			Connected: true, desktop: true, account: acct.key(),
			Chats: []Chat{{ID: "t1"}, {ID: "other-thread"}},
		},
	}
	gw.issue()
	tok, devID, err := gw.pair(gw.offer.Code, "iphone")
	if err != nil {
		t.Fatal(err)
	}
	if err := gw.setAccess(devID, "other-thread"); err != nil {
		t.Fatal(err)
	}

	// Build 6 valid ~1.1 MiB JPEG payloads -> base64 JSON body > 8.8 MiB (above old 7 MiB cap, below 16 MiB cap).
	baseJPEG := makeTestJPEG(t)
	padded := make([]byte, 1100<<10)
	copy(padded, baseJPEG)
	if !supportedImage(padded, true) {
		t.Fatal("expected padded test JPEG to pass supportedImage upload validation")
	}
	payload := action{
		Kind:      "start",
		Thread:    "t1",
		Turn:      "u1",
		RequestID: random(16),
		Images:    [][]byte{padded, padded, padded, padded, padded, padded},
	}
	body, err := json.Marshal(payload)
	if err != nil {
		t.Fatal(err)
	}
	if len(body) <= 7<<20 || len(body) >= 16<<20 {
		t.Fatalf("expected 6-image JSON body between 7 MiB and 16 MiB, got %d bytes", len(body))
	}

	req := httptest.NewRequest("POST", "https://gateway/v1/action", bytes.NewReader(body))
	req.RemoteAddr = "127.0.0.1:10002"
	req.Header.Set("Authorization", "Bearer "+tok)
	rec := httptest.NewRecorder()
	gw.mobile(rec, req)
	// Must pass MaxBytesReader + JSON decode + action.validate() (all 6 images) and reach scope authorization (403, not 400).
	if rec.Code != 403 {
		t.Fatalf("expected 6-image >7 MiB payload to pass HTTP decode & validation (reach 403 scope check), got %d", rec.Code)
	}

	// Verify payloads exceeding 16 MiB are still rejected with 400.
	oversized := append([]byte(`{"kind":"start","thread":"t1","text":"`), bytes.Repeat([]byte("a"), 16<<20)...)
	oversized = append(oversized, []byte(`"}`)...)
	overReq := httptest.NewRequest("POST", "https://gateway/v1/action", bytes.NewReader(oversized))
	overReq.RemoteAddr = "127.0.0.1:10002"
	overReq.Header.Set("Authorization", "Bearer "+tok)
	overRec := httptest.NewRecorder()
	gw.mobile(overRec, overReq)
	if overRec.Code != 400 {
		t.Fatalf("expected >16 MiB payload to be rejected with 400, got %d", overRec.Code)
	}
}
