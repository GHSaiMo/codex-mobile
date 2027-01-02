package main

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"
)

func TestPushAsyncQuestionGroups(t *testing.T) {
	ctx := context.Background()
	var sent []pushPayload
	pm := &pushManager{
		settings: newPushSettingsStore(""), dedup: newPushDedupCache(nil),
		onDispatch: func(p pushPayload) { sent = append(sent, p) },
	}
	var w questionWatch
	chat := threadSummary{ID: "one", Name: "test"}
	chat.Status.Type = "active"
	turn, status, account := "turn-A", "inProgress", "acct"
	var items []wire
	ask := func(id string, secret bool) {
		items = append(items, wire{"id": id, "type": "agentMessage", "delivery": "async", "phase": "final_answer",
			"questions": []wire{{"title": "private question", "options": []string{"private A", "private B"}, "isSecret": secret}}})
	}
	answer := func(id string) {
		a, _ := json.Marshal([]questionAnswer{{Item: answerKey(id, 0), Question: "private question", Answer: "private A"}})
		items = append(items, wire{"id": "answer-" + id, "type": "userMessage",
			"content": []wire{{"type": "text", "text": answerOpen + string(a) + answerClose}}})
	}

	// One item per page exercises an answer arriving on the next page.
	reads := 0
	valid, finishDuringRead := true, false
	read := func(_ context.Context, method string, params, out any) error {
		q := params.(wire)
		if q["threadId"] != "one" {
			t.Fatal("unexpected thread")
		}
		var page wire
		switch method {
		case "thread/turns/list":
			if q["itemsView"] != "notLoaded" || q["limit"] != 1 || q["sortDirection"] != "desc" {
				t.Fatal(q)
			}
			page = wire{"itemsRevision": fmt.Sprint(len(items)), "data": []wire{{"id": turn, "status": status}}}
		case "thread/items/list":
			if q["turnId"] != turn || q["deferImages"] != true || q["deferOutput"] == nil || q["sortDirection"] != "asc" {
				t.Fatal(q)
			}
			reads++
			if finishDuringRead {
				status = "completed"
			}
			start := 0
			switch cursor := q["cursor"].(type) {
			case wire:
				for start < len(items) && items[start]["id"] != cursor["itemId"] {
					start++
				}
				if start == len(items) {
					return errRPC
				}
				start++
			case string:
				if _, err := fmt.Sscan(cursor, &start); err != nil {
					t.Fatal(err)
				}
			}
			page = wire{"data": []wire{}}
			if start < len(items) {
				page["data"] = []wire{{"turnId": turn, "item": items[start]}}
				if start+1 < len(items) {
					page["nextCursor"] = fmt.Sprint(start + 1)
				}
			}
		default:
			t.Fatal(method)
		}
		b, _ := json.Marshal(page)
		return json.Unmarshal(b, out)
	}
	poll := func(wantPending, wantSent int) {
		t.Helper()
		rows := []threadSummary{chat, chat}
		pm.reconcileThreads(ctx, account, rows)
		w.poll(ctx, pm, account, rows, read, func() bool { return valid })
		pm.checkDeferredApprovals()
		chats := []Chat{chat.card(nil)}
		pm.addPendingQuestions(chats, access{Account: account, Scope: "one"})
		if len(chats[0].PendingQuestionIDs) != wantPending || len(sent) != wantSent {
			t.Fatalf("got %d pending, %d sent, want %d and %d", len(chats[0].PendingQuestionIDs), len(sent), wantPending, wantSent)
		}
		if countPendingAttention(chats) != 0 {
			t.Fatal("async IDs changed the legacy count for blocking requests")
		}
		for _, a := range []access{{Account: account, Scope: "other"}, {Account: "someone else", Scope: "*"}} {
			limited := []Chat{chat.card(nil)}
			pm.addPendingQuestions(limited, a)
			if len(limited[0].PendingQuestionIDs) > 0 {
				t.Fatal("leaked pending question")
			}
		}
	}
	ask("old", false)
	poll(1, 0) // baseline
	answer("old")
	ask("first", false)
	poll(1, 1)
	ask("second", false)
	poll(2, 2)
	before := reads
	poll(2, 2)
	if before != reads {
		t.Fatal("rescanned unchanged history")
	}
	answer("first")
	ask("already-answered", false)
	answer("already-answered")
	ask("secret", true)
	items = append(items, wire{"id": "plain", "type": "agentMessage", "text": "Choose?\n- A\n- B"})
	poll(1, 2)
	if pm.threads["one"].State != "running" {
		t.Fatal("async question changed real thread status")
	}
	for _, p := range sent {
		if p.ThreadID != "one" || p.Category != pushCategoryQuestion || strings.Contains(fmt.Sprintf("%+v %+v", p, p.Meta), "private") {
			t.Fatal("wrong push or private data")
		}
	}

	turn, items = "turn-B", nil
	ask("second", false)
	poll(1, 3) // provider reused an item ID in a new turn
	status = "completed"
	poll(0, 3)
	account, turn, status = "another", "turn-C", "inProgress"
	poll(1, 3) // account change seeds silently
	valid = false
	ask("third", false)
	poll(0, 3)
	valid = true
	poll(2, 4)

	// A transport reconnect must neither replay old groups nor silently seed new ones.
	w.disconnect()
	pm.clearPendingQuestions()
	ask("offline", false)
	poll(3, 5)
	w.disconnect()
	poll(3, 5)
	// A read raced turn completion. Do not publish a stale form or alert.
	ask("too-late", false)
	finishDuringRead = true
	poll(0, 5)
}

func TestAsyncQuestionDelayedPush(t *testing.T) {
	now := time.Unix(100, 0)
	sent := 0
	pm := &pushManager{
		settings: newPushSettingsStore(""), dedup: newPushDedupCache(nil),
		nowFunc: func() time.Time { return now }, onDispatch: func(p pushPayload) { sent++ },
		threads:  map[string]watchedThreadState{"one": {State: "running"}},
		deferred: map[string]*deferredPushApproval{},
	}
	defer pm.closeDeferred()
	for _, id := range []string{"answered", "pending"} {
		pm.scheduleDeferredApproval(asyncPushPrefix+id, pushPayload{ThreadID: "one", Category: pushCategoryQuestion}, time.Second)
	}
	pm.cancelDeferredApproval("one")
	now = now.Add(time.Minute)
	pm.questionIDs = map[string][]string{"one": nil}
	pm.checkDeferredApprovals()
	if sent != 0 || !pm.hasDeferred() {
		t.Fatal("a failed read lost the delayed notification")
	}
	pm.questionIDs = map[string][]string{"one": {"pending"}}
	pm.checkDeferredApprovals()
	if sent != 1 || pm.hasDeferred() || !pm.dedup.IsNotified(asyncPushPrefix+"pending", pushDedupTTL) {
		t.Fatal("delayed push must check the specific group even while the task continues")
	}
}

func TestAsyncQuestionScopeAndEvents(t *testing.T) {
	for _, item := range []string{`{"type":"userMessage"}`, `{"type":"agentMessage","delivery":"async"}`} {
		if !questionUpdate(wsRPCNotice{method: "item/completed", params: json.RawMessage(`{"item":` + item + `}`)}) {
			t.Fatal("missed prompt or answer")
		}
	}
	if questionUpdate(wsRPCNotice{method: "item/completed", params: json.RawMessage(`{"item":{"type":"agentMessage"}}`)}) {
		t.Fatal("ordinary message")
	}
	pm := &pushManager{}
	var w questionWatch
	threads := []threadSummary{{ID: "child", ParentThreadID: "one"}, {ID: "attached", AttachedToThreadID: "one"}, {ID: "temporary", Ephemeral: true}, {ID: "idle"}}
	for i := 0; i < 3; i++ {
		threads[i].Status.Type = "active"
	}
	w.poll(context.Background(), pm, "acct", threads, func(context.Context, string, any, any) error { t.Fatal("read outside scope"); return nil }, func() bool { return true })
}

func TestAsyncQuestionBusyTurnRetriesIncrementally(t *testing.T) {
	items := []wire{
		{"id": "q1", "type": "agentMessage", "delivery": "async", "phase": "final_answer",
			"questions": []wire{{"title": "Choose?", "options": []string{"A", "B"}}}},
	}
	injectedTool := false
	read := func(_ context.Context, method string, params, out any) error {
		q := params.(wire)
		switch method {
		case "thread/turns/list":
			b, _ := json.Marshal(wire{"itemsRevision": fmt.Sprint(len(items)), "data": []wire{{"id": "turn-1", "status": "inProgress"}}})
			return json.Unmarshal(b, out)
		case "thread/items/list":
			start := 0
			if cur, ok := q["cursor"].(wire); ok {
				for start < len(items) && items[start]["id"] != cur["itemId"] {
					start++
				}
				start++
			}
			var data []wire
			for _, it := range items[start:] {
				data = append(data, wire{"turnId": "turn-1", "item": it})
			}
			// Simulate a new tool item arriving mid-poll so the first head recheck sees a newer revision.
			if !injectedTool {
				injectedTool = true
				items = append(items, wire{"id": "tool-2", "type": "commandExecution"})
			}
			if data == nil {
				data = []wire{}
			}
			b, _ := json.Marshal(wire{"data": data})
			return json.Unmarshal(b, out)
		default:
			t.Fatalf("unexpected method %s", method)
			return nil
		}
	}
	var w watchedQuestions
	if !w.update(context.Background(), read, "one") {
		t.Fatal("busy turn with one incremental revision bump should recover without dropping pending questions")
	}
	if got := w.set.pending(); len(got) != 1 || got[0].SourceItem != "q1" || w.revision != "2" || w.anchor != "tool-2" {
		t.Fatalf("unexpected state after catch-up: pending=%+v rev=%q anchor=%q", got, w.revision, w.anchor)
	}
}
