package main

import "strings"

// On subscription the server can replay a partially streamed reply as an
// item/started notification while the history request is in flight. The page
// can omit that item entirely. Buffer public text only until the page arrives.
type partialMessage struct {
	turn, id, role string
	text           strings.Builder
}
type pendingText struct {
	ordered []*partialMessage
	size    int
}

func (p *pendingText) observe(turn string, item entry, delta bool) {
	if turn == "" || item.ID == "" || (item.Role != "assistant" && item.Role != "plan" && item.Role != "reasoning") {
		return
	}
	const maxPendingBytes = 2 << 20
	for i := len(p.ordered) - 1; i >= 0; i-- {
		m := p.ordered[i]
		if m.turn == turn && m.id == item.ID {
			if m.role != item.Role {
				return
			}
			// Bound the transient replay separately from normal incremental delivery.
			nextSize := p.size + len(item.Text)
			if !delta {
				nextSize -= m.text.Len()
			}
			if nextSize > maxPendingBytes {
				return
			}
			if !delta {
				m.text.Reset()
			}
			m.text.WriteString(item.Text)
			p.size = nextSize
			return
		}
	}
	if len(p.ordered) >= 128 || p.size+len(item.Text) > maxPendingBytes {
		return
	}
	m := &partialMessage{turn: turn, id: item.ID, role: item.Role}
	m.text.WriteString(item.Text)
	p.ordered = append(p.ordered, m)
	p.size += len(item.Text)
}

func (p *pendingText) merge(h history) {
	if len(h.Turns) == 0 {
		return
	}
	p.mergeTurn(&h.Turns[len(h.Turns)-1])
}

func (p *pendingText) mergeTurn(live *turn) {
	if live == nil || live.Status != "inProgress" {
		return
	}
	for _, m := range p.ordered {
		if m.turn != live.ID || m.text.Len() == 0 {
			continue
		}
		present := false
		for _, item := range live.Items {
			if item.ID == m.id {
				present = true
				break
			}
		}
		// A persisted item wins. Never append deltas to a history item that may
		// already include the same text.
		if !present {
			live.Items = append(live.Items, entry{ID: m.id, Role: m.role, Text: m.text.String()})
		}
	}
}

func (p *pendingText) asEvents(turnID string) []wire {
	if len(p.ordered) == 0 {
		return nil
	}
	var out []wire
	for _, m := range p.ordered {
		if (turnID != "" && m.turn != turnID) || m.text.Len() == 0 {
			continue
		}
		out = append(out, wire{
			"kind":   "item",
			"turnId": m.turn,
			"item":   entry{ID: m.id, Role: m.role, Text: m.text.String()},
		})
	}
	return out
}
