package main

import (
	"encoding/json"
	"path/filepath"
	"strings"
	"unicode"
)

// Only the server's fileChange items are eligible. No path supplied by a
// phone, model, or conversation is ever opened by the gateway.
type patchItem struct {
	Type, ID, Status string
	Changes          []struct {
		Path, Diff string
		Kind       struct {
			Type     string
			MovePath string `json:"move_path"`
		}
	}
}
type patchFile struct {
	Key       string `json:"key,omitempty"`
	Name      string `json:"name"`
	MoveTo    string `json:"moveTo,omitempty"`
	Kind      string `json:"kind"`
	Diff      string `json:"diff"`
	Truncated bool   `json:"truncated,omitempty"`
}
type changeSet struct {
	Status  string      `json:"status"`
	Files   []patchFile `json:"files"`
	Omitted int         `json:"omitted"`
}

func safeName(s string) string {
	if s == "" {
		return ""
	}
	name := filepath.Base(s)
	if !printable(name) || strings.ContainsAny(name, "\t\n") || name == "." || name == ".." || name == "/" {
		return "…"
	}
	return name
}
func (p patchItem) preview(item string) (changeSet, error) { return p.projectChanges(item, false) }

func (p patchItem) projectChanges(item string, approval bool) (changeSet, error) {
	var out changeSet
	if p.ID != item || p.Type != "fileChange" || len(p.Changes) == 0 {
		return out, errChanged
	}
	switch p.Status {
	case "inProgress", "completed", "declined", "failed":
		out.Status = p.Status
	default:
		return out, errChanged
	}
	remaining := 512 << 10
	for _, f := range p.Changes {
		if remaining <= 0 || len(out.Files) >= 80 {
			break
		}
		switch f.Kind.Type {
		case "update", "add", "delete":
		default:
			return changeSet{}, errChanged
		}
		file := patchFile{Name: safeName(f.Path), MoveTo: safeName(f.Kind.MovePath), Kind: f.Kind.Type}
		if file.Name == "" {
			return changeSet{}, errChanged
		}
		if !approval && f.Kind.MovePath != "" && f.Kind.Type == "update" {
			// Codex can append a second copy of the move destination. Remove
			// the metadata before truncating so a partial path cannot leak.
			// Lines belonging to the actual file carry a unified diff prefix.
			suffix := "Moved to: " + f.Kind.MovePath
			text := strings.TrimSuffix(f.Diff, "\n")
			if text == suffix || strings.HasSuffix(text, "\n"+suffix) {
				f.Diff = strings.TrimSuffix(text, suffix)
			}
		}
		// Emit complete lines only, with a bounded number of rendered rows.
		limit := min(remaining, 128<<10)
		size := 0
		for i, line := range strings.SplitAfterN(f.Diff, "\n", 2501) {
			if i >= 2500 || len(line) > 8192 || size+len(line) > limit {
				break
			}
			size += len(line)
		}
		file.Truncated = size < len(f.Diff)
		file.Diff = strings.Map(func(r rune) rune {
			if unicode.In(r, unicode.Bidi_Control) || (unicode.IsControl(r) && r != '\n' && r != '\r' && r != '\t') {
				return '\uFFFD'
			}
			return r
		}, f.Diff[:size])
		remaining -= size
		if !approval {
			// Bind a summary selection to this server-reported change. The path is
			// included in the digest only, never used to open a file.
			key, _ := json.Marshal([]any{item, f.Path, f.Kind, f.Diff})
			file.Key = digest(key)
		}
		out.Files = append(out.Files, file)
	}
	out.Omitted = len(p.Changes) - len(out.Files)
	return out, nil
}

func (c *rpc) readChanges(thread, turn, item string) (changeSet, error) {
	var none changeSet
	if thread == "" || turn == "" || item == "" || len(thread) > 150 || len(turn) > 150 || len(item) > 300 {
		return none, errInput
	}
	var result struct {
		Data []struct {
			TurnID string
			Item   patchItem
		}
	}
	params := wire{"threadId": thread, "turnId": turn, "itemIds": []string{item}, "deferImages": true}
	if err := c.call("thread/items/read", params, &result); err != nil {
		return none, err
	}
	if len(result.Data) > 0 {
		if len(result.Data) != 1 || result.Data[0].TurnID != turn {
			return none, errChanged
		}
		return result.Data[0].Item.preview(item)
	}
	// Pending edits are delivered on resume before they enter item history.
	var pending patchItem
	stale := false
	c.observe = func(n notification) {
		if n.Method == "account/updated" {
			stale = true
		}
		if n.Params.ThreadID != thread {
			return
		}
		if n.Method == "turn/completed" && n.Params.Turn.ID == turn {
			stale = true
		}
		if n.Params.TurnID != turn || (n.Method != "item/started" && n.Method != "item/completed") {
			return
		}
		var p patchItem
		if json.Unmarshal(n.Params.Item, &p) == nil && p.ID == item {
			pending = p
		}
	}
	defer func() { c.observe = nil }()
	if err := c.resume(thread); err != nil {
		return none, err
	}
	var latest struct{ Data []rawTurn }
	if err := c.call("thread/turns/list", wire{"threadId": thread, "limit": 1, "itemsView": "notLoaded", "sortDirection": "desc"}, &latest); err != nil {
		return none, err
	}
	if stale || len(latest.Data) != 1 || latest.Data[0].ID != turn || latest.Data[0].Status != "inProgress" || pending.Status != "inProgress" {
		return none, errChanged
	}
	return pending.preview(item)
}
