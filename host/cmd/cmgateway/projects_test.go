package main

import (
	"encoding/json"
	"path/filepath"
	"testing"
)

func TestResolveProject(t *testing.T) {
	var ps []projectRecord
	if json.Unmarshal([]byte(`[{"id":"one","name":"One","roots":[{"path":"/work/a"},{"path":"/shared"}]},{"id":"two","roots":[{"path":"/work/a/sub/"},{"path":"/shared"}]}]`), &ps) != nil {
		t.Fatal("fixture")
	}
	for _, p := range ps {
		for i := range p.Roots {
			p.Roots[i].Path = fixturePath(p.Roots[i].Path)
		}
	}
	for _, v := range [][3]string{{"", "/work/a", "one"}, {"", "/work/abc", ""}, {"", "/work/a/sub/lib", "two"}, {"", "/work/a/../../x", ""}, {"", "/shared/x", ""}, {"two", "/work/a", "two"}, {"", "relative", ""}, {"", "/work/a/.", "one"}} {
		if got := projectID(v[0], fixturePath(v[1]), ps); got != v[2] {
			t.Errorf("%v got %q", v, got)
		}
	}
}

func fixturePath(s string) string {
	if windowsHost && len(s) > 0 && s[0] == '/' {
		return filepath.FromSlash("C:" + s)
	}
	return s
}
