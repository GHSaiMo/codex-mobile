package main

import (
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func predictionListener(t *testing.T) (string, string, *net.UnixListener) {
	t.Helper()
	root, err := os.MkdirTemp("", "pred")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(root) })
	run := filepath.Join(root, "run", "run-1")
	if err := os.MkdirAll(run, 0700); err != nil {
		t.Fatal(err)
	}
	addr := &net.UnixAddr{Name: filepath.Join(run, "pred.sock"), Net: "unix"}
	l, err := net.ListenUnix("unix", addr)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { l.Close() })
	if os.Chmod(addr.Name, 0600) != nil {
		t.Fatal("socket permissions")
	}
	return root, filepath.Join(run, "rpc.sock"), l
}

func TestGatewayPredictionPeer(t *testing.T) {
	dir, endpoint, l := predictionListener(t)
	c := rpc{pid: os.Getppid(), endpoint: endpoint}
	conn := c.predictionSocket(t.Context(), dir)
	if conn == nil {
		t.Fatal("test adapter's parent did not match")
	}
	conn.Close()
	reject := func(path string) {
		t.Helper()
		if conn := c.predictionSocket(t.Context(), path); conn != nil {
			conn.Close()
			t.Fatal("connected to an unrelated or untrusted adapter")
		}
	}
	reject(filepath.Join(dir, "other"))
	c.pid = os.Getpid()
	reject(dir)
	c.pid = os.Getppid()
	path := l.Addr().String()
	if os.Chmod(path, 0666) != nil {
		t.Fatal("fixture chmod")
	}
	reject(dir)
	if os.Chmod(path, 0600) != nil || os.Rename(path, path+".alt") != nil || os.Symlink(path+".alt", path) != nil {
		t.Fatal("fixture symlink")
	}
	reject(dir)
}

// Exercise a real Unix subscription through the normal authorized event
// writer, using only a synthetic App Server and a disposable loopback client.
func TestGatewayPredictionEvents(t *testing.T) {
	for _, mode := range []string{"snapshot", "unchanged", "replay", "legacy", "revoked", "account"} {
		t.Run(mode, func(t *testing.T) {
			readHead := mode == "unchanged" || mode == "replay"
			dir, endpoint, l := predictionListener(t)
			if mode == "legacy" {
				l.Close()
			}
			account := desktopAccount{Type: "chatgpt", Email: "test@example.test", ID: "account"}
			g := gateway{dir: dir, peers: []device{{ID: "phone"}}}
			grant := fullAccess(account.key())
			var heads atomic.Int32
			subscribe := func() *net.UnixConn {
				l.SetDeadline(time.Now().Add(2 * time.Second))
				s, err := l.AcceptUnix()
				if err != nil {
					return nil
				}
				s.SetDeadline(time.Now().Add(3 * time.Second))
				var sub wire
				if json.NewDecoder(s).Decode(&sub) != nil || len(sub) != 1 || sub["threadId"] != "t" {
					s.Close()
					return nil
				}
				return s
			}
			early := make(chan *net.UnixConn, 1)
			peer := make(chan func(wire) error, 1)
			c, closeServer := dialTestWS(t, func(ws *websocket.Conn) {
				var mu sync.Mutex
				send := func(m wire) error {
					mu.Lock()
					defer mu.Unlock()
					return ws.WriteJSON(m)
				}
				peer <- send
				for {
					var req struct {
						ID     int
						Method string
						Params wire
					}
					if ws.ReadJSON(&req) != nil {
						return
					}
					var result wire
					switch req.Method {
					case "collaborationMode/list":
						result = wire{"data": []wire{}}
					case "thread/resume":
						result = wire{"thread": wire{"id": "t", "status": wire{"type": "idle"}}, "itemsRevision": "rev"}
					case "account/read":
						result = wire{"account": wire{"type": "chatgpt", "email": account.Email, "id": account.ID}}
					case "thread/turns/list":
						heads.Add(1)
						if readHead {
							// Hold the last RPC until the adapter has received
							// the subscription, before any slow snapshot write.
							early <- subscribe()
						}
						if req.Params["threadId"] != "t" || (readHead && (req.Params["itemsView"] != "notLoaded" || req.Params["limit"] != float64(1))) {
							t.Error("invalid tip request")
						}
						if mode == "replay" {
							// A new turn arrives while the reconnect tip is in flight.
							for _, e := range []struct{ method, status string }{{"turn/started", "inProgress"}, {"turn/completed", "completed"}} {
								if send(wire{"method": e.method, "params": wire{"threadId": "t", "turn": wire{"id": "raced", "status": e.status}}}) != nil {
									return
								}
							}
						}
						result = wire{"data": []wire{{"id": "first", "status": "completed"}}, "itemsRevision": "rev"}
					default:
						t.Error("unexpected App Server request")
						return
					}
					if send(wire{"id": req.ID, "result": result}) != nil {
						return
					}
				}
			})
			defer closeServer()
			c.pid = os.Getppid()
			c.endpoint = endpoint
			notify := <-peer
			server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { g.events(w, r, c, "phone", grant, "t") }))
			defer server.Close()
			client := server.Client()
			client.Timeout = 6 * time.Second
			url := server.URL + "/v1/events?thread=t"
			want := "snapshot"
			if readHead || mode == "legacy" {
				url += "&sinceRev=" + formatSyncRevision("rev", grant) + "&itemWindow=200&anchorTurn=bogus"
				want = "sync"
			}
			res, err := client.Get(url)
			if err != nil {
				t.Fatal(err)
			}
			defer res.Body.Close()
			dec := json.NewDecoder(res.Body)
			next := func(kind string) wire {
				t.Helper()
				var m wire
				if err := dec.Decode(&m); err != nil || m["kind"] != kind {
					t.Fatalf("expected %s, got %v (%v)", kind, m["kind"], err)
				}
				return m
			}
			next(want)
			if mode == "legacy" {
				if heads.Load() != 0 {
					t.Fatal("legacy reconnect issued an additional RPC")
				}
				return
			}
			if heads.Load() != 1 {
				t.Fatal("missing or redundant tip read")
			}
			var s *net.UnixConn
			if readHead {
				s = <-early
			} else {
				s = subscribe()
			}
			if s == nil {
				t.Fatal("late or incorrect subscription")
			}
			defer s.Close()
			write := func(turn, text string) {
				t.Helper()
				if err := json.NewEncoder(s).Encode(composerPrediction{"t", turn, text}); err != nil {
					t.Fatal(err)
				}
			}
			verify := func(turn, text string) {
				t.Helper()
				m := next("composerPrediction")
				if len(m) != 4 || m["threadId"] != "t" || m["turnId"] != turn || m["suggestion"] != text {
					t.Fatal("unverified prediction exposed")
				}
			}
			write("bogus", "ignored")
			if mode == "replay" {
				for _, status := range []string{"inProgress", "completed"} {
					turn, _ := next("turn")["turn"].(map[string]any)
					if turn["id"] != "raced" || turn["status"] != status {
						t.Fatal("missing or out-of-order turn during tip read")
					}
				}
				write("first", "stale")
				write("raced", "current")
				verify("raced", "current")
				return
			}
			write("first", "one")
			verify("first", "one")
			if mode == "account" || mode == "revoked" {
				if mode == "revoked" {
					g.mu.Lock()
					g.peers = nil
					g.mu.Unlock()
					write("first", "cannot deliver")
				} else {
					if err := notify(wire{"method": "account/updated"}); err != nil {
						t.Fatal(err)
					}
				}
				var m wire
				if err := dec.Decode(&m); err != io.EOF {
					t.Fatalf("grant transition did not end stream: %v", err)
				}
				return
			}
			write("first", "")
			verify("first", "")
			for _, e := range []struct{ method, status string }{{"turn/started", "inProgress"}, {"turn/completed", "completed"}} {
				if err := notify(wire{"method": e.method, "params": wire{"threadId": "t", "turn": wire{"id": "second", "status": e.status}}}); err != nil {
					t.Fatal(err)
				}
				next("turn")
			}
			write("first", "stale")
			write("second", "two")
			verify("second", "two")
			s.Close()
			verify("second", "")
			if err := notify(wire{"method": "thread/queue/changed", "params": wire{"threadId": "t"}}); err != nil {
				t.Fatal(err)
			}
			next("queue")
		})
	}
}
