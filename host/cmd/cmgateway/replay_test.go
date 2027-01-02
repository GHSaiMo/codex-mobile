package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestReplayStartBoundary(t *testing.T) {
	var n notification
	n.Params.ThreadID = "chat"
	n.Params.TurnID = "one"
	n.Method = "item/started"
	for _, kind := range []string{"agentMessage", "plan"} {
		n.Params.Item, _ = json.Marshal(wire{"type": kind, "id": "a", "text": ""})
		if e := n.event("chat"); e["kind"] != "textStart" || e["turnId"] != "one" || e["item"].(entry).ID != "a" || n.event("other") != nil {
			t.Fatal("empty text boundary", e)
		}
		n.Params.Item, _ = json.Marshal(wire{"type": kind, "id": "a", "text": "partial"})
		if e := n.event("chat"); e["kind"] != "item" || e["textStart"] != true || e["item"].(entry).Text != "partial" {
			t.Fatal("text state", e)
		}
	}
	n.Params.Item = json.RawMessage(`{"id":"private","type":"reasoning","text":"hidden"}`)
	if n.event("chat") != nil {
		t.Fatal("forwarded unsupported text")
	}
	n.Params.Item = json.RawMessage(`{"id":"a","type":"agentMessage","text":""}`)
	n.Method = "item/completed"
	if n.event("chat") != nil {
		t.Fatal("empty completion reset a message")
	}
}

func TestPendingTextMergesOnlyUnpersistedCurrentItems(t *testing.T) {
	var p pendingText
	feed := func(turn, id, role, text string, d bool) { p.observe(turn, entry{ID: id, Role: role, Text: text}, d) }
	feed("past", "a", "assistant", "old", false)
	feed("live", "a", "assistant", "discard", true)
	feed("live", "a", "assistant", "", false)
	feed("live", "a", "assistant", "新", true)
	feed("live", "a", "assistant", "回复", true)
	feed("live", "b", "plan", "one", false)
	feed("live", "b", "plan", " two", true)
	feed("live", "c", "assistant", "wrong", false)
	feed("live", "d", "assistant", "", false)
	feed("live", "e", "activity", "hidden", true)
	feed("live", "a", "plan", "invalid", true)
	feed("live", "user", "assistant", "wrong", true)
	feed("live", "large", "assistant", strings.Repeat("!", (2<<20)+1), true)
	h := history{Turns: []turn{
		{ID: "past", Status: "completed"},
		{ID: "live", Status: "inProgress", Items: []entry{{ID: "user", Role: "user", Text: "question"}, {ID: "c", Role: "assistant", Text: "saved"}}},
	}}
	p.merge(h)
	p.merge(h)
	v := h.Turns[1].Items
	if len(h.Turns[0].Items) != 0 || len(v) != 4 || v[0].Text != "question" || v[1].Text != "saved" || v[2].Text != "新回复" || v[3].Text != "one two" {
		t.Fatal(h)
	}
	h.Turns[1] = turn{ID: "live", Status: "interrupted"}
	p.merge(h)
	if len(h.Turns[1].Items) > 0 {
		t.Fatal("replayed aborted response")
	}
}

func TestPendingTextSizeAccountingAcrossResetsAndRejections(t *testing.T) {
	var p pendingText
	chunk := strings.Repeat("a", 512<<10) // 512 KiB
	// Repeated non-delta resets of the same item must not inflate p.size past 2 MiB.
	for range 10 {
		p.observe("turn-1", entry{ID: "a1", Role: "assistant", Text: chunk}, false)
	}
	// Role mismatch must be rejected without charging p.size.
	for range 10 {
		p.observe("turn-1", entry{ID: "a1", Role: "plan", Text: chunk}, true)
	}
	if p.size != len(chunk) {
		t.Fatalf("expected p.size=%d after resets/rejections, got %d", len(chunk), p.size)
	}
	// Subsequent distinct item must still fit cleanly within the 2 MiB budget.
	p.observe("turn-1", entry{ID: "a2", Role: "assistant", Text: "tail"}, true)
	live := turn{ID: "turn-1", Status: "inProgress"}
	p.mergeTurn(&live)
	if len(live.Items) != 2 || live.Items[1].ID != "a2" || live.Items[1].Text != "tail" {
		t.Fatalf("expected both items merged cleanly, got %+v", live.Items)
	}
}
