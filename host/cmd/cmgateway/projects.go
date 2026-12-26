package main

import (
	"path/filepath"
	"slices"
	"strings"
)

// Keep host paths in the RPC representation. Neither roots nor cwd cross the LAN.
type projectRecord struct {
	Project
	Roots []struct{ Path string }
}

func (p projectRecord) canStart() bool {
	return p.ID != "" && len(p.Roots) > 0 && filepath.IsAbs(p.Roots[0].Path)
}

// Older threads may have only a cwd. A partial catalog can be used for
// display, but cannot establish that a workspace root is unambiguous.
func projectPages(call func(string, any, any) error) ([]projectRecord, bool, error) {
	const pageSize = 80
	params := wire{"limit": pageSize}
	seen := map[string]int{}
	cursors := map[string]bool{}
	var rows []projectRecord
	for range 8 {
		var page struct {
			Data       []projectRecord
			NextCursor string
		}
		if err := call("project/list", params, &page); err != nil {
			return rows, true, err
		}
		if len(page.Data) > pageSize {
			return rows, true, errChanged
		}
		for _, item := range page.Data {
			if item.ID == "" {
				return rows, true, errChanged
			}
			if n, exists := seen[item.ID]; exists {
				if !slices.Equal(rows[n].Roots, item.Roots) {
					return rows, true, errChanged
				}
				continue
			}
			seen[item.ID] = len(rows)
			rows = append(rows, item)
		}
		cursor := page.NextCursor
		if cursor == "" {
			return rows, false, nil
		}
		if len(cursor) > 4096 || cursors[cursor] {
			return rows, true, errChanged
		}
		cursors[cursor] = true
		params["cursor"] = cursor
	}
	return rows, true, nil
}

// Keep the thread list usable when this experimental catalog is absent
// or changes between pages. Only explicit project IDs are reliable then.
// File access and project creation always require a fresh, complete list.
func overviewProjects(call func(string, any, any) error) ([]projectRecord, bool, error) {
	projects, partial, err := projectPages(call)
	if err != nil && err != errChanged && err != errRPC {
		return nil, true, err
	}
	if partial {
		for i := range projects {
			projects[i].Roots = nil
		}
	}
	return projects, partial, nil
}

func (c *rpc) allProjects() ([]projectRecord, error) {
	projects, partial, err := projectPages(c.call)
	if err != nil {
		return nil, err
	}
	if partial {
		return nil, errChanged
	}
	return projects, nil
}

// macOS may return /var or /tmp in project/list and /private/... in thread/list.
// Resolve once per listing. Keep missing roots for grouping historical sessions.
func canonicalIfPresent(path string) string {
	if filepath.IsAbs(path) {
		if real, err := filepath.EvalSymlinks(path); err == nil {
			return real
		}
	}
	return filepath.Clean(path)
}

func normalizeRoots(projects []projectRecord) {
	for _, p := range projects {
		for i, r := range p.Roots {
			p.Roots[i].Path = canonicalIfPresent(r.Path)
		}
	}
}

func projectID(explicit, cwd string, projects []projectRecord) string {
	if explicit != "" || !filepath.IsAbs(cwd) {
		return explicit
	}
	cwd = canonicalIfPresent(cwd)
	best, depth, ambiguous := "", -1, false
	for _, p := range projects {
		for _, r := range p.Roots {
			if !filepath.IsAbs(r.Path) {
				continue
			}
			root := filepath.Clean(r.Path)
			if filepath.Dir(root) == root || !hostContains(root, cwd) {
				continue
			}
			if len(root) > depth {
				best, depth, ambiguous = p.ID, len(root), false
			} else if len(root) == depth && best != p.ID {
				ambiguous = true
			}
		}
	}
	if ambiguous {
		return ""
	}
	return best
}

func sameHostPath(a, b string) bool {
	if windowsHost {
		return strings.EqualFold(a, b)
	}
	return a == b
}
func hostContains(root, name string) bool {
	rel, err := filepath.Rel(root, name)
	return err == nil && filepath.IsLocal(rel)
}

func (a action) projectAdmin() bool {
	switch a.Kind {
	case "reorderProject", "renameProject", "deleteProject":
		return true
	}
	return false
}

// Project mutations never accept or forward host filesystem roots from mobile.
func (g *gateway) organizeProjectWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" {
		return r, errDenied
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	defer g.invalidate()
	switch a.Kind {
	case "reorderProject":
		var before any
		if a.Entry != "" {
			before = a.Entry
		}
		if err := c.call("project/move", wire{"projectId": a.Project, "beforeProjectId": before}, nil); err != nil {
			return r, err
		}
		r.Outcome = "moved"
		return r, nil
	case "renameProject":
		name := strings.TrimSpace(a.Text)
		if name == "" {
			return r, errInput
		}
		if err := c.call("project/update", wire{"projectId": a.Project, "name": name}, nil); err != nil {
			return r, err
		}
		r.Outcome = "renamed"
		return r, nil
	case "deleteProject":
		if err := c.call("project/delete", wire{"projectId": a.Project}, nil); err != nil {
			return r, err
		}
		r.Outcome = "deleted"
		return r, nil
	default:
		return r, errInput
	}
}
