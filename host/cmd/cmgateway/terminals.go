package main

import (
	"encoding/json"
	"errors"
	"strings"
	"time"
)

// Only App Server can translate a live processId into a terminal. Never
// accept a process ID, OS PID, command or working directory from a phone.
type hostTerminal struct {
	ItemID, ProcessID, Command, Cwd string
	OSPID                           *uint32
	CPUPercent                      *float64
	RSSKb                           *int64
}
type terminalPage struct {
	Data       []hostTerminal
	NextCursor string
}
type terminal struct {
	ID      string   `json:"id"`
	Thread  string   `json:"thread"`
	Command string   `json:"command,omitempty"`
	Version string   `json:"version,omitempty"`
	CPU     *float64 `json:"cpu"`
	RSS     *int64   `json:"rss"`
}

func (p hostTerminal) present(thread string, pid int, a access) terminal {
	identity, _ := json.Marshal([]any{pid, thread, p.ItemID, p.ProcessID})
	v := terminal{ID: digest(identity), Thread: thread, CPU: p.CPUPercent, RSS: p.RSSKb}
	if a.TerminalCommands && len(p.Command) <= 8192 && strings.TrimSpace(p.Command) != "" {
		v.Command = p.Command
		if a.TerminalStop && pid > 0 && p.ItemID != "" && p.ProcessID != "" {
			// Volatile resource metrics are deliberately excluded.
			rev, _ := json.Marshal([]any{v.ID, p.OSPID, p.Command, p.Cwd})
			v.Version = digest(rev)
		}
	}
	return v
}

func (c *rpc) terminals(id string) (terminalPage, error) {
	return c.terminalsWithTimeout(id, 0)
}

func (c *rpc) terminalsWithTimeout(id string, timeout time.Duration) (terminalPage, error) {
	var result terminalPage
	err := c.callWithTimeout("thread/backgroundTerminals/list", wire{"threadId": id, "limit": 100}, &result, timeout)
	return result, err
}
func (page terminalPage) rows(thread string, pid int, a access) []terminal {
	rows := make([]terminal, 0, len(page.Data))
	seen := map[string]int{}
	for _, p := range page.Data {
		seen[p.ProcessID]++
	}
	for _, p := range page.Data {
		v := p.present(thread, pid, a)
		if page.NextCursor != "" || seen[p.ProcessID] != 1 {
			v.Version = ""
		}
		rows = append(rows, v)
	}
	return rows
}

func (page terminalPage) target(req action, pid int, a access) (string, error) {
	if !a.TerminalCommands || !a.TerminalStop || !a.permits(req.Thread) {
		return "", errDenied
	}
	for i, row := range page.rows(req.Thread, pid, a) {
		if row.Version != "" && req.Entry == row.ID && req.Version == row.Version {
			return page.Data[i].ProcessID, nil
		}
	}
	return "", errChanged
}

func (g *gateway) stopTerminal(c *rpc, device string, a access, req action) (response, error) {
	var reply response
	if c.accountKey() != a.Account || !c.visible(req.Thread) {
		return reply, errDenied
	}
	page, err := c.terminals(req.Thread)
	if err != nil {
		return reply, err
	}
	target, err := page.target(req, c.pid, a)
	if err != nil {
		return reply, err
	}
	if err := g.checkOwner(c, device, a); err != nil {
		return reply, err
	}
	if !g.claim("stopTerminal:" + req.Version) {
		return reply, errChanged
	}
	var stopped struct{ Terminated bool }
	if err = c.call("thread/backgroundTerminals/terminate", wire{"threadId": req.Thread, "processId": target}, &stopped); err != nil {
		return reply, err
	}
	if !stopped.Terminated {
		return reply, errChanged
	}
	reply.Thread = req.Thread
	return reply, nil
}

type taskSection struct {
	Chat  Chat       `json:"chat"`
	Tasks []terminal `json:"tasks"`
}
type taskBoard struct {
	Sections []taskSection `json:"sections"`
	Partial  bool          `json:"partial"`
}

// A completed turn may leave a live terminal behind. Activity alone is
// insufficient. Query a bounded set of loaded, visible account threads,
// without resuming any of them.
func (c *rpc) taskBoard(a access, current string) (taskBoard, error) {
	board := taskBoard{Sections: []taskSection{}}
	if a.Scope != "*" {
		return board, errDenied
	}
	var loaded struct {
		Data       []string
		NextCursor string
	}
	if err := c.call("thread/loaded/list", wire{"limit": 100}, &loaded); err != nil {
		return board, err
	}
	if len(loaded.Data) == 0 && current == "" {
		return board, nil
	}
	if current != "" {
		found := false
		for _, id := range loaded.Data {
			if id == current {
				found = true
				break
			}
		}
		if !found {
			if len(loaded.Data) >= 100 {
				loaded.Data = loaded.Data[:99]
				board.Partial = true
			}
			loaded.Data = append(loaded.Data, current)
		}
	}
	var visible struct {
		Data       []threadSummary
		NextCursor string
	}
	if err := c.call("thread/list", wire{"limit": len(loaded.Data), "currentAccountOnly": true, "archived": false, "includedThreadIds": loaded.Data, "sortKey": "updated_at"}, &visible); err != nil {
		return board, err
	}
	board.Partial = board.Partial || loaded.NextCursor != "" || visible.NextCursor != ""
	visible.Data = uniqueThreadSummaries(visible.Data)
	for i, t := range visible.Data {
		if t.ID == current {
			visible.Data[0], visible.Data[i] = visible.Data[i], visible.Data[0]
			break
		}
	}
	end := time.Now().Add(time.Second * 4)
	for i, t := range visible.Data {
		row := taskSection{Chat: t.card(nil), Tasks: []terminal{}}
		if i >= 24 || time.Now().After(end) {
			board.Partial = true
		} else if page, err := c.terminals(t.ID); err == nil {
			row.Tasks = page.rows(t.ID, c.pid, a)
			board.Partial = board.Partial || page.NextCursor != ""
		} else {
			board.Partial = true
		}
		if row.Chat.Active || len(row.Tasks) != 0 {
			board.Sections = append(board.Sections, row)
		}
	}
	return board, nil
}

func (c *rpc) queueCount(thread string) (int, error) {
	return c.queueCountWithTimeout(thread, 0)
}

func (c *rpc) queueCountWithTimeout(thread string, timeout time.Duration) (int, error) {
	var raw struct {
		Data []struct{ ID string }
	}
	if err := c.callWithTimeout("thread/queue/list", wire{"threadId": thread, "limit": 100}, &raw, timeout); err != nil {
		return 0, err
	}
	return len(raw.Data), nil
}

// Lightweight overview enrichment: inspect only loaded, visible threads under a
// tight time and count budget so overview polling stays fast and never resumes
// idle conversations.
func (c *rpc) enrichOverview(chats []Chat) (int, map[string]int) {
	var loaded struct {
		Data []string
	}
	if c.callWithTimeout("thread/loaded/list", wire{"limit": 50}, &loaded, overviewEnrichTimeout) != nil || len(loaded.Data) == 0 {
		return 0, nil
	}
	chatIdx := make(map[string]int, len(chats))
	for i, ch := range chats {
		chatIdx[ch.ID] = i
	}
	var targets []string
	var extra []string
	seen := make(map[string]bool, len(loaded.Data))
	for _, id := range loaded.Data {
		if id == "" || seen[id] {
			continue
		}
		seen[id] = true
		if _, ok := chatIdx[id]; ok {
			targets = append(targets, id)
		} else {
			extra = append(extra, id)
		}
	}
	if len(extra) > 0 && len(targets) < 16 {
		if len(extra) > 50 {
			extra = extra[:50]
		}
		var visible struct {
			Data []struct{ ID string }
		}
		if err := c.callWithTimeout("thread/list", wire{"limit": len(extra), "currentAccountOnly": true, "archived": false, "includedThreadIds": extra}, &visible, overviewEnrichTimeout); err == nil {
			for _, item := range visible.Data {
				if item.ID != "" {
					targets = append(targets, item.ID)
				}
			}
		} else if c.accountStale || !errors.Is(err, errRPC) {
			return 0, nil
		}
	}
	if len(targets) == 0 {
		return 0, nil
	}
	if len(targets) > 16 {
		targets = targets[:16]
	}
	perThread := make(map[string]int)
	total := 0
	deadline := time.Now().Add(1500 * time.Millisecond)
	for _, id := range targets {
		if time.Now().After(deadline) || c.accountStale {
			break
		}
		page, err := c.terminalsWithTimeout(id, overviewEnrichTimeout)
		if err == nil && len(page.Data) > 0 {
			perThread[id] = len(page.Data)
			total += len(page.Data)
			if idx, ok := chatIdx[id]; ok {
				chats[idx].RunningCommand = true
			}
		} else if err != nil && (c.accountStale || !errors.Is(err, errRPC)) {
			break
		}
		if idx, ok := chatIdx[id]; ok {
			if n, err := c.queueCountWithTimeout(id, overviewEnrichTimeout); err == nil && n > 0 {
				chats[idx].QueuedCount = n
			} else if err != nil && (c.accountStale || !errors.Is(err, errRPC)) {
				break
			}
		}
	}
	return total, perThread
}
