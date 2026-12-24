package main

import (
	"path/filepath"
	"strings"
)

// Keep host paths in the RPC representation. Neither roots nor cwd cross the LAN.
type projectRecord struct {
	Project
	Roots []struct{ Path string }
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
