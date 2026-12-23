package main

import (
	"encoding/json"
	"strings"
)

// The server owns queued input. Never replay a queue entry as a new draft
// or flatten rich input containing attachments, mentions or skill references.
type queuedMessage struct {
	ID       string `json:"id"`
	Text     string `json:"text"`
	Editable bool   `json:"editable"`
	Version  string `json:"version"`
}
type pending struct {
	Items []queuedMessage `json:"items"`
	More  bool            `json:"more"`
}

func (c *rpc) queue(thread string) (pending, error) {
	var raw struct {
		Data []struct {
			ID    string
			Input json.RawMessage
		}
		NextCursor string
	}
	q := pending{Items: []queuedMessage{}}
	if err := c.call("thread/queue/list", wire{"threadId": thread, "limit": 100}, &raw); err != nil {
		return q, err
	}
	q.More = raw.NextCursor != ""
	for _, row := range raw.Data {
		var parts []struct {
			Type, Text string
			Elements   []json.RawMessage `json:"text_elements"`
		}
		if json.Unmarshal(row.Input, &parts) != nil || row.ID == "" {
			return q, errChanged
		}
		item := queuedMessage{ID: row.ID, Version: digest(row.Input), Editable: len(parts) == 1 && parts[0].Type == "text" && len(parts[0].Elements) == 0}
		var text []string
		for _, part := range parts {
			if part.Type == "text" {
				text = append(text, part.Text)
			} else {
				text = append(text, "[附件或引用]")
			}
		}
		item.Text = strings.Join(text, "\n")
		q.Items = append(q.Items, item)
	}
	return q, nil
}

type objective struct {
	Objective   string `json:"objective"`
	Status      string `json:"status"`
	CreatedAt   int64  `json:"createdAt"`
	UpdatedAt   int64  `json:"updatedAt"`
	TokensUsed  int64  `json:"tokensUsed"`
	TokenBudget *int64 `json:"tokenBudget"`
	Seconds     int64  `json:"timeUsedSeconds"`
}

func (c *rpc) goal(thread string) (*objective, error) {
	var out struct{ Goal *objective }
	err := c.call("thread/goal/get", wire{"threadId": thread}, &out)
	return out.Goal, err
}

// Opening the conversation already subscribes it. Another resume broadcasts
// the current goal to existing listeners and can trigger a refresh loop.
func (c *rpc) details(thread string, grant access) (wire, error) {
	out := wire{}
	args := wire{"threadId": thread}
	if goal, err := c.goal(thread); err == nil {
		out["goal"] = goal
		out["goalsEnabled"] = true
		if grant.Goals {
			out["goalVersion"] = goalVersion(goal)
		}
	}
	// The selected memory summary can describe work outside this conversation.
	if grant.Scope == "*" {
		var memory struct{ Summary string }
		if c.call("thread/memory/read", args, &memory) == nil {
			out["memory"] = memory.Summary
		}
	}
	var background struct {
		Data []struct {
			ProcessID  string
			CPUPercent *float64
			RSSKb      *int64
		}
	}
	if c.call("thread/backgroundTerminals/list", args, &background) == nil {
		metrics := []wire{}
		for _, p := range background.Data {
			metrics = append(metrics, wire{"cpu": p.CPUPercent, "rss": p.RSSKb})
		}
		out["tasks"] = metrics
	}
	return out, nil
}
func (a action) queueChange() bool {
	switch a.Kind {
	case "enqueue", "editQueued", "deleteQueued", "startQueued":
		return true
	}
	return false
}
func (a action) validateQueue() error {
	if a.Thread == "" || a.Project != "" || a.Model != "" || a.Effort != "" || len(a.Entry) > 200 {
		return errInput
	}
	if a.Kind == "enqueue" {
		if a.Turn == "" || a.Entry != "" || a.Version != "" || strings.TrimSpace(a.Text) == "" {
			return errInput
		}
	} else if a.Entry == "" || len(a.Version) != 64 || ((a.Kind == "editQueued") != (strings.TrimSpace(a.Text) != "")) {
		return errInput
	}
	return nil
}
func (q pending) matches(a action) bool {
	for _, item := range q.Items {
		if item.ID == a.Entry && item.Version == a.Version {
			return item.Editable || a.Kind != "editQueued"
		}
	}
	return false
}
func (g *gateway) changeQueue(c *rpc, device string, grant access, a action, input []wire) (response, error) {
	r := response{Thread: a.Thread, Turn: a.Turn}
	params := wire{"threadId": a.Thread}
	if a.Kind != "enqueue" {
		q, err := c.queue(a.Thread)
		if err != nil {
			return r, err
		}
		if !q.matches(a) {
			return r, errChanged
		}
		params["queuedSubmissionId"] = a.Entry
	}
	if g.access(device) != grant {
		return r, errDenied
	}
	switch a.Kind {
	case "deleteQueued":
		var result struct{ Deleted bool }
		if err := c.call("thread/queue/delete", params, &result); err != nil {
			return r, err
		}
		if !result.Deleted {
			return r, errChanged
		}
	case "startQueued":
		var result struct{ Turn struct{ ID string } }
		if err := c.call("thread/queue/start", params, &result); err != nil {
			return r, err
		}
		if result.Turn.ID == "" {
			return r, errChanged
		}
		r.Turn = result.Turn.ID
	case "enqueue", "editQueued":
		method := "thread/queue/update"
		if a.Kind == "enqueue" {
			method = "thread/queue/add"
			params["clientUserMessageId"] = a.RequestID
		}
		params["input"] = input
		var result struct{ QueuedSubmission struct{ ID string } }
		if err := c.call(method, params, &result); err != nil {
			return r, err
		}
		if result.QueuedSubmission.ID == "" || a.Entry != "" && result.QueuedSubmission.ID != a.Entry {
			return r, errChanged
		}
	default:
		return r, errInput
	}
	return r, nil
}
