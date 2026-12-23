package main

import (
	"encoding/json"
	"net/http"
	"time"
)

type notification struct {
	Method string
	Params struct {
		ThreadID, TurnID, ItemID, Delta string
		Turn                            rawTurn
		Item                            json.RawMessage
		TokenUsage                      struct {
			Last               struct{ TotalTokens int64 }
			ModelContextWindow int64
		}
	}
}

func (n notification) event(thread string) wire {
	p := n.Params
	if p.ThreadID != thread || thread == "" {
		return nil
	}
	switch n.Method {
	case "turn/started", "turn/completed":
		if p.Turn.ID != "" {
			return wire{"kind": "turn", "turn": p.Turn.view()}
		}
	case "item/started", "item/completed":
		if item, ok := display(p.Item); ok && p.TurnID != "" {
			return wire{"kind": "item", "turnId": p.TurnID, "item": item}
		}
	case "item/agentMessage/delta", "item/plan/delta":
		if p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		role := "assistant"
		if n.Method == "item/plan/delta" {
			role = "plan"
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: role, Text: p.Delta}}
	case "thread/tokenUsage/updated":
		return wire{"kind": "usage", "tokens": p.TokenUsage.Last.TotalTokens, "window": p.TokenUsage.ModelContextWindow}
	case "thread/queue/changed":
		return wire{"kind": "queue"}
	case "thread/goal/cleared", "thread/goal/updated":
		return wire{"kind": "goal"}
	case "thread/status/changed", "thread/name/updated":
		return wire{"kind": "changed"}
	}
	return nil
}

// One device stream owns one App Server subscription. Fetch history after
// resume so an event while the app opens a conversation is covered by the page.
func (g *gateway) events(w http.ResponseWriter, r *http.Request, c *rpc, device string, a access, tid string) {
	if err := c.resume(tid); err != nil {
		fail(w, err)
		return
	}
	initial, err := c.history(tid, "")
	if err != nil {
		fail(w, err)
		return
	}
	c.ws.SetReadDeadline(time.Time{})
	w.Header().Set("Content-Type", "application/x-ndjson")
	controller := http.NewResponseController(w)
	send := func(event wire) bool {
		if g.access(device) != a {
			return false
		}
		_ = controller.SetWriteDeadline(time.Now().Add(20 * time.Second))
		return json.NewEncoder(w).Encode(event) == nil && controller.Flush() == nil
	}
	if !send(wire{"kind": "snapshot", "history": initial}) {
		return
	}
	stop := make(chan struct{})
	defer close(stop)
	updates := make(chan wire, 32)
	go func() {
		defer close(updates)
		for {
			var n notification
			if c.ws.ReadJSON(&n) != nil {
				return
			}
			if n.Method == "account/updated" || (n.Method == "thread/archived" && n.Params.ThreadID == tid) {
				g.invalidate()
				return
			}
			if e := n.event(tid); e != nil {
				select {
				case updates <- e:
				case <-stop:
					return
				}
			}
		}
	}()
	ticker := time.NewTicker(8 * time.Second)
	defer ticker.Stop()
	renew := time.NewTimer(4 * time.Minute)
	defer renew.Stop()
	for {
		select {
		case <-r.Context().Done():
			return
		case <-renew.C:
			return
		case <-ticker.C:
			if !send(wire{"kind": "ping"}) {
				return
			}
		case e, ok := <-updates:
			if !ok || !send(e) {
				return
			}
			if e["kind"] == "turn" {
				g.invalidate()
			}
		}
	}
}
