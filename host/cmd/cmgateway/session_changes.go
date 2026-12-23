package main

import (
	"encoding/json"
	"strings"
)

// Report applied file operations in reverse chronological order. An update
// to the same path in a later turn is a distinct reviewable diff.
type appliedChange struct {
	ID        string `json:"id"`
	Turn      string `json:"turn"`
	Item      string `json:"item"`
	Name      string `json:"name"`
	MoveTo    string `json:"moveTo,omitempty"`
	Kind      string `json:"kind"`
	Added     int    `json:"added"`
	Removed   int    `json:"removed"`
	Truncated bool   `json:"truncated"`
}
type appliedPage struct {
	Items   []appliedChange `json:"items"`
	Cursor  string          `json:"cursor"`
	Partial bool            `json:"partial"`
}

func (f patchFile) summary(turn, item string) appliedChange {
	v := appliedChange{ID: f.Key, Turn: turn, Item: item, Name: f.Name, MoveTo: f.MoveTo, Kind: f.Kind, Truncated: f.Truncated}
	hunk := false
	for line := range strings.SplitSeq(strings.TrimSuffix(f.Diff, "\n"), "\n") {
		if f.Diff == "" {
			break
		}
		switch {
		case f.Kind == "add":
			v.Added++
		case f.Kind == "delete":
			v.Removed++
		case strings.HasPrefix(line, "@@ "):
			hunk = true
		case strings.HasPrefix(line, "+") && (hunk || !strings.HasPrefix(line, "+++ ")):
			v.Added++
		case strings.HasPrefix(line, "-") && (hunk || !strings.HasPrefix(line, "--- ")):
			v.Removed++
		}
	}
	return v
}
func (p *appliedPage) appendTurn(t rawTurn) {
	if t.ID == "" {
		return
	}
	for i := len(t.Items) - 1; i >= 0; i-- {
		var meta struct{ Type, Status, ID string }
		raw := t.Items[i]
		if json.Unmarshal(raw, &meta) != nil || meta.Type != "fileChange" || meta.Status != "completed" {
			continue
		}
		if meta.ID == "" || len(p.Items) >= 400 {
			p.Partial = true
			return
		}
		var patch patchItem
		if json.Unmarshal(raw, &patch) != nil {
			p.Partial = true
			continue
		}
		set, err := patch.preview(meta.ID)
		if err != nil || set.Omitted != 0 {
			p.Partial = true
		}
		for _, file := range set.Files {
			if len(p.Items) >= 400 {
				p.Partial = true
				return
			}
			p.Items = append(p.Items, file.summary(t.ID, meta.ID))
		}
	}
}
func (c *rpc) appliedChanges(thread, cursor string) (appliedPage, error) {
	result := appliedPage{Items: []appliedChange{}}
	if len(cursor) > 4096 {
		return result, errInput
	}
	// Skip empty pages up to a bounded number of reads per user gesture.
	for range 4 {
		var page struct {
			Data       []rawTurn
			NextCursor string
		}
		params := wire{"threadId": thread, "sortDirection": "desc", "limit": 12, "itemsView": "full", "deferImages": true}
		if cursor != "" {
			params["cursor"] = cursor
		}
		if err := c.call("thread/turns/list", params, &page); err != nil {
			return appliedPage{}, err
		}
		for _, t := range page.Data {
			result.appendTurn(t)
		}
		result.Cursor = page.NextCursor
		if result.Cursor != "" && (result.Cursor == cursor || len(result.Cursor) > 4096) {
			return appliedPage{}, errChanged
		}
		if result.Cursor == "" || len(result.Items) > 0 {
			break
		}
		cursor = result.Cursor
	}
	return result, nil
}
