package main

import (
	"encoding/json"
	"github.com/gorilla/websocket"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestPatchBounds(t *testing.T) {
	var p patchItem
	raw := json.RawMessage(`{"id":"i","type":"fileChange","status":"declined","changes":[{"kind":{"type":"update","move_path":"/private/after"},"path":"/private/before","diff":"-removed\n+new\n"}]}`)
	if json.Unmarshal(raw, &p) != nil {
		t.Fatal("parse")
	}
	summary, _ := display(raw, "turn")
	encoded, _ := json.Marshal(summary)
	if !summary.Changes || strings.Contains(string(encoded), "private") || strings.Contains(string(encoded), "removed") {
		t.Fatal("history disclosed diff")
	}
	out, err := p.preview("i")
	if err != nil || out.Status != "declined" || out.Files[0].Name != "before" || out.Files[0].MoveTo != "after" {
		t.Fatal(out, err)
	}
	if _, err = p.preview("another"); err != errChanged {
		t.Fatal("wrong item")
	}
	p.Changes[0].Diff = "first\n" + strings.Repeat("a", 8193)
	out, err = p.preview("i")
	if err != nil || out.Files[0].Diff != "first\n" || !out.Files[0].Truncated {
		t.Fatal("truncation")
	}
	p.Type = "commandExecution"
	if _, err = p.preview("i"); err != errChanged {
		t.Fatal("wrong item type")
	}
}
func TestPatchReads(t *testing.T) {
	for _, state := range []string{"history", "pending", "cross-turn", "finished"} {
		t.Run(state, func(t *testing.T) {
			s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				up := websocket.Upgrader{}
				ws, err := up.Upgrade(w, r, nil)
				if err != nil {
					t.Error(err)
					return
				}
				defer ws.Close()
				item := wire{"id": "i", "type": "fileChange", "status": "completed", "changes": []wire{{"path": "/private/receipt.txt", "kind": wire{"type": "add"}, "diff": "hello\n"}}}
				for _, method := range []string{"thread/items/read", "thread/resume", "thread/turns/list"} {
					var call struct {
						ID     int
						Method string
						Params struct {
							ThreadID, TurnID string
							ItemIDs          []string
						}
					}
					if ws.ReadJSON(&call) != nil || call.Method != method || call.Params.ThreadID != "chat" {
						t.Error("unexpected request", method)
						return
					}
					var value wire
					switch method {
					case "thread/items/read":
						if call.Params.TurnID != "t" || len(call.Params.ItemIDs) != 1 || call.Params.ItemIDs[0] != "i" {
							t.Error("wrong key")
						}
						if state == "history" || state == "cross-turn" {
							tid := "t"
							if state == "cross-turn" {
								tid = "x"
							}
							ws.WriteJSON(wire{"id": call.ID, "result": wire{"data": []wire{{"turnId": tid, "item": item}}}})
							return
						}
						value = wire{"data": []wire{}}
					case "thread/resume":
						item["status"] = "inProgress"
						ws.WriteJSON(wire{"method": "item/started", "params": wire{"threadId": "chat", "turnId": "t", "item": item}})
						value = wire{"thread": wire{"id": "chat"}}
					default:
						v := "inProgress"
						if state == "finished" {
							v = "completed"
						}
						value = wire{"data": []wire{{"id": "t", "status": v}}}
					}
					ws.WriteJSON(wire{"id": call.ID, "result": value})
				}
			}))
			defer s.Close()
			ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
			if err != nil {
				t.Fatal(err)
			}
			defer ws.Close()
			c := rpc{ws: ws}
			result, err := c.readChanges("chat", "t", "i")
			if state == "finished" || state == "cross-turn" {
				if err != errChanged {
					t.Fatal("stale change exposed")
				}
				return
			}
			if err != nil || len(result.Files) != 1 || result.Files[0].Name != "receipt.txt" || result.Files[0].Diff != "hello\n" {
				t.Fatal(result, err)
			}
		})
	}
}
