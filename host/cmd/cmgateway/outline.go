package main

import (
	"os"
	"path/filepath"
	"strings"
)

// The mobile picker never supplies a filesystem path. A chat with no
// project still needs a working directory, separate from gateway credentials.
func independentDirectory() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil || !filepath.IsAbs(home) {
		return "", errDenied
	}
	base := filepath.Join(home, "Library", "Application Support", "Codex Mobile", "Conversations")
	if err = os.MkdirAll(base, 0700); err != nil {
		return "", err
	}
	actual, err := filepath.EvalSymlinks(base)
	if err != nil || actual != filepath.Join(canonicalIfPresent(home), "Library", "Application Support", "Codex Mobile", "Conversations") {
		return "", errDenied
	}
	return os.MkdirTemp(actual, "chat-")
}
func (c *rpc) newThreadArgs(req action) (wire, error) {
	if req.Kind == "standalone" {
		dir, err := independentDirectory()
		if err != nil {
			return nil, err
		}
		return wire{"cwd": dir}, nil
	}
	var ps struct{ Data []projectRecord }
	if err := c.call("project/list", wire{"limit": 80}, &ps); err != nil {
		return nil, err
	}
	for _, p := range ps.Data {
		if p.ID == req.Project && len(p.Roots) > 0 && filepath.IsAbs(p.Roots[0].Path) {
			return wire{"projectId": p.ID, "cwd": p.Roots[0].Path}, nil
		}
	}
	return nil, errDenied
}

type outlineRow struct {
	ID        string `json:"id"`
	Status    string `json:"status"`
	StartedAt int64  `json:"startedAt"`
	Prompt    string `json:"prompt"`
	Reply     string `json:"reply"`
}
type outlinePage struct {
	Items  []outlineRow `json:"items"`
	Cursor string       `json:"cursor"`
}

func outlineText(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	r := []rune(s)
	if len(r) > 180 {
		return string(r[:180]) + "…"
	}
	return s
}
func (t rawTurn) outline() outlineRow {
	row := outlineRow{ID: t.ID, Status: t.Status, StartedAt: t.StartedAt}
	for _, raw := range t.Items {
		e, ok := display(raw, t.ID)
		if !ok {
			continue
		}
		if e.Role == "user" && row.Prompt == "" {
			row.Prompt = outlineText(e.Text)
			if row.Prompt == "" && len(e.Images) > 0 {
				row.Prompt = "[图片]"
			}
		} else if e.Role == "assistant" {
			row.Reply = outlineText(e.Text)
		}
	}
	return row
}
func (c *rpc) outline(id, cursor string) (outlinePage, error) {
	result := outlinePage{Items: []outlineRow{}}
	if len(cursor) > 4096 {
		return result, errInput
	}
	q := wire{"threadId": id, "limit": 64, "sortDirection": "desc", "itemsView": "summary", "deferImages": true}
	if cursor != "" {
		q["cursor"] = cursor
	}
	var data struct {
		Data       []rawTurn
		NextCursor string
	}
	if err := c.call("thread/turns/list", q, &data); err != nil {
		return result, err
	}
	if len(data.NextCursor) > 4096 || data.NextCursor != "" && data.NextCursor == cursor {
		return result, errChanged
	}
	for _, v := range data.Data {
		if v.ID == "" {
			return result, errChanged
		}
		result.Items = append(result.Items, v.outline())
	}
	result.Cursor = data.NextCursor
	return result, nil
}
