package main

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestIndependentChat(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	a := action{Kind: "standalone", Text: "Hello", RequestID: random(16)}
	for _, bad := range []action{
		{Kind: "create", Text: "go"}, {Kind: "standalone", Project: "../../x", Text: "go"},
		{Kind: "standalone", Thread: "chat", Text: "go"}, {Kind: "standalone", Turn: "one", Text: "go"},
		{Kind: "standalone", Text: " "},
	} {
		bad.RequestID = random(16)
		if bad.validate() != errInput {
			t.Errorf("accepted %+v", bad)
		}
	}
	if a.validate() != nil {
		t.Fatal("first turn")
	}
	root := filepath.Join(canonicalIfPresent(home), "Library", "Application Support", "Codex Mobile", "Conversations")
	seen := map[string]bool{}
	for range 2 {
		args, err := new(rpc).newThreadArgs(a)
		if err != nil {
			t.Fatal(err)
		}
		path := args["cwd"].(string)
		info, err := os.Stat(path)
		if err != nil || len(args) != 1 || seen[path] || filepath.Dir(path) != root || !info.IsDir() || info.Mode().Perm()&0077 != 0 {
			t.Fatal("unisolated chat directory", err)
		}
		seen[path] = true
	}
	if err := os.Rename(root, root+"-old"); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(root+"-old", root); err != nil {
		t.Fatal(err)
	}
	if _, err := independentDirectory(); err != errDenied {
		t.Fatal("redirected base", err)
	}
}

func TestTurnOutline(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		for range 2 {
			var req struct {
				ID     int
				Method string
				Params struct {
					ThreadID, Cursor, ItemsView, SortDirection string
					Limit                                      int
					DeferImages                                bool
				}
			}
			if ws.ReadJSON(&req) != nil || req.Method != "thread/turns/list" || req.Params.ThreadID != "chat" || req.Params.ItemsView != "summary" || !req.Params.DeferImages || req.Params.Limit != 64 || req.Params.SortDirection != "desc" || req.Params.Cursor == "" {
				t.Error("unbounded or incorrectly scoped request")
				return
			}
			ws.WriteJSON(wire{"id": req.ID, "result": wire{"nextCursor": "older", "data": []wire{
				{"id": "t", "startedAt": 55, "status": "completed", "items": []wire{
					{"type": "userMessage", "id": "q", "content": []wire{{"type": "text", "text": "问\n  答"}}},
					{"type": "agentMessage", "id": "comment", "text": "private preamble"},
					{"type": "commandExecution", "id": "call", "command": "private command"},
					{"type": "agentMessage", "id": "a", "text": strings.Repeat("文", 181)},
				}}, {"id": "prev", "status": "interrupted"},
			}}})
		}
	}))
	defer s.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer ws.Close()
	c := rpc{ws: ws}
	if _, err := c.outline("chat", strings.Repeat("c", 4097)); err != errInput {
		t.Fatal("oversized cursor")
	}
	page, err := c.outline("chat", "prior")
	if err != nil || len(page.Items) != 2 || page.Cursor != "older" || page.Items[1].ID != "prev" {
		t.Fatal(page, err)
	}
	row := page.Items[0]
	b, _ := json.Marshal(page)
	if row.ID != "t" || row.StartedAt != 55 || row.Prompt != "问 答" || row.Reply != strings.Repeat("文", 180)+"…" || strings.Contains(string(b), "private") {
		t.Fatal("summary exposed more than the question and final reply", row)
	}
	if _, err := c.outline("chat", "older"); err != errChanged {
		t.Fatal("repeated cursor")
	}
}
