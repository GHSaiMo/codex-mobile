package main

import (
	"encoding/json"
	"net/http"
	"time"
)

type notification struct {
	ID     json.RawMessage
	Method string
	Params struct {
		reviewFields
		ThreadSettings                              threadSettings
		Plan                                        []planStep
		ThreadID, TurnID, ItemID, Delta, ThreadName string
		Turn                                        rawTurn
		Item                                        json.RawMessage
		TokenUsage                                  struct {
			Last               struct{ TotalTokens, InputTokens, CachedInputTokens, OutputTokens, ReasoningOutputTokens int64 }
			Total              struct{ TotalTokens int64 }
			ModelContextWindow int64
		}
	}
}

// Ignore unfamiliar payload shapes without dropping the event stream.
// Discard the whole payload on a type error, especially for approval requests.
func (n *notification) UnmarshalJSON(raw []byte) error {
	var envelope struct {
		ID     json.RawMessage
		Method string
		Params json.RawMessage
	}
	if err := json.Unmarshal(raw, &envelope); err != nil {
		return err
	}
	*n = notification{ID: envelope.ID, Method: envelope.Method}
	if len(envelope.Params) > 0 && json.Unmarshal(envelope.Params, &n.Params) != nil {
		*n = notification{Method: envelope.Method}
	}
	return nil
}

func (n notification) event(thread string) wire {
	return n.eventFor(thread, access{})
}

func (n notification) eventFor(thread string, a access) wire {
	p := n.Params
	if p.ThreadID != thread || thread == "" {
		return nil
	}
	switch n.Method {
	case "turn/started", "turn/completed":
		if p.Turn.ID != "" {
			return wire{"kind": "turn", "turn": p.Turn.viewFor(a)}
		}
	case "item/started", "item/completed":
		if p.TurnID == "" {
			return nil
		}
		item, ok := displayFor(p.Item, p.TurnID, a)
		if n.Method == "item/started" && (item.Role == "assistant" || item.Role == "plan") {
			// A provider can recycle an item ID after steering. An empty
			// start is an explicit boundary, not a zero-length delta.
			if item.Text == "" {
				return wire{"kind": "textStart", "turnId": p.TurnID, "item": item}
			}
			return wire{"kind": "item", "turnId": p.TurnID, "item": item, "textStart": true}
		}
		if ok {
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
	case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
		if p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		chunk := redactSecrets(redactHomePrefix(stripUnsafeControl(p.Delta, true)))
		if chunk == "" {
			return nil
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: "reasoning", Text: chunk}}
	case "item/commandExecution/outputDelta":
		if !a.allowsCommandDetails() || p.TurnID == "" || p.ItemID == "" || p.Delta == "" {
			return nil
		}
		chunk := truncateUTF8(redactSecrets(redactHomePrefix(stripUnsafeControl(p.Delta, true))), maxToolOutputBytes)
		if chunk == "" {
			return nil
		}
		return wire{"kind": "delta", "turnId": p.TurnID, "item": entry{ID: p.ItemID, Role: "activity", ToolKind: "command", ToolOutput: chunk}}
	case "thread/settings/updated":
		return wire{"kind": "settings", "settings": p.ThreadSettings.visible()}
	case "turn/plan/updated":
		return planEvent(p.TurnID, p.Plan)
	case "thread/tokenUsage/updated":
		u := p.TokenUsage
		if p.TurnID == "" || u.Last.TotalTokens < 0 || u.ModelContextWindow <= 0 {
			return nil
		}
		return wire{"kind": "usage", "turnId": p.TurnID, "tokens": u.Last.TotalTokens, "window": u.ModelContextWindow,
			"input": u.Last.InputTokens, "cached": u.Last.CachedInputTokens, "output": u.Last.OutputTokens, "reasoning": u.Last.ReasoningOutputTokens, "total": u.Total.TotalTokens}
	case "thread/queue/changed":
		return wire{"kind": "queue"}
	case "thread/goal/cleared", "thread/goal/updated":
		return wire{"kind": "goal"}
	case "thread/status/changed":
		return wire{"kind": "changed"}
	case "thread/name/updated":
		evt := wire{"kind": "changed"}
		if title := cleanThreadTitle(p.ThreadName); title != "" {
			evt["title"] = title
		}
		return evt
	}
	return nil
}

// Bound cumulative streamed command output per item so noisy commands cannot
// flood a mobile SSE/NDJSON stream.
type outputLimiter struct {
	sent map[string]int
}

func (l *outputLimiter) trim(e wire) (wire, bool) {
	item, ok := e["item"].(entry)
	if !ok || item.ToolKind != "command" || item.ToolOutput == "" {
		return e, true
	}
	if l.sent == nil {
		l.sent = make(map[string]int)
	}
	used, exists := l.sent[item.ID]
	if !exists && len(l.sent) >= 256 {
		return nil, false
	}
	remaining := maxToolOutputBytes - used
	if remaining <= 0 {
		return nil, false
	}
	if len(item.ToolOutput) > remaining {
		item.ToolOutput = truncateUTF8(item.ToolOutput, remaining)
		l.sent[item.ID] = maxToolOutputBytes
	} else {
		l.sent[item.ID] = used + len(item.ToolOutput)
	}
	e["item"] = item
	return e, item.ToolOutput != ""
}

// One device stream owns one App Server subscription. Fetch history after
// resume so an event while the app opens a conversation is covered by the page.
func (g *gateway) events(w http.ResponseWriter, r *http.Request, c *rpc, device string, a access, tid string) {
	var early []wire
	var partial pendingText
	stale := false
	c.observe = func(n notification) {
		if n.Method == "account/updated" {
			stale = true
		}
		if n.Method == "thread/section/changed" || n.Method == "project/changed" || n.Method == "thread/project/updated" {
			g.invalidate()
		}
		if n.Method == "thread/tokenUsage/updated" || n.Method == "turn/plan/updated" || n.Method == "thread/settings/updated" {
			if e := n.eventFor(tid, a); e != nil {
				early = append(early, e)
			}
		}
		switch n.Method {
		case "item/started", "item/completed", "item/agentMessage/delta", "item/plan/delta", "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
			e := n.eventFor(tid, a)
			if item, ok := e["item"].(entry); ok {
				if (n.Method == "item/started" && item.Changes) || len(item.ask) > 0 || len(item.answered) > 0 {
					early = append(early, e)
				}
				if len(item.ask) == 0 && (item.Role == "assistant" || item.Role == "plan" || item.Role == "reasoning") {
					partial.observe(n.Params.TurnID, item, e["kind"] == "delta")
				}
			}
		}
		if e := n.reviewEvent(tid, a, c.pid); e != nil {
			early = append(early, e)
		}
	}
	supports := c.supportsModes()
	settings, err := c.resumeSettings(tid)
	if err != nil {
		fail(w, err)
		return
	}
	if err := g.checkOwner(c, device, a); err != nil {
		fail(w, err)
		return
	}
	initial, err := c.historyFor(tid, "", a)
	if err != nil {
		fail(w, err)
		return
	}
	c.observe = nil
	partial.merge(initial)
	partial = pendingText{}
	if stale {
		// account/updated can also mean a token refresh. Discard this
		// snapshot and require a new, fully checked subscription.
		g.invalidate()
		fail(w, errDesktopUnavailable)
		return
	}
	c.ws.SetReadDeadline(time.Time{})
	w.Header().Set("Content-Type", "application/x-ndjson")
	controller := http.NewResponseController(w)
	send := func(event wire) bool {
		if g.access(device) != a || !g.routeAllowsReq(r, device) {
			return false
		}
		_ = controller.SetWriteDeadline(time.Now().Add(20 * time.Second))
		return json.NewEncoder(w).Encode(event) == nil && controller.Flush() == nil
	}
	snap := wire{
		"kind":             "snapshot",
		"history":          initial,
		"canReadChanges":   a.Changes,
		"canSearchFiles":   a.Files,
		"canReadWorkspace": a.Workspace && a.Files,
		"canReadDocuments": a.permitsWorkspace(tid, "document"),
		"canCompact":       a.Compact,
		"settings":         settings.visible(),
		"canSwitchMode":    supports,
		"canFork":          a.Scope == "*",
		"isFork":           settings.isFork,
	}
	if settings.forkedFromID != "" && a.Scope == "*" {
		snap["forkParentId"] = settings.forkedFromID
	}
	if !send(snap) {
		return
	}
	var latest turn
	if len(initial.Turns) > 0 {
		latest = initial.Turns[len(initial.Turns)-1]
	}
	questions := questionsFor(tid, c.pid, latest)
	for _, r := range questions.pending() {
		if !send(wire{"kind": "review", "review": r}) {
			return
		}
	}
	deliver := func(e wire) bool {
		if !send(e) {
			return false
		}
		for _, change := range questions.changes(e) {
			if !send(change) {
				return false
			}
		}
		return true
	}
	for _, e := range early {
		if !deliver(e) {
			return
		}
	}
	stop := make(chan struct{})
	defer close(stop)
	updates := make(chan wire, 32)
	go func() {
		defer close(updates)
		var outLimit outputLimiter
		for {
			var n notification
			if c.ws.ReadJSON(&n) != nil {
				return
			}
			if n.Method == "account/updated" || ((n.Method == "thread/archived" || n.Method == "thread/deleted") && n.Params.ThreadID == tid) {
				if n.Method == "thread/archived" || n.Method == "thread/deleted" {
					g.forgetThread(tid)
				}
				g.invalidate()
				return
			}
			if n.Method == "thread/readState/changed" || n.Method == "thread/name/updated" ||
				n.Method == "thread/section/changed" || n.Method == "project/changed" || n.Method == "thread/project/updated" {
				g.invalidate()
			}
			e := n.reviewEvent(tid, a, c.pid)
			if e == nil {
				e = n.eventFor(tid, a)
				if e != nil && n.Method == "item/commandExecution/outputDelta" {
					var keep bool
					e, keep = outLimit.trim(e)
					if !keep {
						e = nil
					}
				}
			}
			if e != nil {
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
			if !ok || !deliver(e) {
				return
			}
			if e["kind"] == "turn" {
				g.invalidate()
			}
		}
	}
}
