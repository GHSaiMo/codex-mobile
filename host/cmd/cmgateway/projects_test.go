package main

import (
	"encoding/json"
	"fmt"
	"path/filepath"
	"testing"
)

func TestProjectPagination(t *testing.T) {
	for _, variant := range []string{"two", "repeat", "changed", "oversized", "overflow", "error"} {
		t.Run(variant, func(t *testing.T) {
			n := 0
			got, partial, err := projectPages(func(method string, p, v any) error {
				args := p.(wire)
				if method != "project/list" || args["limit"] != 80 || (n == 0 && args["cursor"] != nil) || (n != 0 && args["cursor"] != fmt.Sprint(n)) {
					t.Fatalf("page %d params=%v", n, args)
				}
				n++
				if n == 1 {
					return json.Unmarshal([]byte(`{"data":[{"id":"first","roots":[{"path":"repo"}]}],"nextCursor":"1"}`), v)
				}
				switch variant {
				case "two":
					return json.Unmarshal([]byte(`{"data":[{"id":"first","roots":[{"path":"repo"}]},{"id":"next"}]}`), v)
				case "repeat":
					return json.Unmarshal([]byte(`{"data":[],"nextCursor":"1"}`), v)
				case "changed":
					return json.Unmarshal([]byte(`{"data":[{"id":"first","roots":[{"path":"different"}]}]}`), v)
				case "oversized":
					buf, _ := json.Marshal(wire{"data": make([]projectRecord, 81)})
					return json.Unmarshal(buf, v)
				case "overflow":
					return json.Unmarshal([]byte(fmt.Sprintf(`{"data":[{"id":"p%d"}],"nextCursor":"%d"}`, n, n)), v)
				default:
					return errDesktopUnavailable
				}
			})
			switch variant {
			case "two":
				if err != nil || partial || len(got) != 2 || got[1].ID != "next" {
					t.Fatal("missing second project page")
				}
			case "overflow":
				if !partial || n != 8 || err != nil {
					t.Fatal("unbounded project traversal")
				}
			default:
				if !partial || err == nil {
					t.Fatal("trusted incomplete catalog")
				}
			}
		})
	}
}

func TestPartialProjectOverview(t *testing.T) {
	for _, failure := range []error{errRPC, errChanged, errDesktopUnavailable} {
		calls := 0
		projects, partial, err := overviewProjects(func(_ string, _ any, v any) error {
			calls++
			if calls == 1 {
				raw, _ := json.Marshal(wire{"data": []wire{{"id": "test", "roots": []wire{{"path": fixturePath("/repo")}}}}, "nextCursor": "more"})
				return json.Unmarshal(raw, v)
			}
			return failure
		})
		if failure == errDesktopUnavailable {
			if err != failure {
				t.Fatal("transport errors must discard this candidate socket")
			}
			continue
		}
		if err != nil || !partial || len(projects) != 1 || projects[0].canStart() || len(projects[0].Roots) != 0 {
			t.Fatalf("unsafe partial catalog %+v", projects)
		}
		cwd := fixturePath("/repo")
		if projectID("", cwd, projects) != "" || projectID("test", cwd, projects) != "test" {
			t.Fatal("only explicit IDs can be used with incomplete catalog")
		}
	}
	rows, partial, err := overviewProjects(func(string, any, any) error { return errRPC })
	if !partial || len(rows) != 0 || err != nil {
		t.Fatal("unavailable project API blocked the thread list")
	}
}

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
