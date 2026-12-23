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

func projectID(explicit, cwd string, projects []projectRecord) string {
	if explicit != "" || !filepath.IsAbs(cwd) {
		return explicit
	}
	cwd = filepath.Clean(cwd)
	best, depth, ambiguous := "", -1, false
	for _, p := range projects {
		for _, r := range p.Roots {
			if !filepath.IsAbs(r.Path) {
				continue
			}
			root := filepath.Clean(r.Path)
			if root == "/" || (root != cwd && !strings.HasPrefix(cwd, root+string(filepath.Separator))) {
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
