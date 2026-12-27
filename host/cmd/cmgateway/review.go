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
	RequestID, GrantRoot                                  json.RawMessage
	Kind, Command, Cwd, Reason, EnvironmentID, ApprovalID string
	StartedAtMs                                           int64
	AdditionalPermissions, NetworkApprovalContext         json.RawMessage
	AvailableDecisions                                    []json.RawMessage
	Questions                                             []question
}
type review struct {
	MissingGrant string     `json:"missingGrant,omitempty"`
	ID           string     `json:"id"`
	Version      string     `json:"version"`
	Turn         string     `json:"turn"`
	Kind         string     `json:"kind"`
	Command      string     `json:"command,omitempty"`
	Directory    string     `json:"directory,omitempty"`
	Reason       string     `json:"reason,omitempty"`
	Choices      []string   `json:"choices,omitempty"`
	Questions    []question `json:"questions,omitempty"`
	rawID        json.RawMessage
	patchItemID  string
	SourceItem   string `json:"sourceItem,omitempty"`
}
type reviewReply struct {
	PatchVersion string            `json:"patchVersion,omitempty"`
	ID           string            `json:"id"`
	Version      string            `json:"version"`
	Decision     string            `json:"decision"`
	Answers      map[string]string `json:"answers,omitempty"`
}

func (r review) result(reply reviewReply) (wire, error) {
	if r.ID != reply.ID || r.Version != reply.Version || r.Kind == "desktop" || r.ID == "" {
		return nil, errChanged
	}
	switch r.Kind {
	case "command", "patch":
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
func (n notification) prompt(thread string, grant access, pid int) (review, bool) {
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
	if n.Method == fileReview {
		return n.patchPrompt(r, grant, pid), true
	}
	reminder := r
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
	if !grant.Review {
		// Only suggest a grant for a supported request. Keep all content,
		// reply choices and the version off the unprivileged device.
		reminder.MissingGrant = "review"
		return reminder, true
	}
	data, _ := json.Marshal([]any{pid, n.Method, p.ThreadID, p.ItemID, p.ApprovalID, p.StartedAtMs, r})
	r.Version = digest(data)
	return r, true
}
func (n notification) reviewEvent(thread string, grant access, pid int) wire {
	if n.Method == resolved && n.Params.ThreadID == thread {
		if id := requestKey(thread, n.Params.RequestID); id != "" {
			return wire{"kind": "resolved", "reviewID": id}
		}
	}
	if r, ok := n.prompt(thread, grant, pid); ok {
		return wire{"kind": "review", "review": r}
	}
	return nil
}

func (c *rpc) pendingReview(a access, thread, turn, id string, file bool) (review, patchReplay, error) {
	var patches patchReplay
	defer func() { c.observe = nil }()
	// Resuming via a fresh connection replays only outstanding requests.
	// Retain requests delivered before either RPC has returned.
	var pending review
	closed := false
	c.observe = func(n notification) {
		if n.Method == "account/updated" {
			closed = true
		}
		if n.Params.ThreadID != thread {
			return
		}
		if file && n.Params.TurnID == turn {
			patches.observe(n)
		}
		if n.Method == resolved && requestKey(thread, n.Params.RequestID) == id {
			closed = true
		}
		if n.Method == "turn/completed" && n.Params.Turn.ID == turn {
			closed = true
		}
		if r, ok := n.prompt(thread, a, c.pid); ok && r.ID == id {
			pending = r
		}
	}
	if err := c.resume(thread); err != nil {
		return review{}, patchReplay{}, err
	}
	var latest struct{ Data []rawTurn }
	if err := c.call("thread/turns/list", wire{"threadId": thread, "limit": 1, "itemsView": "notLoaded", "sortDirection": "desc"}, &latest); err != nil {
		return review{}, patchReplay{}, err
	}
	if len(latest.Data) != 1 || latest.Data[0].ID != turn || latest.Data[0].Status != "inProgress" {
		return review{}, patchReplay{}, errChanged
	}
	if c.accountKey() != a.Account {
		return review{}, patchReplay{}, errDenied
	}
	if closed || pending.Turn != turn {
		return review{}, patchReplay{}, errChanged
	}

	if (pending.Kind == "patch") != file || pending.Kind == "desktop" {
		return review{}, patchReplay{}, errDenied
	}
	return pending, patches, nil
}
func (g *gateway) answer(c *rpc, device string, a access, req action) (response, error) {
	var next response
	if !a.canReply(req.Reply) {
		return next, errDenied
	}
	file := req.Reply.PatchVersion != ""
	pending, patches, err := c.pendingReview(a, req.Thread, req.Turn, req.Reply.ID, file)
	if err != nil {
		return next, err
	}
	if file {
		projection, err := patches.forReview(pending)
		if err != nil || projection.Version != req.Reply.PatchVersion {
			return next, errChanged
		}
	}
	result, err := pending.result(*req.Reply)
	if err != nil {
		return next, err
	}
	if g.accessFor(device, a.Account) != a {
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
