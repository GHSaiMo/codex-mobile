package main

import (
	"bytes"
	"encoding/json"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

func (a access) canApproveFiles() bool { return a.Changes && a.PatchApproval }
func (a access) canReply(r *reviewReply) bool {
	if r == nil {
		return false
	}
	if r.PatchVersion != "" {
		return a.canApproveFiles() && len(r.PatchVersion) == 64
	}
	return a.Review
}

// The stream advertises the request. Reading a complete, current proposal
// requires a separate replay. The desktop retains directory/session grants.
func (n notification) patchPrompt(r review, a access, pid int) review {
	p := n.Params
	if p.ItemID == "" || len(p.ItemID) > 300 || p.StartedAtMs <= 0 ||
		specified(p.GrantRoot) || specified(p.AdditionalPermissions) || specified(p.NetworkApprovalContext) ||
		p.EnvironmentID != "" && p.EnvironmentID != "local" || p.Reason != "" && !printable(p.Reason) || len(p.AvailableDecisions) != 0 {
		return r
	}
	if !a.canApproveFiles() {
		r.MissingGrant = "patch"
		return r
	}
	r.patchItemID = p.ItemID
	r.Kind = "patch"
	r.Reason = p.Reason
	r.Choices = []string{"accept", "decline", "cancel"}
	data, _ := json.Marshal([]any{pid, n.Method, p.ThreadID, p.ItemID, p.StartedAtMs, r})
	r.Version = digest(data)
	return r
}

type approvalPatch struct {
	Files   []patchFile `json:"files"`
	Version string      `json:"version"`
}

type patchReplay struct {
	items   map[string]json.RawMessage
	size    int
	invalid bool
}

func (p *patchReplay) observe(n notification) {
	if p.invalid {
		return
	}
	switch n.Method {
	case "item/fileChange/patchUpdated":
		// Never approve through an update that raced the replay. A subsequent
		// fresh subscription will supply the complete replacement item.
		p.invalid = true
	case "item/started", "item/completed":
		var meta struct{ ID, Type string }
		raw := n.Params.Item
		if json.Unmarshal(raw, &meta) != nil || meta.Type != "fileChange" {
			return
		}
		if p.items == nil {
			p.items = make(map[string]json.RawMessage)
		}
		if n.Method == "item/completed" {
			p.items[meta.ID] = nil
			return
		}
		p.size += len(raw)
		if _, exists := p.items[meta.ID]; exists || meta.ID == "" || len(p.items) >= 80 || p.size > 4<<20 {
			p.invalid = true
			return
		}
		p.items[meta.ID] = raw
	}
}

func approvalPath(path string) bool {
	if !filepath.IsAbs(path) || filepath.Clean(path) != path || !printable(path) || filepath.Dir(path) == path || strings.ContainsAny(path, "\r\n\t") {
		return false
	}
	for _, part := range strings.Split(filepath.ToSlash(path), "/") {
		if part != strings.TrimSpace(part) {
			return false
		}
	}
	return true
}

func (p patchReplay) forReview(r review) (approvalPatch, error) {
	var out approvalPatch
	data := p.items[r.patchItemID]
	if p.invalid || r.Kind != "patch" || r.Version == "" || len(data) == 0 || !utf8.Valid(data) {
		return out, errChanged
	}
	// Unknown patch shapes or missing content cannot be safely shown for
	// approval. A bounded read-only preview remains available independently.
	var current struct {
		patchItem
		StartedAtMs   int64
		CompletedAtMs *int64
	}
	decoder := json.NewDecoder(bytes.NewReader(data))
	decoder.DisallowUnknownFields()
	if decoder.Decode(&current) != nil || current.Status != "inProgress" || current.StartedAtMs <= 0 || current.CompletedAtMs != nil {
		return out, errChanged
	}
	preview, err := current.projectChanges(r.patchItemID, true)
	if err != nil || preview.Omitted != 0 {
		return out, errChanged
	}
	for i, change := range current.Changes {
		file := &preview.Files[i]
		if !approvalPath(change.Path) || file.Truncated || file.Diff != change.Diff ||
			change.Diff == "" || strings.ContainsRune(change.Diff, '\uFFFD') ||
			strings.ContainsFunc(change.Diff, func(c rune) bool { return unicode.In(c, unicode.Cf) || unicode.IsControl(c) && c != '\t' && c != '\n' }) {
			return out, errChanged
		}
		if move := change.Kind.MovePath; move != "" && (change.Kind.Type != "update" || !approvalPath(move)) {
			return out, errChanged
		}
		file.Name = change.Path
		file.MoveTo = change.Kind.MovePath
	}
	signature, _ := json.Marshal([]any{r.Version, current.StartedAtMs, preview.Files})
	return approvalPatch{Files: preview.Files, Version: digest(signature)}, nil
}

func (c *rpc) patchPreview(a access, thread, turn, id, version string) (approvalPatch, error) {
	if !a.canApproveFiles() || !a.permits(thread) {
		return approvalPatch{}, errDenied
	}
	if turn == "" || len(turn) > 150 || len(id) != 64 || len(version) != 64 {
		return approvalPatch{}, errInput
	}
	pending, patches, err := c.pendingReview(a, thread, turn, id, true)
	if err != nil {
		return approvalPatch{}, err
	}
	if pending.Version != version {
		return approvalPatch{}, errChanged
	}
	return patches.forReview(pending)
}
