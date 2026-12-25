package relay

import (
	"context"
	"io"
	"log/slog"
	"net"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/gorilla/websocket"
	"github.com/hashicorp/yamux"
)

func TestLoadOrCreateMachineID(t *testing.T) {
	dir := t.TempDir()
	id1, err := LoadOrCreateMachineID(dir)
	if err != nil || len(id1) < 16 {
		t.Fatalf("LoadOrCreateMachineID: id=%q err=%v", id1, err)
	}
	id2, err := LoadOrCreateMachineID(dir)
	if err != nil || id2 != id1 {
		t.Fatalf("machine ID not stable across reload: %q vs %q (err=%v)", id1, id2, err)
	}
}

func TestStreamListenerEnqueueAcceptClose(t *testing.T) {
	ln := NewStreamListener()
	c1, c2 := net.Pipe()
	defer c1.Close()
	if !ln.Enqueue(c2) {
		t.Fatal("Enqueue returned false on open listener")
	}
	got, err := ln.Accept()
	if err != nil || got != c2 {
		t.Fatalf("Accept mismatch: got=%v err=%v", got, err)
	}
	_ = got.Close()
	if err := ln.Close(); err != nil {
		t.Fatal(err)
	}
	c3, c4 := net.Pipe()
	defer c3.Close()
	if ln.Enqueue(c4) {
		t.Fatal("Enqueue succeeded after Close")
	}
}

func TestSortProbeResultsTierAndTiebreak(t *testing.T) {
	results := []nodeProbeResult{
		{node: NodeConfig{ID: "sg1-cf", Priority: 999}, rtt: 10 * time.Millisecond, successes: 3, attempts: 3, ok: true, idx: 6},
		{node: NodeConfig{ID: "hk2-direct", Priority: 8}, rtt: 40 * time.Millisecond, successes: 3, attempts: 3, ok: true, idx: 1},
		{node: NodeConfig{ID: "hk1-direct", Priority: 5}, rtt: 50 * time.Millisecond, successes: 3, attempts: 3, ok: true, idx: 0},
	}
	sortProbeResults(results)
	// hk1-direct (50ms, idx 0) is within 15ms tiebreak of hk2-direct (40ms, idx 1),
	// and both healthy direct nodes beat sg1-cf (10ms, priority 999 fallback).
	if results[0].node.ID != "hk1-direct" {
		t.Fatalf("winner=%s, want hk1-direct", results[0].node.ID)
	}
	if results[2].node.ID != "sg1-cf" {
		t.Fatalf("fallback rank=%s, want sg1-cf last", results[2].node.ID)
	}
}

func TestDetectSleepWakeJumpAndPoolMaxHeader(t *testing.T) {
	base := time.Now()
	if _, jumped := detectSleepWakeJump(base, base, base.Add(5*time.Second), 5*time.Second, 25*time.Second); jumped {
		t.Fatal("normal tick falsely detected as sleep")
	}
	if gap, jumped := detectSleepWakeJump(base, base, base.Add(40*time.Second), 5*time.Second, 25*time.Second); !jumped || gap < 30*time.Second {
		t.Fatalf("sleep jump missed: gap=%v jumped=%v", gap, jumped)
	}

	resp := &http.Response{Header: http.Header{HeaderPoolMaxConns: []string{"4"}}}
	if got := parsePoolMaxConns(resp); got != 4 {
		t.Fatalf("parsePoolMaxConns=%d, want 4", got)
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type interceptLogHandler struct {
	onMsg func(msg string)
}

func (h interceptLogHandler) Enabled(context.Context, slog.Level) bool { return true }
func (h interceptLogHandler) Handle(_ context.Context, r slog.Record) error {
	if h.onMsg != nil {
		h.onMsg(r.Message)
	}
	return nil
}
func (h interceptLogHandler) WithAttrs([]slog.Attr) slog.Handler { return h }
func (h interceptLogHandler) WithGroup(string) slog.Handler      { return h }

func httpOKResponse(req *http.Request) *http.Response {
	return &http.Response{
		StatusCode: http.StatusOK,
		Body:       io.NopCloser(strings.NewReader("ok")),
		Header:     make(http.Header),
		Request:    req,
	}
}

func TestRunNodeEpoch_Auth401RefreshSurvivesEpochCancelAndRecovers(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}

	var (
		mu              sync.Mutex
		expectedToken   = "tok-v1"
		slot0Conn       *websocket.Conn
		slot0Up         = make(chan struct{})
		slot0UpOnce     sync.Once
		v2Up            = make(chan struct{})
		v2UpOnce        sync.Once
		refreshStarted  = make(chan struct{})
		refreshStart1   sync.Once
		refreshCanceled atomic.Int32
	)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		want := expectedToken
		mu.Unlock()
		if r.Header.Get("Authorization") != "Bearer "+want {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "3")
		ws, err := upgrader.Upgrade(w, r, hdr)
		if err != nil {
			return
		}
		wsc := newWSNetConnWithOptions(ws, wsConnOptions{})
		sess, err := yamux.Server(wsc, defaultYamuxConfig())
		if err != nil {
			_ = wsc.Close()
			return
		}
		if want == "tok-v1" {
			mu.Lock()
			slot0Conn = ws
			// Immediately rotate secret so staggered slot 1/2 dials get HTTP 401.
			expectedToken = "tok-v2"
			mu.Unlock()
			slot0UpOnce.Do(func() { close(slot0Up) })
		} else {
			v2UpOnce.Do(func() { close(v2Up) })
		}
		defer func() {
			_ = sess.Close()
			_ = wsc.Close()
		}()
		for {
			if _, err := sess.AcceptStream(); err != nil {
				return
			}
		}
	}))
	defer srv.Close()

	wsEndpoint := "ws" + strings.TrimPrefix(srv.URL, "http") + "/_modex_tunnel"
	makeNode := func(tok string) NodeConfig {
		return NodeConfig{
			ID:        "hk1-direct",
			Region:    "ap",
			Priority:  5,
			Endpoint:  wsEndpoint,
			HealthURL: srv.URL + "/healthz",
			URL:       "https://r-test1234.hk1.modex.page",
			Token:     tok,
		}
	}

	ln := NewStreamListener()
	defer ln.Close()

	var refreshCalls atomic.Int32
	p, err := NewPoolProvider(PoolConfig{
		Nodes:               []NodeConfig{makeNode("tok-v1")},
		Listener:            ln,
		ConnsPerNode:        3,
		AuthRefreshCooldown: 30 * time.Second,
		ProbeClient:         &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) { return httpOKResponse(r), nil })},
		RefreshFunc: func(rctx context.Context) ([]NodeConfig, error) {
			refreshCalls.Add(1)
			refreshStart1.Do(func() { close(refreshStarted) })
			// Simulate realistic dispatcher RTT (~1.5s or until canceled by epochCancel).
			timer := time.NewTimer(900 * time.Millisecond)
			defer timer.Stop()
			select {
			case <-rctx.Done():
				refreshCanceled.Add(1)
				return nil, rctx.Err()
			case <-timer.C:
				return []NodeConfig{makeNode("tok-v2")}, nil
			}
		},
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := p.Start(ctx); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	select {
	case <-slot0Up:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for slot 0 to connect")
	}

	// Wait until staggered slot 1 receives 401 and begins in-flight RefreshFunc.
	select {
	case <-refreshStarted:
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for 401 RefreshFunc to start")
	}

	// Drop slot 0 while RefreshFunc is in flight; remaining slots quickly hit 401 and
	// trip allDownFailures>=3 -> epochCancel(), which must NOT abort the in-flight refresh
	// or poison authRefreshCooldown.
	mu.Lock()
	c0 := slot0Conn
	mu.Unlock()
	if c0 != nil {
		_ = c0.Close()
	}

	select {
	case <-v2Up:
	case <-time.After(3 * time.Second):
		t.Fatalf("pool failed to recover with tok-v2 after 401 (refreshCalls=%d, refreshCanceled=%d, activeToken=%s)",
			refreshCalls.Load(), refreshCanceled.Load(), p.ActiveNode().Token)
	}
}

func TestRunNodeEpoch_CancelingBeforeSlot0StartClosesInitialSession(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	connClosed := make(chan struct{})
	var closeOnce sync.Once

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "3")
		ws, err := upgrader.Upgrade(w, r, hdr)
		if err != nil {
			return
		}
		defer func() {
			_ = ws.Close()
			closeOnce.Do(func() { close(connClosed) })
		}()
		for {
			if _, _, err := ws.ReadMessage(); err != nil {
				return
			}
		}
	}))
	defer srv.Close()

	node := NodeConfig{
		ID:        "hk1-direct",
		Region:    "ap",
		Priority:  5,
		Endpoint:  "ws" + strings.TrimPrefix(srv.URL, "http") + "/_modex_tunnel",
		HealthURL: srv.URL + "/healthz",
		URL:       "https://r-test1234.hk1.modex.page",
		Token:     "tok-v1",
	}

	ln := NewStreamListener()
	defer ln.Close()

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	p, err := NewPoolProvider(PoolConfig{
		Nodes:        []NodeConfig{node},
		Listener:     ln,
		ConnsPerNode: 3,
		Logger: slog.New(interceptLogHandler{
			onMsg: func(msg string) {
				if msg == "[ModexRelay] E2EE relay pool ready" {
					// Fires synchronously after slot-0 dialSlot succeeds and before runSlot(0) starts.
					cancel()
				}
			},
		}),
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	_, _ = p.runNodeEpoch(ctx, node)

	select {
	case <-connClosed:
	case <-time.After(1 * time.Second):
		t.Fatal("slot-0 WebSocket/yamux session leaked after epochCtx canceled before runSlot(0) entered serveSession")
	}
}

func TestPoolStartStop_AbortDuringProbeAndRestartAfterCanceledStart(t *testing.T) {
	t.Run("stop during initial probe suppresses OnEndpointChanged and returns promptly", func(t *testing.T) {
		ln := NewStreamListener()
		defer ln.Close()

		probingB := make(chan struct{})
		stopIssued := make(chan struct{})
		var endpointChanges atomic.Int32

		nodeA := NodeConfig{
			ID:        "node-a",
			Region:    "ap",
			Priority:  5,
			Endpoint:  "ws://127.0.0.1:1/_modex_tunnel",
			HealthURL: "http://node-a.invalid/healthz",
			URL:       "https://r-test.a.modex.page",
			Token:     "tok-a",
		}
		nodeB := NodeConfig{
			ID:        "node-b",
			Region:    "ap",
			Priority:  10,
			Endpoint:  "ws://127.0.0.1:2/_modex_tunnel",
			HealthURL: "http://node-b.invalid/healthz",
			URL:       "https://r-test.b.modex.page",
			Token:     "tok-b",
		}

		p, err := NewPoolProvider(PoolConfig{
			Nodes:    []NodeConfig{nodeA, nodeB},
			Listener: ln,
			OnEndpointChanged: func(NodeConfig) {
				endpointChanges.Add(1)
			},
			ProbeClient: &http.Client{
				Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
					if strings.Contains(r.URL.Host, "node-b") {
						select {
						case <-probingB:
						default:
							close(probingB)
						}
						<-stopIssued
						time.Sleep(15 * time.Millisecond)
						return httpOKResponse(r), nil
					}
					return &http.Response{
						StatusCode: http.StatusServiceUnavailable,
						Body:       io.NopCloser(strings.NewReader("down")),
						Header:     make(http.Header),
						Request:    r,
					}, nil
				}),
			},
		})
		if err != nil {
			t.Fatalf("NewPoolProvider: %v", err)
		}

		startDone := make(chan error, 1)
		go func() {
			startDone <- p.Start(context.Background())
		}()

		<-probingB
		stopDone := make(chan struct{})
		go func() {
			p.Stop()
			close(stopDone)
		}()
		close(stopIssued)

		select {
		case <-stopDone:
		case <-time.After(1 * time.Second):
			t.Fatal("Stop blocked waiting for supervise that never started or timed out")
		}
		<-startDone

		if got := endpointChanges.Load(); got != 0 {
			t.Fatalf("OnEndpointChanged fired %d times after Stop during initial probe, want 0", got)
		}
	})

	t.Run("start with already-canceled context does not permanently wedge running state", func(t *testing.T) {
		upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
		connected := make(chan struct{})
		var connOnce sync.Once
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			ws, err := upgrader.Upgrade(w, r, nil)
			if err != nil {
				return
			}
			wsc := newWSNetConnWithOptions(ws, wsConnOptions{})
			sess, err := yamux.Server(wsc, defaultYamuxConfig())
			if err != nil {
				_ = wsc.Close()
				return
			}
			connOnce.Do(func() { close(connected) })
			defer func() {
				_ = sess.Close()
				_ = wsc.Close()
			}()
			for {
				if _, err := sess.AcceptStream(); err != nil {
					return
				}
			}
		}))
		defer srv.Close()

		node := NodeConfig{
			ID:        "hk1-direct",
			Region:    "ap",
			Priority:  5,
			Endpoint:  "ws" + strings.TrimPrefix(srv.URL, "http") + "/_modex_tunnel",
			HealthURL: srv.URL + "/healthz",
			URL:       "https://r-test.hk1.modex.page",
			Token:     "tok-v1",
		}
		ln := NewStreamListener()
		defer ln.Close()

		p, err := NewPoolProvider(PoolConfig{
			Nodes:       []NodeConfig{node},
			Listener:    ln,
			ProbeClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) { return httpOKResponse(r), nil })},
		})
		if err != nil {
			t.Fatalf("NewPoolProvider: %v", err)
		}

		canceledCtx, cancel := context.WithCancel(context.Background())
		cancel()
		_ = p.Start(canceledCtx)

		liveCtx, liveCancel := context.WithCancel(context.Background())
		defer liveCancel()
		if err := p.Start(liveCtx); err != nil {
			t.Fatalf("second Start with live context failed: %v", err)
		}
		defer p.Stop()

		select {
		case <-connected:
		case <-time.After(2 * time.Second):
			t.Fatal("pool stayed permanently wedged in running=true after canceled Start")
		}
	})
}

func TestRunNodeEpoch_SkipsStaleNodeAfterConcurrentActiveSwitch(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}
	var dialCountA atomic.Int32
	srvA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		dialCountA.Add(1)
		ws, err := upgrader.Upgrade(w, r, nil)
		if err != nil {
			return
		}
		defer ws.Close()
		for {
			if _, _, err := ws.ReadMessage(); err != nil {
				return
			}
		}
	}))
	defer srvA.Close()

	nodeA := NodeConfig{
		ID:        "node-a",
		Region:    "ap",
		Priority:  5,
		Endpoint:  "ws" + strings.TrimPrefix(srvA.URL, "http") + "/_modex_tunnel",
		HealthURL: srvA.URL + "/healthz",
		URL:       "https://r-test.a.modex.page",
		Token:     "tok-a",
	}
	nodeB := NodeConfig{
		ID:        "node-b",
		Region:    "us",
		Priority:  10,
		Endpoint:  "ws://127.0.0.1:2/_modex_tunnel",
		HealthURL: "http://127.0.0.1:2/healthz",
		URL:       "https://r-test.b.modex.page",
		Token:     "tok-b",
	}

	ln := NewStreamListener()
	defer ln.Close()

	p, err := NewPoolProvider(PoolConfig{
		Nodes:    []NodeConfig{nodeA, nodeB},
		Listener: ln,
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	// Simulate supervise having read nodeA, then reprobe/refresh switching activeNode to nodeB
	// and calling closeAllSessions() before runNodeEpoch installs epochCancel.
	p.setActiveNode(nodeB, 10*time.Millisecond)
	p.closeAllSessions()

	ctx, cancel := context.WithTimeout(context.Background(), 400*time.Millisecond)
	defer cancel()
	outage, err := p.runNodeEpoch(ctx, nodeA)

	if dialCountA.Load() != 0 {
		t.Fatalf("runNodeEpoch dialed stale node-a %d times while activeNode is %s (split-brain)", dialCountA.Load(), p.ActiveNode().ID)
	}
	if outage || err != nil {
		t.Fatalf("stale runNodeEpoch returned outage=%v err=%v, want (false, nil)", outage, err)
	}
}
