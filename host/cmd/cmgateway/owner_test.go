package main

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

// A test server gets exactly one read, then checks that no operation was
// written after the change. The real desktop and its accounts are not used.
func withOwnerProbe(t *testing.T, respond func(*websocket.Conn), check func(*rpc)) {
	t.Helper()
	done := make(chan struct{})
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		defer close(done)
		up := websocket.Upgrader{}
		ws, err := up.Upgrade(w, r, nil)
		if err != nil {
			t.Error(err)
			return
		}
		defer ws.Close()
		respond(ws)
		if _, _, err := ws.ReadMessage(); err == nil {
			t.Error("unexpected second RPC after access change")
		}
	}))
	defer s.Close()
	ws, _, err := websocket.DefaultDialer.Dial("ws"+strings.TrimPrefix(s.URL, "http"), nil)
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		ws.Close()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Error("owner probe did not close")
		}
	}()
	check(&rpc{ws: ws, watchingAccount: true})
}

func TestAccountNoticeBeforeAction(t *testing.T) {
	withOwnerProbe(t, func(ws *websocket.Conn) {
		var query struct {
			ID     int
			Method string
		}
		if ws.ReadJSON(&query) != nil || query.Method != "thread/turns/list" {
			t.Error("missing prerequisite")
			return
		}
		ws.WriteJSON(wire{"method": "account/updated", "params": wire{}})
		ws.WriteJSON(wire{"id": query.ID, "result": wire{"data": []wire{{"id": "turn", "status": "inProgress"}}}})
	}, func(c *rpc) {
		var latest struct{ Data []rawTurn }
		if err := c.call("thread/turns/list", wire{"threadId": "one"}, &latest); err != nil || len(latest.Data) != 1 || latest.Data[0].ID != "turn" {
			t.Fatal("dropped in-flight receipt")
		}
		if err := c.call("turn/steer", wire{"threadId": "one", "expectedTurnId": "turn"}, nil); err != errDesktopUnavailable {
			t.Fatal("ignored an identity notification", err)
		}
	})
}

func TestOwnerChangeDuringCheck(t *testing.T) {
	for _, tc := range []struct {
		variant string
		want    error
	}{
		{"changed", errDenied}, {"no-account", errDesktopUnavailable}, {"refresh", errDesktopUnavailable}, {"revoked", errDenied},
	} {
		t.Run(tc.variant, func(t *testing.T) {
			owner := desktopAccount{Email: "user@example.test", ID: "A"}
			grant := access{Account: owner.key(), Scope: "*"}
			g := gateway{updated: time.Now(), peers: []device{{ID: "device", Access: grant}}}
			withOwnerProbe(t, func(ws *websocket.Conn) {
				var req struct {
					ID     int
					Method string
					Params wire
				}
				if ws.ReadJSON(&req) != nil || req.Method != "account/read" || req.Params["refreshToken"] != false {
					t.Error("not a read-only check")
					return
				}
				result := owner
				switch tc.variant {
				case "changed":
					result.ID = "B"
				case "no-account":
					result = desktopAccount{}
				case "refresh":
					ws.WriteJSON(wire{"method": "account/updated", "params": wire{}})
				case "revoked":
					g.mu.Lock()
					g.peers = nil
					g.mu.Unlock()
				}
				ws.WriteJSON(wire{"id": req.ID, "result": wire{"account": result}})
			}, func(c *rpc) {
				if got := g.checkOwner(c, "device", grant); got != tc.want {
					t.Fatalf("got %v, expected %v", got, tc.want)
				}
				if tc.variant != "revoked" && !g.updated.IsZero() {
					t.Error("cached overview was not invalidated")
				}
			})
		})
	}
}
