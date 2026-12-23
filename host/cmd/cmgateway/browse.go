package main

import (
	"strings"
)

type threadSummary struct {
	ID, Name, ProjectID, Preview, Cwd string
	UpdatedAt                         int64
	Model                             string
	Status                            struct{ Type string }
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
	return Chat{t.ID, title, projectID(t.ProjectID, t.Cwd, projects), t.Status.Type == "active", t.UpdatedAt, t.Model}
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
			result.Chats = append(result.Chats, item.Thread.card(projects))
		}
		result.Cursor = page.NextCursor
	} else {
		var page struct {
			Data       []threadSummary
			NextCursor string
		}
		if err := c.call("thread/list", params, &page); err != nil {
			return result, err
		}
		for _, item := range page.Data {
			result.Chats = append(result.Chats, item.card(projects))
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
