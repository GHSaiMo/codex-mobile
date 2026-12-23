package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestAppliedSummary(t *testing.T) {
	const patch = `{"type":"fileChange","status":"completed","id":"a","changes":[{"path":"/private/src/file.swift","kind":{"type":"update","move_path":"/private/out/name.swift"},"diff":"--- a\n+++ b\n@@ -1 +1 @@\n--- redacted\n+++ redacted\nMoved to: /private/out/name.swift\n"},{"path":"/private/out/file.swift","kind":{"type":"add"},"diff":"two\nlines\n"},{"path":"/private/file.swift","kind":{"type":"delete"},"diff":"removed"}]}`
	items := []json.RawMessage{json.RawMessage(patch)}
	for _, status := range []string{"failed", "declined", "inProgress"} {
		items = append(items, json.RawMessage(strings.Replace(patch, "completed", status, 1)))
	}
	var result appliedPage
	result.appendTurn(rawTurn{ID: "turn", Items: items})
	if result.Partial || len(result.Items) != 3 {
		t.Fatal(result)
	}
	a, b, c := result.Items[0], result.Items[1], result.Items[2]
	if a.Turn != "turn" || a.Item != "a" || a.Added != 1 || a.Removed != 1 || a.MoveTo != "name.swift" || a.Name != "file.swift" || b.Added != 2 || c.Removed != 1 || a.ID == b.ID || b.ID == c.ID {
		t.Fatal(result)
	}
	raw, _ := json.Marshal(result)
	if strings.Contains(string(raw), "/private") || strings.Contains(string(raw), "redacted") {
		t.Fatal("exposed file contents or directory")
	}
	var item patchItem
	if json.Unmarshal(items[0], &item) != nil {
		t.Fatal("invalid test input")
	}
	detail, _ := item.preview("a")
	if detail.Files[0].Key != a.ID {
		t.Fatal("selection mismatch")
	}
	item.Changes[0].Diff = "revised"
	changed, _ := item.preview("a")
	if changed.Files[0].Key == a.ID {
		t.Fatal("stale preview")
	}
}

func TestAppliedPages(t *testing.T) {
	for _, test := range []struct {
		mode   string
		count  int
		cursor string
	}{{"skip", 2, "older"}, {"empty", 4, "next4"}, {"stale", 1, "initial"}} {
		t.Run(test.mode, func(t *testing.T) {
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				ws, e := up.Upgrade(w, r, nil)
				if e != nil {
					t.Error(e)
					return
				}
				defer ws.Close()
				cursor := "initial"
				for i := 1; i <= test.count; i++ {
					var q struct {
						ID     int
						Method string
						Params struct {
							ThreadID, ItemsView, Cursor, SortDirection string
							Limit                                      int
							DeferImages                                bool
						}
					}
					if ws.ReadJSON(&q) != nil || q.Method != "thread/turns/list" || q.Params.ThreadID != "one" || q.Params.Cursor != cursor || q.Params.Limit != 12 || q.Params.SortDirection != "desc" || q.Params.ItemsView != "full" || !q.Params.DeferImages {
						t.Error("list parameters", q)
						return
					}
					cursor = "next" + string(rune('0'+i))
					data := []wire{}
					if i == test.count {
						cursor = test.cursor
						if test.mode == "skip" {
							patch := wire{"type": "fileChange", "id": "it", "status": "completed", "changes": []wire{{"path": "file.txt", "diff": "text", "kind": wire{"type": "delete"}}}}
							data = []wire{{"id": "later", "items": []wire{patch}}, {"id": "earlier", "items": []wire{patch}}}
						}
					}
					if err := ws.WriteJSON(wire{"id": q.ID, "result": wire{"data": data, "nextCursor": cursor}}); err != nil {
						t.Error(err)
					}
				}
			}))
			defer s.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer ws.Close()
			client := rpc{ws: ws}
			result, err := client.appliedChanges("one", "initial")
			if test.mode == "stale" {
				if err != errChanged {
					t.Fatal(err)
				}
				return
			}
			if err != nil || result.Cursor != test.cursor || result.Partial || result.Items == nil {
				t.Fatal(err, result)
			}
			if test.mode == "skip" && (len(result.Items) != 2 || result.Items[0].Turn != "later" || result.Items[1].Turn != "earlier") {
				t.Fatal(result)
			}
		})
	}
}
