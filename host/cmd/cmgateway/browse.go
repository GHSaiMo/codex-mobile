package main

import (
	"strings"
	"unicode"
)

type threadSummary struct {
	ID, Name, ProjectID, Preview, Cwd string
	UpdatedAt                         int64
	Model                             string
	Status                            struct {
		Type        string
		ActiveFlags []string
	}
	ForkedFromID string
	GitInfo      struct{ Branch string }
}

func (t threadSummary) card(projects []projectRecord) Chat {
	title := strings.TrimSpace(t.Name)
	if title == "" {
		title = strings.SplitN(strings.TrimSpace(t.Preview), "\n", 2)[0]
	}
	if title == "" {
		title = "未命名对话"
	}
	if runes := []rune(title); len(runes) > 54 {
		title = string(runes[:54]) + "…"
	}
	return Chat{ID: t.ID, Title: title, Project: projectID(t.ProjectID, t.Cwd, projects), Active: t.Status.Type == "active", Updated: t.UpdatedAt, Model: t.Model}
}

// These are observations reported by the desktop. Opening a thread on
// mobile never edits the desktop's read receipts or resolves a request.
type readReceipt struct{ FirstUnread *struct{ Type string } }

func (t threadSummary) listCard(projects []projectRecord, state readReceipt) Chat {
	chat := t.card(projects)
	chat.Fork = t.ForkedFromID != ""
	chat.Unread = state.FirstUnread != nil && (state.FirstUnread.Type == "threadStart" || state.FirstUnread.Type == "turn")
	switch t.Status.Type {
	case "active":
		chat.State = "running"
		for _, flag := range t.Status.ActiveFlags {
			if flag == "waitingOnUserInput" {
				chat.State = "question"
				break
			}
			if flag == "waitingOnApproval" {
				chat.State = "approval"
			}
		}
	case "idle":
		chat.State = "idle"
	case "systemError":
		chat.State = "error"
	}
	if b := strings.TrimSpace(t.GitInfo.Branch); len(b) > 0 && len(b) <= 200 &&
		!strings.HasPrefix(b, "/") && !strings.ContainsAny(b, "\\:") &&
		strings.IndexFunc(b, func(r rune) bool { return unicode.IsControl(r) || unicode.Is(unicode.Cf, r) }) == -1 {
		chat.Branch = b
	}
	return chat
}

// The overview is cached across peers. Redact on a copy so a limited
// pairing cannot learn private Git metadata or another thread's activity.
func visibleCards(chats []Chat, a access) []Chat {
	out := make([]Chat, len(chats))
	for i, ch := range chats {
		if !a.permits(ch.ID) {
			ch.Unread = false
			ch.State = ""
			ch.Fork = false
		}
		if !a.permitsWorkspace(ch.ID, "search") {
			ch.Branch = ""
		}
		out[i] = ch
	}
	return out
}

type threadPage struct {
	Chats  []Chat `json:"chats"`
	Cursor string `json:"cursor"`
}

// Searches are restricted to full access. Never return the search snippet,
// local paths or details of a different signed-in account.
func (c *rpc) browse(term, cursor string, archived bool, projects []projectRecord) (threadPage, error) {
	result := threadPage{Chats: []Chat{}}
	term = strings.TrimSpace(term)
	if len(term) > 512 || len(cursor) > 4096 {
		return result, errInput
	}
	params := wire{"currentAccountOnly": true, "archived": archived, "limit": 40, "sortKey": "updated_at", "sortDirection": "desc"}
	if cursor != "" {
		params["cursor"] = cursor
	}
	if term != "" {
		params["searchTerm"] = term
		var page struct {
			Data       []struct{ Thread threadSummary }
			NextCursor string
		}
		if err := c.call("thread/search", params, &page); err != nil {
			return result, err
		}
		for _, item := range page.Data {
			result.Chats = append(result.Chats, item.Thread.listCard(projects, readReceipt{}))
		}
		result.Cursor = page.NextCursor
	} else {
		var page struct {
			Data       []threadSummary
			ReadStates map[string]readReceipt
			NextCursor string
		}
		if err := c.call("thread/list", params, &page); err != nil {
			return result, err
		}
		for _, item := range page.Data {
			result.Chats = append(result.Chats, item.listCard(projects, page.ReadStates[item.ID]))
		}
		result.Cursor = page.NextCursor
	}
	return result, nil
}
func (a action) organize() bool {
	switch a.Kind {
	case "rename", "archive", "unarchive":
		return true
	}
	return false
}
func (g *gateway) organizeChat(device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	c, err := g.connected(grant, "")
	if err != nil {
		return r, err
	}
	defer c.ws.Close()
	if !g.claim("request:" + a.RequestID) {
		return r, errChanged
	}
	var current struct{ Data []threadSummary }
	if err = c.call("thread/list", wire{"limit": 1, "includedThreadIds": []string{a.Thread}, "currentAccountOnly": true, "archived": a.Kind == "unarchive"}, &current); err != nil {
		return r, err
	}
	if len(current.Data) != 1 || current.Data[0].ID != a.Thread || g.access(device) != grant {
		return r, errDenied
	}
	t := current.Data[0]
	if a.Kind == "archive" && t.Status.Type == "active" {
		return r, errChanged
	}
	params := wire{"threadId": a.Thread}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	var method string
	switch a.Kind {
	case "archive":
		method = "thread/archive"
	case "unarchive":
		method = "thread/unarchive"
	case "rename":
		method = "thread/name/set"
		params["name"] = strings.TrimSpace(a.Text)
	default:
		return r, errInput
	}
	defer g.invalidate()
	r.Thread = a.Thread
	return r, c.call(method, params, nil)
}
