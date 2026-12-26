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
