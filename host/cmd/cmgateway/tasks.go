package main

import (
	"encoding/json"
	"errors"
	"slices"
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
	Order string          `json:"order,omitempty"`
	Items []queuedMessage `json:"items"`
	More  bool            `json:"more"`
}

// A permission change or compaction needs proof of an empty queue. A
// missing data field is not proof, and no message contents are needed.
func (c *rpc) requireEmptyQueue(thread string) error {
	var page struct {
		Data       []json.RawMessage
		NextCursor string
	}
	if err := c.call("thread/queue/list", wire{"threadId": thread, "limit": 1}, &page); err != nil {
		return err
	}
	if page.Data == nil || len(page.Data) > 0 || page.NextCursor != "" {
		return errChanged
	}
	return nil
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
	q.Order = q.orderVersion()
	return q, nil
}

func (a action) queueMove() bool { return a.Kind == "moveQueuedUp" || a.Kind == "moveQueuedDown" }

// Compare the entire ordered snapshot, including rich item versions. Never
// ask a phone to supply a replacement array of opaque submission IDs.
func (q pending) orderVersion() string {
	if q.More || len(q.Items) < 2 {
		return ""
	}
	var order [][2]string
	seen := map[string]bool{}
	for _, v := range q.Items {
		if seen[v.ID] || v.ID == "" {
			return ""
		}
		seen[v.ID] = true
		order = append(order, [2]string{v.ID, v.Version})
	}
	b, _ := json.Marshal(order)
	return digest(b)
}
func (q pending) move(a action) ([]string, error) {
	if !a.queueMove() || a.Version == "" || q.orderVersion() != a.Version {
		return nil, errChanged
	}
	ids := make([]string, len(q.Items))
	index := -1
	for i, v := range q.Items {
		ids[i] = v.ID
		if a.Entry == v.ID {
			index = i
		}
	}
	to := index - 1
	if a.Kind == "moveQueuedDown" {
		to = index + 1
	}
	if index < 0 || to < 0 || to >= len(ids) {
		return nil, errChanged
	}
	ids[index], ids[to] = ids[to], ids[index]
	return ids, nil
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
	if page, err := c.terminals(thread); err == nil {
		out["tasks"] = page.rows(thread, c.pid, grant)
		out["moreTerminals"] = page.NextCursor != ""
	}
	return out, nil
}
func (a action) queueChange() bool {
	switch a.Kind {
	case "enqueue", "editQueued", "deleteQueued", "startQueued", "moveQueuedUp", "moveQueuedDown":
		return true
	}
	return false
}
func (a action) validateQueue() error {
	if a.Thread == "" || a.Project != "" || a.Model != "" || a.Effort != "" || len(a.Entry) > 200 {
		return errInput
	}
	if a.queueMove() && a.Text != "" {
		return errInput
	}
	if a.Kind == "enqueue" {
		if a.Turn == "" || a.Entry != "" || a.Version != "" || (len(a.Images) == 0 && len(a.Attachments) == 0 && strings.TrimSpace(a.Text) == "") {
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
		if err := g.checkOwner(c, device, grant); err != nil {
			return r, err
		}
		if a.queueMove() {
			ids, err := q.move(a)
			if err != nil {
				return r, err
			}
			if g.accessFor(device, grant.Account) != grant {
				return r, errDenied
			}
			params["queuedSubmissionIds"] = ids
			if err = c.call("thread/queue/reorder", params, nil); err != nil {
				return r, err
			}
			after, e := c.queue(a.Thread)
			var got []string
			for _, v := range after.Items {
				got = append(got, v.ID)
			}
			if e != nil || after.More || !slices.Equal(ids, got) {
				return r, errors.New("queue order unconfirmed")
			}
			return r, nil
		}
		if !q.matches(a) {
			return r, errChanged
		}
		params["queuedSubmissionId"] = a.Entry
	}
	if g.accessFor(device, grant.Account) != grant {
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
