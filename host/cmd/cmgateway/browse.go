package main

import (
	"errors"
	"strings"
	"time"
	"unicode"
)

type threadSummary struct {
	ID, Name, ProjectID, Preview, Cwd string
	CreatedAt                         int64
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
	return Chat{ID: t.ID, Title: title, Project: projectID(t.ProjectID, t.Cwd, projects), Active: t.Status.Type == "active", Created: t.CreatedAt, Updated: t.UpdatedAt, Model: t.Model}
}

// Read receipts mirror Codex Desktop via thread/list readStates and
// thread/readState/update (triggered on open, turn completion, or explicit menu actions).
type readReceipt struct {
	FirstUnread *struct{ Type string }
	Revision    string
}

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
			ch.QueuedCount = 0
			ch.RunningCommand = false
		}
		if !a.permitsWorkspace(ch.ID, "search") {
			ch.Branch = ""
		}
		out[i] = ch
	}
	return out
}

func countPendingAttention(chats []Chat) int {
	n := 0
	for _, ch := range chats {
		if ch.State == "approval" || ch.State == "question" {
			n++
		}
	}
	return n
}

func validSortKey(raw string) (string, error) {
	switch raw {
	case "", "updated_at":
		return "updated_at", nil
	case "created_at":
		return "created_at", nil
	default:
		return "", errInput
	}
}

func (c *rpc) archivedCount() *int {
	var page struct {
		Data []struct{ ID string }
	}
	if c.call("thread/list", wire{"currentAccountOnly": true, "archived": true, "limit": 50}, &page) != nil {
		return nil
	}
	n := len(page.Data)
	return &n
}

type threadPage struct {
	Chats  []Chat `json:"chats"`
	Cursor string `json:"cursor"`
}

// Searches are restricted to full access. Never return the search snippet,
// local paths or details of a different signed-in account.
func (c *rpc) browse(term, cursor string, archived bool, projects []projectRecord) (threadPage, error) {
	return c.browseSorted(term, cursor, archived, "", projects)
}

func (c *rpc) browseSorted(term, cursor string, archived bool, sortKey string, projects []projectRecord) (threadPage, error) {
	result := threadPage{Chats: []Chat{}}
	term = strings.TrimSpace(term)
	if len(term) > 512 || len(cursor) > 4096 {
		return result, errInput
	}
	key, err := validSortKey(sortKey)
	if err != nil {
		return result, err
	}
	params := wire{"currentAccountOnly": true, "archived": archived, "limit": 40, "sortKey": key, "sortDirection": "desc"}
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
			card := item.Thread.listCard(projects, readReceipt{})
			card.IsArchived = archived
			result.Chats = append(result.Chats, card)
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
			card := item.listCard(projects, page.ReadStates[item.ID])
			card.IsArchived = archived
			result.Chats = append(result.Chats, card)
		}
		result.Cursor = page.NextCursor
	}
	return result, nil
}
func (a action) organize() bool {
	switch a.Kind {
	case "rename", "archive", "unarchive", "delete", "moveProject", "markRead", "markUnread":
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
	return g.organizeChatWithRPC(c, device, grant, a)
}

func (g *gateway) organizeChatWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	lookup := func(archived bool) (threadSummary, readReceipt, bool, error) {
		var page struct {
			Data       []threadSummary
			ReadStates map[string]readReceipt
		}
		if err := c.call("thread/list", wire{"limit": 1, "includedThreadIds": []string{a.Thread}, "currentAccountOnly": true, "archived": archived}, &page); err != nil {
			return threadSummary{}, readReceipt{}, false, err
		}
		if len(page.Data) != 1 || page.Data[0].ID != a.Thread {
			return threadSummary{}, readReceipt{}, false, nil
		}
		return page.Data[0], page.ReadStates[a.Thread], true, nil
	}
	var t threadSummary
	var receipt readReceipt
	var found bool
	var err error
	if a.Kind == "delete" {
		// Allow deleting either active-list (idle) or archived threads.
		t, receipt, found, err = lookup(false)
		if err != nil {
			return r, err
		}
		if !found {
			t, receipt, found, err = lookup(true)
			if err != nil {
				return r, err
			}
		}
	} else {
		t, receipt, found, err = lookup(a.Kind == "unarchive")
		if err != nil {
			return r, err
		}
	}
	if !found || g.access(device) != grant {
		return r, errDenied
	}
	if (a.Kind == "archive" || a.Kind == "delete") && t.Status.Type == "active" {
		return r, errChanged
	}
	params := wire{"threadId": a.Thread}
	var method string
	switch a.Kind {
	case "archive":
		method = "thread/archive"
	case "unarchive":
		method = "thread/unarchive"
	case "delete":
		method = "thread/delete"
	case "rename":
		method = "thread/name/set"
		params["name"] = strings.TrimSpace(a.Text)
	case "moveProject":
		targetProject := strings.TrimSpace(a.Project)
		if targetProject != "" {
			projects, err := c.allProjects()
			if err != nil {
				return r, err
			}
			valid := false
			for _, p := range projects {
				if p.ID == targetProject {
					valid = true
					break
				}
			}
			if !valid {
				return r, errChanged
			}
		}
		method = "thread/metadata/update"
		params["projectId"] = targetProject
	case "markRead", "markUnread":
		if a.Kind == "markRead" && receipt.FirstUnread == nil {
			r.Thread = a.Thread
			return r, nil
		}
		if receipt.Revision == "" {
			return r, errChanged
		}
		method = "thread/readState/update"
		opType := "read"
		if a.Kind == "markUnread" {
			opType = "unread"
		}
		params["expectedRevision"] = receipt.Revision
		params["operation"] = wire{"type": opType}
	default:
		return r, errInput
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	defer g.invalidate()
	if a.Kind == "archive" || a.Kind == "delete" {
		g.forgetThread(a.Thread)
	}
	r.Thread = a.Thread
	callErr := c.call(method, params, nil)
	if a.Kind == "rename" && errors.Is(callErr, errRetryableRename) {
		time.Sleep(500 * time.Millisecond)
		if ownerErr := g.checkOwner(c, device, grant); ownerErr != nil {
			return r, ownerErr
		}
		callErr = c.call(method, params, nil)
		if errors.Is(callErr, errRetryableRename) {
			callErr = errChanged
		}
	}
	return r, callErr
}
