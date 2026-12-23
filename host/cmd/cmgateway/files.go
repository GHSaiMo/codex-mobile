package main

import (
	"os"
	"path/filepath"
	"strings"
	"unicode"
	"unicode/utf8"
)

type fileHit struct {
	Root, Path string
	MatchType  string `json:"match_type"`
}

func validFileText(s string) bool {
	return utf8.ValidString(s) && strings.IndexFunc(s, func(r rune) bool {
		return (r != ' ' && !unicode.IsGraphic(r)) || strings.ContainsRune("\\:\"<>|?*", r)
	}) < 0
}

// Search only below a registered, unambiguous project. Never let the phone
// specify a root. The account and thread are checked by connected().
func searchRoot(cwd, explicit string, projects []projectRecord) (string, error) {
	if !filepath.IsAbs(cwd) {
		return "", errDenied
	}
	dir, err := filepath.EvalSymlinks(cwd)
	if err != nil {
		return "", errDenied
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", errDenied
	}
	home = canonicalIfPresent(home)
	if home == dir || strings.HasPrefix(home, dir+string(filepath.Separator)) || filepath.Dir(dir) == dir {
		return "", errDenied
	}
	normalizeRoots(projects)
	id := projectID("", dir, projects)
	if id == "" || explicit != "" && explicit != id {
		return "", errDenied
	}
	for _, p := range projects {
		if p.ID != id {
			continue
		}
		for _, r := range p.Roots {
			if !filepath.IsAbs(r.Path) || filepath.Dir(r.Path) == r.Path || home == r.Path || strings.HasPrefix(home, r.Path+string(filepath.Separator)) {
				continue
			}
			rel, e := filepath.Rel(r.Path, dir)
			if e == nil && (rel == "." || safeRelative(rel)) {
				return dir, nil
			}
		}
	}
	return "", errDenied
}

func safeRelative(path string) bool {
	if len(path) > 512 || !filepath.IsLocal(path) || filepath.Clean(path) != path || !validFileText(path) {
		return false
	}
	for _, s := range strings.Split(path, string(filepath.Separator)) {
		if strings.HasPrefix(s, ".") || strings.TrimSpace(s) != s {
			return false
		}
		switch strings.ToLower(s) {
		case "node_modules", "vendor", "private-docs", "private_docs", "credentials", "credentials.json", "id_rsa", "id_ed25519", "auth.json", "secrets.json", "secrets.yaml", "secrets.yml":
			return false
		}
		switch strings.ToLower(filepath.Ext(s)) {
		case ".pem", ".p12", ".pfx", ".key", ".env", ".mobileprovision", ".keystore", ".jks":
			return false
		}
	}
	return true
}

func visibleFiles(dir string, hits []fileHit) ([]string, error) {
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, errDenied
	}
	defer root.Close()
	out := []string{}
	seen := map[string]bool{}
hits:
	for _, h := range hits {
		if h.Root != dir || h.MatchType != "file" || !safeRelative(h.Path) || seen[h.Path] {
			continue
		}
		seen[h.Path] = true
		// A name from the fuzzy index may be stale or traverse a symlink.
		for path := h.Path; path != "."; path = filepath.Dir(path) {
			st, e := root.Lstat(path)
			if e != nil || st.Mode()&os.ModeSymlink != 0 || (path == h.Path && !st.Mode().IsRegular()) {
				continue hits
			}
		}
		out = append(out, filepath.ToSlash(h.Path))
		if len(out) == 30 {
			break
		}
	}
	return out, nil
}

func (c *rpc) searchFiles(thread, query string) ([]string, error) {
	if query == "" || len(query) > 128 || !safeRelative(query) {
		return nil, errInput
	}
	dir, err := c.workspaceRoot(thread)
	if err != nil {
		return nil, err
	}
	var results struct{ Files []fileHit }
	if err = c.call("fuzzyFileSearch", wire{"query": query, "roots": []string{dir}}, &results); err != nil {
		return nil, err
	}
	return visibleFiles(dir, results.Files)
}

func (c *rpc) workspaceRoot(thread string) (string, error) {
	var t struct{ Thread threadSummary }
	if err := c.call("thread/read", wire{"threadId": thread, "includeTurns": false}, &t); err != nil {
		return "", err
	}
	if t.Thread.ID != thread {
		return "", errDenied
	}
	var ps struct{ Data []projectRecord }
	if err := c.call("project/list", wire{"limit": 80}, &ps); err != nil {
		return "", err
	}
	dir, err := searchRoot(t.Thread.Cwd, t.Thread.ProjectID, ps.Data)
	if err != nil {
		return "", err
	}
	return dir, nil
}
