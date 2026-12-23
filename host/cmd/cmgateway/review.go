package main

import (
	"bytes"
	"encoding/json"
	"slices"
	"strings"
	"time"
	"unicode"
)

// Restrict mobile replies to a currently pending message from the same
// server process. The client never chooses the underlying JSON-RPC ID.
const commandReview = "item/commandExecution/requestApproval"
const questionReview = "item/tool/requestUserInput"
const fileReview = "item/fileChange/requestApproval"
const resolved = "serverRequest/resolved"

type questionOption struct {
	Label       string `json:"label"`
	Description string `json:"description"`
}
type question struct {
	ID       string           `json:"id"`
	Header   string           `json:"header"`
	Question string           `json:"question"`
	IsSecret bool             `json:"isSecret"`
	IsOther  bool             `json:"isOther"`
	Options  []questionOption `json:"options"`
}
type reviewFields struct {
	RequestID                                             json.RawMessage
	Kind, Command, Cwd, Reason, EnvironmentID, ApprovalID string
	StartedAtMs                                           int64
	AdditionalPermissions, NetworkApprovalContext         json.RawMessage
	AvailableDecisions                                    []json.RawMessage
	Questions                                             []question
}
type review struct {
	ID        string     `json:"id"`
	Version   string     `json:"version"`
	Turn      string     `json:"turn"`
	Kind      string     `json:"kind"`
	Command   string     `json:"command,omitempty"`
	Directory string     `json:"directory,omitempty"`
	Reason    string     `json:"reason,omitempty"`
	Choices   []string   `json:"choices,omitempty"`
	Questions []question `json:"questions,omitempty"`
	rawID     json.RawMessage
}
type reviewReply struct {
	ID       string            `json:"id"`
	Version  string            `json:"version"`
	Decision string            `json:"decision"`
	Answers  map[string]string `json:"answers,omitempty"`
}

func (r review) result(reply reviewReply) (wire, error) {
	if r.ID != reply.ID || r.Version != reply.Version || r.Kind == "desktop" || r.ID == "" {
		return nil, errChanged
	}
	switch r.Kind {
	case "command":
		if !slices.Contains(r.Choices, reply.Decision) || len(reply.Answers) > 0 {
			return nil, errInput
		}
		return wire{"decision": reply.Decision}, nil
	case "questions":
		if reply.Decision != "answer" || len(reply.Answers) != len(r.Questions) {
			return nil, errInput
		}
		result := wire{}
		for _, q := range r.Questions {
			a := strings.TrimSpace(reply.Answers[q.ID])
			if a == "" || len(a) > 4000 {
				return nil, errInput
			}
			if !q.IsOther && len(q.Options) > 0 && !slices.ContainsFunc(q.Options, func(o questionOption) bool { return o.Label == a }) {
				return nil, errInput
			}
			result[q.ID] = wire{"answers": []string{a}}
		}
		return wire{"answers": result}, nil
	}
	return nil, errInput
}
func requestKey(tid string, id json.RawMessage) string {
	if len(id) == 0 || len(id) > 512 {
		return ""
	}
	var i int64
	var s string
	if bytes.Equal(id, []byte("null")) || (json.Unmarshal(id, &i) != nil && (json.Unmarshal(id, &s) != nil || s == "")) {
		return ""
	}
	return digest(append([]byte(tid+"\x00"), id...))
}
func printable(s string) bool {
	return strings.TrimSpace(s) != "" && len(s) <= 8192 && !strings.ContainsFunc(s, func(r rune) bool {
		return (unicode.IsControl(r) && r != '\n' && r != '\t') || unicode.In(r, unicode.Cf)
	})
}
func specified(raw json.RawMessage) bool { return len(raw) > 0 && !bytes.Equal(raw, []byte("null")) }
func (n notification) prompt(thread string, enabled bool, pid int) (review, bool) {
	p := n.Params
	switch n.Method {
	case commandReview, questionReview, fileReview, "item/permissions/requestApproval", "mcpServer/elicitation/request":
	default:
		return review{}, false
	}
	id := requestKey(thread, n.ID)
	if p.ThreadID != thread || thread == "" || p.TurnID == "" || id == "" {
		return review{}, false
	}
	r := review{ID: id, Turn: p.TurnID, Kind: "desktop", rawID: n.ID}
	if !enabled {
		return r, true
	}
	switch n.Method {
	case commandReview:
		if p.Kind != "command" || p.EnvironmentID != "local" || !printable(p.Command) || !printable(p.Cwd) ||
			specified(p.AdditionalPermissions) || specified(p.NetworkApprovalContext) || p.ItemID == "" || p.StartedAtMs <= 0 || (p.Reason != "" && !printable(p.Reason)) {
			return r, true
		}
		for _, raw := range p.AvailableDecisions {
			var choice string
			if json.Unmarshal(raw, &choice) == nil && (choice == "accept" || choice == "decline" || choice == "cancel") && !slices.Contains(r.Choices, choice) {
				r.Choices = append(r.Choices, choice)
			}
		}
		if len(r.Choices) == 0 {
			return r, true
		}
		r.Kind = "command"
		r.Command = p.Command
		r.Directory = p.Cwd
		r.Reason = p.Reason
	case questionReview:
		if len(p.Questions) == 0 || len(p.Questions) > 12 {
			return r, true
		}
		seen := map[string]bool{}
		for _, q := range p.Questions {
			if !printable(q.ID) || seen[q.ID] || q.IsSecret || !printable(q.Question) || (q.Header != "" && !printable(q.Header)) || len(q.Options) > 50 {
				return r, true
			}
			labels := map[string]bool{}
			for _, o := range q.Options {
				if !printable(o.Label) || strings.TrimSpace(o.Label) != o.Label || labels[o.Label] || (o.Description != "" && !printable(o.Description)) {
					return r, true
				}
				labels[o.Label] = true
			}
			seen[q.ID] = true
		}
		r.Kind = "questions"
		r.Questions = p.Questions
	default:
		return r, true
	}
	data, _ := json.Marshal([]any{pid, n.Method, p.ThreadID, p.ItemID, p.ApprovalID, p.StartedAtMs, r})
	r.Version = digest(data)
	return r, true
}
func (n notification) reviewEvent(thread string, enabled bool, pid int) wire {
	if n.Method == resolved && n.Params.ThreadID == thread {
		if id := requestKey(thread, n.Params.RequestID); id != "" {
			return wire{"kind": "resolved", "reviewID": id}
		}
	}
	if r, ok := n.prompt(thread, enabled, pid); ok {
		return wire{"kind": "review", "review": r}
	}
	return nil
}

func (g *gateway) answer(c *rpc, device string, a access, req action) (response, error) {
	var next response
	if !a.Review || req.Reply == nil {
		return next, errDenied
	}
	// Resuming via a fresh connection replays only outstanding requests.
	// Retain requests delivered before either RPC has returned.
	var pending review
	closed := false
	c.observe = func(n notification) {
		if n.Method == "account/updated" {
			closed = true
		}
		if n.Params.ThreadID != req.Thread {
			return
		}
		if n.Method == resolved && requestKey(req.Thread, n.Params.RequestID) == req.Reply.ID {
			closed = true
		}
		if n.Method == "turn/completed" && n.Params.Turn.ID == req.Turn {
			closed = true
		}
		if r, ok := n.prompt(req.Thread, true, c.pid); ok && r.ID == req.Reply.ID {
			pending = r
		}
	}
	if err := c.resume(req.Thread); err != nil {
		return next, err
	}
	var latest struct{ Data []rawTurn }
	if err := c.call("thread/turns/list", wire{"threadId": req.Thread, "limit": 1, "itemsView": "notLoaded", "sortDirection": "desc"}, &latest); err != nil {
		return next, err
	}
	if len(latest.Data) != 1 || latest.Data[0].ID != req.Turn || latest.Data[0].Status != "inProgress" {
		return next, errChanged
	}
	if c.accountKey() != a.Account {
		return next, errDenied
	}
	if closed || pending.Turn != req.Turn {
		return next, errChanged
	}
	result, err := pending.result(*req.Reply)
	if err != nil {
		return next, err
	}
	if g.access(device) != a {
		return next, errDenied
	}
	// Block repeated taps and two mobile clients racing on the same prompt.
	if !g.claim("review:" + pending.Version) {
		return next, errChanged
	}
	c.ws.SetWriteDeadline(time.Now().Add(3 * time.Second))
	if err := c.ws.WriteJSON(wire{"id": pending.rawID, "result": result}); err != nil {
		return next, err
	}
	c.ws.SetReadDeadline(time.Now().Add(5 * time.Second))
	for {
		var n notification
		if err := c.ws.ReadJSON(&n); err != nil {
			return next, err
		}
		if n.Params.ThreadID != req.Thread {
			continue
		}
		if n.Method == resolved && requestKey(req.Thread, n.Params.RequestID) == pending.ID {
			return response{Thread: req.Thread, Turn: req.Turn}, nil
		}
	}
}
