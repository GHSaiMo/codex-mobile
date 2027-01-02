package main

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func TestPushReplyReadStopsOnVisibilityChange(t *testing.T) {
	for _, method := range []string{"account/updated", "thread/archived", "thread/deleted"} {
		t.Run(method, func(t *testing.T) {
			withOwnerProbe(t, func(ws *websocket.Conn) {
				var req struct{ ID int }
				if err := ws.ReadJSON(&req); err != nil {
					t.Error(err)
					return
				}
				ws.WriteJSON(wire{"method": method, "params": wire{"threadId": "one"}})
				ws.WriteJSON(wire{"id": req.ID, "result": wire{"goal": nil}})
			}, func(c *rpc) {
				conn := newMuxedWSConn(c, 2)
				defer conn.Close()
				read := conn.replyReader()
				if err := read(context.Background(), "thread/goal/get", wire{"threadId": "one"}, nil); err != errChanged {
					t.Fatalf("accepted a result after %s: %v", method, err)
				}
			})
		})
	}
}

func TestPushReplyTracksOnlyVisibleTurns(t *testing.T) {
	ctx := context.Background()
	now := time.Unix(100, 0)
	var events []pushPayload
	channel := pushChannel{Type: pushChannelTypeBark, Enabled: true}
	pm := &pushManager{
		settings:   newPushSettingsStore(""),
		channels:   &pushChannelStore{channels: []pushChannel{channel}},
		dedup:      newPushDedupCache(func() time.Time { return now }),
		nowFunc:    func() time.Time { return now },
		onDispatch: func(p pushPayload) { events = append(events, p) },
	}
	thread := threadSummary{ID: "thread-99", Name: "Demo", UpdatedAt: 100}
	turnID := "first"
	var reads []string
	read := func(_ context.Context, method string, params, out any) error {
		args := params.(wire)
		if method != "thread/list" && args["threadId"] != thread.ID {
			t.Fatalf("read wrong thread: %v", args)
		}
		reads = append(reads, method)
		switch method {
		case "thread/turns/list":
			if args["limit"] != 1 || args["sortDirection"] != "desc" || args["deferImages"] != true {
				t.Fatalf("want latest turn without images: %v", args)
			}
			switch args["itemsView"] {
			case "notLoaded":
				return json.Unmarshal([]byte(`{"data":[{"id":"`+turnID+`","status":"inProgress"}]}`), out)
			case "summary":
				return json.Unmarshal([]byte(`{"data":[{"id":"`+turnID+`","status":"completed","items":[{"type":"agentMessage","phase":"final_answer","text":"private reply"}]}]}`), out)
			}
		case "thread/list":
			if args["ancestorThreadId"] != thread.ID || args["currentAccountOnly"] != true || args["archived"] != false {
				t.Fatalf("unscoped subagent lookup: %v", args)
			}
			return json.Unmarshal([]byte(`{"data":[]}`), out)
		case "thread/queue/list":
			return json.Unmarshal([]byte(`{"data":[]}`), out)
		case "thread/goal/get":
			return json.Unmarshal([]byte(`{"goal":null}`), out)
		}
		t.Fatalf("unexpected read: %s %v", method, params)
		return nil
	}
	var pending map[string]watchedReply
	poll := func(status string) {
		thread.Status.Type = status
		pending = pm.reconcileReplies(ctx, read, pending, []threadSummary{thread})
	}
	poll("idle")
	active := wsRPCNotice{method: "thread/status/changed", params: json.RawMessage(`{"threadId":"thread-99","status":{"type":"active"}}`)}
	if !needsReplyPoll(active, pending) || needsReplyPoll(active, nil) {
		t.Fatal("retry a missing active thread only when reply alerts are enabled")
	}
	thread.ParentThreadID = "parent"
	poll("active")
	thread.ParentThreadID, thread.AttachedToThreadID = "", "parent"
	poll("active")
	thread.AttachedToThreadID, thread.Ephemeral = "", true
	poll("active")
	thread.Ephemeral = false
	pm.channels.channels[0].Events = []string{"approval"}
	poll("active")
	pm.channels.channels[0].Events = nil
	pm.settings.settings.NotifyCompleted = false
	poll("active")
	pm.settings.settings.NotifyCompleted = true
	if len(reads) != 0 || len(events) != 0 {
		t.Fatalf("unexpected reads or alerts for ineligible threads: %v %v", reads, events)
	}

	poll("active")
	poll("active")
	if len(reads) != 1 || needsReplyPoll(active, pending) {
		t.Fatalf("unchanged active thread should need only one turn header, got %v", reads)
	}
	poll("idle")
	now = now.Add(watcherActivePollInterval - time.Millisecond)
	poll("idle")
	turnID = "second"
	poll("active") // fast follow-up cancels the first reply
	turnID = "third"
	thread.UpdatedAt++
	poll("active") // queued turn with no intervening idle poll
	poll("idle")
	if len(events) != 0 || len(reads) != 3 {
		t.Fatalf("premature alert or missed turn change: %v %v", events, reads)
	}
	now = now.Add(watcherActivePollInterval)
	poll("idle")
	poll("idle")
	poll("active") // replay the same turn after a stale active snapshot
	poll("idle")
	now = now.Add(watcherActivePollInterval)
	poll("idle")
	if len(events) != 1 {
		t.Fatalf("want one verified reply, got %v", events)
	}
	got := events[0]
	if got.Category != pushCategoryCompleted || got.Title != "Codex 已回复" || got.ThreadID != thread.ID ||
		got.Meta.ThreadTitle != thread.Name || resolveClickURL(channel, got) != "codexmobile://thread/thread-99" ||
		strings.Contains(got.Body, "private") || got.Meta.CommandOrTarget != "" {
		t.Fatalf("wrong reply or link, or leaked reply text: %#v", got)
	}

	turnID = "fourth"
	for _, state := range []string{"notLoaded", "systemError", "unknown", ""} {
		poll("active")
		poll(state)
		poll("idle")
		now = now.Add(watcherActivePollInterval)
		poll("idle")
	}
	poll("active")
	poll("idle")
	pending = pm.reconcileReplies(ctx, read, pending, nil) // no longer on the visible page
	now = now.Add(watcherActivePollInterval)
	poll("idle")
	if len(events) != 1 {
		t.Fatalf("unavailable thread produced an alert: %v", events)
	}
}

func TestPushReplyRequiresFinalAnswerAndNoFurtherWork(t *testing.T) {
	const success = `{"data":[{"id":"turn","status":"completed","items":[{"type":"agentMessage","phase":"final_answer","text":"done"}]}]}`
	const empty = `{"data":[]}`
	const noGoal = `{"goal":null}`
	for _, tc := range []struct {
		name, turn, queue, goal string
		want                    bool
	}{
		{"final answer", success, empty, noGoal, true},
		{"completed goal", success, empty, `{"goal":{"status":"complete"}}`, true},
		{"different turn", strings.Replace(success, `"turn"`, `"other"`, 1), empty, noGoal, false},
		{"still running", strings.Replace(success, "completed", "inProgress", 1), empty, noGoal, false},
		{"interrupted", strings.Replace(success, "completed", "interrupted", 1), empty, noGoal, false},
		{"failed", strings.Replace(success, "completed", "failed", 1), empty, noGoal, false},
		{"progress", strings.Replace(success, "final_answer", "commentary", 1), empty, noGoal, false},
		{"partial", strings.Replace(success, "final_answer", "partial_answer", 1), empty, noGoal, false},
		{"no phase", strings.Replace(success, `"phase":"final_answer",`, "", 1), empty, noGoal, true},
		{"null phase", strings.Replace(success, `"final_answer"`, "null", 1), empty, noGoal, true},
		{"unknown phase", strings.Replace(success, "final_answer", "unrecognized", 1), empty, noGoal, false},
		{"async message", strings.Replace(success, `"phase":"final_answer"`, `"delivery":"async"`, 1), empty, noGoal, false},
		{"empty delivery", strings.Replace(success, `"phase":"final_answer"`, `"delivery":"","phase":"final_answer"`, 1), empty, noGoal, true},
		{"trailing activity", strings.Replace(success, `"done"}`, `"done"},{"type":"subAgentActivity"}`, 1), empty, noGoal, true},
		{"skip completion", strings.Replace(success, "done", "::SKIP_COMPLETION::", 1), empty, noGoal, false},
		{"skip notification", strings.Replace(success, "done", `{\"type\":\"skip_notification\"}`, 1), empty, noGoal, false},
		{"quiet heartbeat", strings.Replace(success, "done", "<decision>DONT_NOTIFY</decision>", 1), empty, noGoal, false},
		{"empty reply", strings.Replace(success, "done", " ", 1), empty, noGoal, false},
		{"no reply", `{"data":[{"id":"turn","status":"completed","items":[]}]}`, empty, noGoal, false},
		{"queued", success, `{"data":[{}]}`, noGoal, false},
		{"missing queue", success, "{}", noGoal, false},
		{"paused goal", success, empty, `{"goal":{"status":"paused"}}`, true},
		{"active goal", success, empty, `{"goal":{"status":"active"}}`, false},
		{"missing goal", success, empty, "{}", false},
		{"failed read", success, empty, "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			read := func(_ context.Context, method string, _, out any) error {
				reply := map[string]string{"thread/list": empty, "thread/turns/list": tc.turn, "thread/queue/list": tc.queue, "thread/goal/get": tc.goal}
				return json.Unmarshal([]byte(reply[method]), out)
			}
			if got := confirmedPushReply(context.Background(), read, "thread", "turn"); got != tc.want {
				t.Fatalf("got %v, want %v", got, tc.want)
			}
		})
	}
}

func TestPushReplyChecksAllSubagentPages(t *testing.T) {
	for _, tc := range []struct {
		name, second string
		want         bool
	}{
		{"active descendant", `{"data":[{"status":{"type":"active"}}]}`, false},
		{"idle descendants", `{"data":[{"status":{"type":"idle"}}]}`, true},
		{"missing status", `{"data":[{}]}`, false},
		{"repeated cursor", `{"data":[],"nextCursor":"more"}`, false},
		{"lookup failed", "", false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			calls := 0
			read := func(_ context.Context, method string, params, out any) error {
				calls++
				p := params.(wire)
				sources, _ := p["sourceKinds"].([]string)
				if method != "thread/list" || p["ancestorThreadId"] != "main" || p["currentAccountOnly"] != true ||
					p["archived"] != false || len(sources) != 1 || sources[0] != "subAgentThreadSpawn" {
					t.Fatalf("unexpected descendant lookup %s %v", method, p)
				}
				if calls == 1 {
					return json.Unmarshal([]byte(`{"data":[{"status":{"type":"idle"}}],"nextCursor":"more"}`), out)
				}
				if calls != 2 || p["cursor"] != "more" {
					t.Fatalf("unexpected page %d: %v", calls, p)
				}
				return json.Unmarshal([]byte(tc.second), out)
			}
			if got := pushSubagentsIdle(context.Background(), read, "main"); got != tc.want || calls != 2 {
				t.Fatalf("got idle=%v after %d reads, want %v after 2", got, calls, tc.want)
			}
		})
	}
}

func TestPushReplyPreservesTrackedTurnAcrossActiveRaceAndDuplicates(t *testing.T) {
	ctx := context.Background()
	now := time.Unix(200, 0)
	var events []pushPayload
	pm := &pushManager{
		settings:   newPushSettingsStore(""),
		channels:   &pushChannelStore{channels: []pushChannel{{Type: pushChannelTypeBark, Enabled: true}}},
		dedup:      newPushDedupCache(func() time.Time { return now }),
		nowFunc:    func() time.Time { return now },
		onDispatch: func(p pushPayload) { events = append(events, p) },
	}
	turnStatus := "inProgress"
	failHeader := false
	read := func(_ context.Context, method string, params, out any) error {
		switch method {
		case "thread/turns/list":
			args := params.(wire)
			if args["itemsView"] == "notLoaded" {
				if failHeader {
					return context.DeadlineExceeded
				}
				return json.Unmarshal([]byte(`{"data":[{"id":"turn-1","status":"`+turnStatus+`"}]}`), out)
			}
			return json.Unmarshal([]byte(`{"data":[{"id":"turn-1","status":"completed","items":[{"type":"agentMessage","phase":"final_answer","text":"done"}]}]}`), out)
		case "thread/queue/list", "thread/list":
			return json.Unmarshal([]byte(`{"data":[]}`), out)
		case "thread/goal/get":
			return errRPCMethodNotFound
		default:
			t.Fatalf("unexpected method %s", method)
			return nil
		}
	}

	activeOld := threadSummary{ID: "t1", Name: "Demo", UpdatedAt: 10}
	activeOld.Status.Type = "active"
	pending := pm.reconcileReplies(ctx, read, nil, []threadSummary{activeOld})
	if pending["t1"].turnID != "turn-1" {
		t.Fatalf("expected tracked turn, got %+v", pending)
	}

	// Transient timeout while UpdatedAt advances must not drop tracked state.
	activeMid := activeOld
	activeMid.UpdatedAt = 11
	failHeader = true
	pending = pm.reconcileReplies(ctx, read, pending, []threadSummary{activeMid})
	failHeader = false
	if pending["t1"].turnID != "turn-1" {
		t.Fatalf("timeout dropped tracked turn: %+v", pending)
	}

	// Turn completing between thread/list(active) and latestPushTurn must not drop tracked state.
	activeLate := activeOld
	activeLate.UpdatedAt = 12
	turnStatus = "completed"
	pending = pm.reconcileReplies(ctx, read, pending, []threadSummary{activeLate})
	if pending["t1"].turnID != "turn-1" {
		t.Fatalf("completed race dropped tracked turn: %+v", pending)
	}

	// Duplicate thread/list rows (fresh idle + stale active) must settle and fire once.
	idleNew := threadSummary{ID: "t1", Name: "Demo", UpdatedAt: 13}
	idleNew.Status.Type = "idle"
	pending = pm.reconcileReplies(ctx, read, pending, []threadSummary{idleNew, activeOld})
	now = now.Add(watcherActivePollInterval)
	pending = pm.reconcileReplies(ctx, read, pending, []threadSummary{idleNew, activeOld})
	if len(events) != 1 || events[0].ThreadID != "t1" {
		t.Fatalf("expected 1 confirmed reply with -32601 goal fallback, got %+v", events)
	}
}

func TestPushReplyGoalMethodNotFoundVsGenericRPCError(t *testing.T) {
	for _, tc := range []struct {
		name string
		err  error
		want bool
	}{
		{"method not found", errRPCMethodNotFound, true},
		{"generic rpc error", errRPC, false},
		{"changed visibility", errChanged, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			read := func(_ context.Context, method string, _, out any) error {
				switch method {
				case "thread/turns/list":
					return json.Unmarshal([]byte(`{"data":[{"id":"turn","status":"completed","items":[{"type":"agentMessage","phase":"final_answer","text":"ok"}]}]}`), out)
				case "thread/queue/list", "thread/list":
					return json.Unmarshal([]byte(`{"data":[]}`), out)
				case "thread/goal/get":
					return tc.err
				}
				return nil
			}
			if got := confirmedPushReply(context.Background(), read, "t1", "turn"); got != tc.want {
				t.Fatalf("got %v, want %v", got, tc.want)
			}
		})
	}

	// Verify muxedWSConn decodes JSON-RPC -32601 into errRPCMethodNotFound (wrapping errRPC).
	withOwnerProbe(t, func(ws *websocket.Conn) {
		var req struct{ ID int }
		if err := ws.ReadJSON(&req); err != nil {
			t.Error(err)
			return
		}
		_ = ws.WriteJSON(wire{"id": req.ID, "error": wire{"code": -32601, "message": "Method not found"}})
	}, func(c *rpc) {
		conn := newMuxedWSConn(c, 2)
		defer conn.Close()
		err := conn.call(context.Background(), "thread/goal/get", wire{"threadId": "one"}, nil)
		if !errors.Is(err, errRPCMethodNotFound) || !errors.Is(err, errRPC) {
			t.Fatalf("expected errRPCMethodNotFound wrapping errRPC, got %v", err)
		}
	})
}
