package relay

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/gorilla/websocket"
)

func dialTestWSConn(t *testing.T, serverHandler func(*websocket.Conn)) *websocket.Conn {
	t.Helper()
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		serverHandler(ws)
	}))
	t.Cleanup(srv.Close)

	wsURL := "ws" + strings.TrimPrefix(srv.URL, "http")
	ws, _, err := websocket.DefaultDialer.Dial(wsURL, nil)
	if err != nil {
		t.Fatalf("dial test ws: %v", err)
	}
	t.Cleanup(func() { _ = ws.Close() })
	return ws
}

func TestWSNetConn_RefreshDeadlinesSurviveBackwardWallClockJump(t *testing.T) {
	sendCh := make(chan struct{})
	ws := dialTestWSConn(t, func(srvWS *websocket.Conn) {
		// Echo / drain client writes while waiting to send a delayed frame.
		go func() {
			for {
				if _, _, err := srvWS.ReadMessage(); err != nil {
					return
				}
			}
		}()
		<-sendCh
		_ = srvWS.WriteMessage(websocket.BinaryMessage, []byte("pong-data"))
		time.Sleep(200 * time.Millisecond)
	})

	conn := newWSNetConnWithOptions(ws, wsConnOptions{
		pingInterval: 10 * time.Second,
		pongWait:     400 * time.Millisecond,
		writeWait:    400 * time.Millisecond,
	})
	defer conn.Close()

	// Record a deadline timestamp 5 seconds ahead (as before an NTP backward step),
	// then tighten the underlying socket deadlines so only a real Set*Deadline call
	// can keep the connection alive.
	futureWall := time.Unix(0, time.Now().Add(5*time.Second).UnixNano())
	conn.refreshReadDeadline(futureWall)
	if err := ws.SetReadDeadline(time.Now().Add(20 * time.Millisecond)); err != nil {
		t.Fatal(err)
	}

	// Simulate wall clock stepping backward to now: refreshReadDeadline MUST NOT
	// throttle just because nowNs - prev < 0.
	nowWall := time.Unix(0, time.Now().UnixNano())
	conn.refreshReadDeadline(nowWall)

	time.Sleep(60 * time.Millisecond)
	close(sendCh)

	buf := make([]byte, 32)
	n, err := conn.Read(buf)
	if err != nil {
		t.Fatalf("read failed after backward wall-clock jump (deadline was not refreshed): %v", err)
	}
	if string(buf[:n]) != "pong-data" {
		t.Fatalf("unexpected payload %q", string(buf[:n]))
	}

	// Same check for write deadline refresh after a backward wall-clock jump.
	conn.writeMu.Lock()
	conn.refreshWriteDeadlineLocked(futureWall, 400*time.Millisecond, false)
	if err := ws.SetWriteDeadline(time.Now().Add(1 * time.Millisecond)); err != nil {
		conn.writeMu.Unlock()
		t.Fatal(err)
	}
	time.Sleep(15 * time.Millisecond)
	conn.refreshWriteDeadlineLocked(time.Unix(0, time.Now().UnixNano()), 400*time.Millisecond, false)
	writeErr := ws.WriteMessage(websocket.BinaryMessage, []byte("hello"))
	conn.writeMu.Unlock()
	if writeErr != nil {
		t.Fatalf("write failed after backward wall-clock jump (deadline was not refreshed): %v", writeErr)
	}
}

func TestWSNetConn_QueuedPongDoesNotRewindWriteDeadline(t *testing.T) {
	ws := dialTestWSConn(t, func(srvWS *websocket.Conn) {
		for {
			if _, _, err := srvWS.ReadMessage(); err != nil {
				return
			}
		}
	})

	conn := newWSNetConnWithOptions(ws, wsConnOptions{
		pingInterval: 10 * time.Second,
		pongWait:     500 * time.Millisecond,
		writeWait:    80 * time.Millisecond,
	})
	defer conn.Close()

	// Hold writeMu while invoking the Ping handler so it captures its arrival
	// timestamp and refreshes the read deadline, then blocks waiting for writeMu.
	conn.writeMu.Lock()
	conn.lastReadDeadlineNs.Store(noDeadlineTimestamp)

	pingErrCh := make(chan error, 1)
	go func() {
		pingErrCh <- ws.PingHandler()("queued-ping")
	}()

	deadline := time.Now().Add(2 * time.Second)
	for conn.lastReadDeadlineNs.Load() == noDeadlineTimestamp {
		if time.Now().After(deadline) {
			conn.writeMu.Unlock()
			t.Fatal("timed out waiting for Ping handler to refresh read deadline")
		}
		time.Sleep(time.Millisecond)
	}

	// Simulate an in-flight write advancing the write deadline while the Pong
	// is queued behind writeMu.
	time.Sleep(25 * time.Millisecond)
	conn.refreshWriteDeadlineLocked(time.Now(), 80*time.Millisecond, false)
	afterPrecedingWriteNs := conn.lastWriteDeadlineNs.Load()
	conn.writeMu.Unlock()

	if err := <-pingErrCh; err != nil {
		t.Fatalf("queued pong failed: %v", err)
	}
	if got := conn.lastWriteDeadlineNs.Load(); got < afterPrecedingWriteNs {
		t.Fatalf("queued pong rewound write deadline timestamp: got %d < preceding write %d", got, afterPrecedingWriteNs)
	}
}

