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
		releaseRefresh  = make(chan struct{})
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
			select {
			case <-rctx.Done():
				refreshCanceled.Add(1)
				return nil, rctx.Err()
			case <-releaseRefresh:
				return []NodeConfig{makeNode("tok-v2")}, nil
			}
		},
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	var releaseRefreshOnce sync.Once
	defer releaseRefreshOnce.Do(func() { close(releaseRefresh) })

	parentCtx, parentCancel := context.WithCancel(context.Background())
	defer parentCancel()

	epochDone := make(chan struct{})
	go func() {
		defer close(epochDone)
		_, _ = p.runNodeEpoch(parentCtx, makeNode("tok-v1"))
	}()

	select {
	case <-slot0Up:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for slot 0 to connect")
	}

	// Wait until staggered slot 1 receives 401 and blocks inside RefreshFunc.
	select {
	case <-refreshStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for 401 RefreshFunc to start")
	}

	// Drop slot 0 while RefreshFunc is paused; remaining slots hit 401 and trip
	// allDownFailures>=3 -> epochCancel(), exiting runNodeEpoch deterministically
	// BEFORE RefreshFunc is released.
	mu.Lock()
	c0 := slot0Conn
	mu.Unlock()
	if c0 != nil {
		_ = c0.Close()
	}

	select {
	case <-epochDone:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for old epoch to cancel and exit")
	}

	if got := refreshCanceled.Load(); got != 0 {
		t.Fatalf("in-flight 401 RefreshFunc was canceled %d times when old epoch exited", got)
	}

	// Release the paused RefreshFunc only after the old epoch has exited.
	releaseRefreshOnce.Do(func() { close(releaseRefresh) })

	// refreshOnAuthRejected holds authRefreshMu until applyRefreshedNodes finishes.
	p.authRefreshMu.Lock()
	p.authRefreshMu.Unlock()

	if got := refreshCalls.Load(); got != 1 {
		t.Fatalf("refreshCalls = %d, want 1", got)
	}
	if got := refreshCanceled.Load(); got != 0 {
		t.Fatalf("refreshCanceled = %d, want 0", got)
	}
	if got := p.ActiveNode().Token; got != "tok-v2" {
		t.Fatalf("active token = %q, want tok-v2", got)
	}

	// Verify the rotated token connects cleanly in the next epoch.
	nextCtx, nextCancel := context.WithCancel(parentCtx)
	nextDone := make(chan struct{})
	go func() {
		defer close(nextDone)
		_, _ = p.runNodeEpoch(nextCtx, p.ActiveNode())
	}()
	select {
	case <-v2Up:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for next epoch to connect with tok-v2")
	}
	nextCancel()
	select {
	case <-nextDone:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for v2 epoch to stop")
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
	// before runNodeEpoch installs epochCancel.
	if !p.switchAfterProbe(context.Background(), p.nodeSnapshot(), nodeB, 10*time.Millisecond, nil) {
		t.Fatal("failed to switch to node-b")
	}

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

func TestRefreshOnAuthRejected_StaleResponseDoesNotOverrideUpdatedNodes(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}

	var (
		muA            sync.Mutex
		rejectA        bool
		slot0UpA       = make(chan struct{})
		slot0UpAOnce   sync.Once
		slot0ClosedA   = make(chan struct{})
		slot0Closed1   sync.Once
		bConnected     = make(chan struct{})
		bConnectedOnce sync.Once
		bClosed        atomic.Int32
		refreshStarted = make(chan struct{})
		refreshStart1  sync.Once
		releaseRefresh = make(chan struct{})
	)

	srvA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		muA.Lock()
		reject := rejectA
		if !reject {
			rejectA = true
		}
		muA.Unlock()
		if reject {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "2")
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
		slot0UpAOnce.Do(func() { close(slot0UpA) })
		defer func() {
			_ = sess.Close()
			_ = wsc.Close()
			slot0Closed1.Do(func() { close(slot0ClosedA) })
		}()
		for {
			if _, err := sess.AcceptStream(); err != nil {
				return
			}
		}
	}))
	defer srvA.Close()

	srvB := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "2")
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
		bConnectedOnce.Do(func() { close(bConnected) })
		defer func() {
			bClosed.Add(1)
			_ = sess.Close()
			_ = wsc.Close()
		}()
		for {
			if _, err := sess.AcceptStream(); err != nil {
				return
			}
		}
	}))
	defer srvB.Close()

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
		Priority:  5,
		Endpoint:  "ws" + strings.TrimPrefix(srvB.URL, "http") + "/_modex_tunnel",
		HealthURL: srvB.URL + "/healthz",
		URL:       "https://r-test.b.modex.page",
		Token:     "tok-b",
	}

	ln := NewStreamListener()
	defer ln.Close()

	p, err := NewPoolProvider(PoolConfig{
		Nodes:               []NodeConfig{nodeA},
		Listener:            ln,
		ConnsPerNode:        2,
		AuthRefreshCooldown: 30 * time.Second,
		ProbeClient:         &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) { return httpOKResponse(r), nil })},
		RefreshFunc: func(rctx context.Context) ([]NodeConfig, error) {
			refreshStart1.Do(func() { close(refreshStarted) })
			select {
			case <-rctx.Done():
				return nil, rctx.Err()
			case <-releaseRefresh:
				return []NodeConfig{nodeA}, nil
			}
		},
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	var releaseRefreshOnce sync.Once
	defer releaseRefreshOnce.Do(func() { close(releaseRefresh) })

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	if err := p.Start(ctx); err != nil {
		t.Fatalf("Start: %v", err)
	}
	defer p.Stop()

	select {
	case <-slot0UpA:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for node-a slot 0")
	}
	select {
	case <-refreshStarted:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for 401 RefreshFunc on node-a")
	}

	// Simulate periodic refresh replacing nodes with only node-b while node-a's 401 refresh is in flight.
	if changed, _ := p.applyRefreshedNodes(ctx, p.nodeSnapshot(), []NodeConfig{nodeB}, true); !changed {
		t.Fatal("applyRefreshedNodes([nodeB]) returned false")
	}

	select {
	case <-slot0ClosedA:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for node-a epoch to exit")
	}
	select {
	case <-bConnected:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for node-b to connect")
	}

	// Release stale 401 refresh response containing only node-a.
	releaseRefreshOnce.Do(func() { close(releaseRefresh) })
	p.authRefreshMu.Lock()
	staleAuthRefreshRecorded := !p.lastAuthRefresh.IsZero()
	p.authRefreshMu.Unlock()

	if got := p.ActiveNode().ID; got != nodeB.ID {
		t.Fatalf("active node reverted to %q after stale 401 refresh, want %q", got, nodeB.ID)
	}
	if got := p.PublicURL(); got != nodeB.URL {
		t.Fatalf("PublicURL() = %q, want %q", got, nodeB.URL)
	}
	if staleAuthRefreshRecorded {
		t.Fatal("stale 401 refresh wrote lastAuthRefresh, poisoning cooldown for updated node")
	}
	if got := bClosed.Load(); got != 0 {
		t.Fatalf("node-b sessions were closed %d times by stale 401 refresh", got)
	}
}

func TestRestart_StaleEpochExitDoesNotClearNewEpochCancel(t *testing.T) {
	upgrader := websocket.Upgrader{CheckOrigin: func(*http.Request) bool { return true }}

	var (
		aDials            atomic.Int32
		firstDialBlocked  = make(chan struct{})
		releaseFirstDial  = make(chan struct{})
		releaseFirstOnce  sync.Once
		aConnsUp          atomic.Int32
		twoAConnsUp       = make(chan struct{})
		twoAConnsUpOnce   sync.Once
		migrated          atomic.Bool
		postMigrateTarget = make(chan string, 8)
		bConnected        = make(chan struct{})
		bConnectedOnce    sync.Once
	)

	srvA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if migrated.Load() {
			select {
			case postMigrateTarget <- "node-a":
			default:
			}
		}
		if aDials.Add(1) == 1 {
			// Send a non-101 status header and flush, then stall the error body read in dialSlot
			// so Stop() times out waiting for the old epoch before we restart on the same node.
			w.WriteHeader(http.StatusServiceUnavailable)
			if fl, ok := w.(http.Flusher); ok {
				fl.Flush()
			}
			close(firstDialBlocked)
			<-releaseFirstDial
			return
		}
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "2")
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
		if aConnsUp.Add(1) >= 2 {
			twoAConnsUpOnce.Do(func() { close(twoAConnsUp) })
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
	defer srvA.Close()

	srvB := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if migrated.Load() {
			select {
			case postMigrateTarget <- "node-b":
			default:
			}
		}
		hdr := http.Header{}
		hdr.Set(HeaderPoolMaxConns, "2")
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
		bConnectedOnce.Do(func() { close(bConnected) })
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
	defer srvB.Close()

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
		Priority:  5,
		Endpoint:  "ws" + strings.TrimPrefix(srvB.URL, "http") + "/_modex_tunnel",
		HealthURL: srvB.URL + "/healthz",
		URL:       "https://r-test.b.modex.page",
		Token:     "tok-b",
	}

	ln := NewStreamListener()
	defer ln.Close()

	p, err := NewPoolProvider(PoolConfig{
		Nodes:        []NodeConfig{nodeA},
		Listener:     ln,
		ConnsPerNode: 2,
		ProbeClient:  &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) { return httpOKResponse(r), nil })},
	})
	if err != nil {
		t.Fatalf("NewPoolProvider: %v", err)
	}

	defer releaseFirstOnce.Do(func() { close(releaseFirstDial) })
	ctx1, cancel1 := context.WithCancel(context.Background())
	defer cancel1()
	if err := p.Start(ctx1); err != nil {
		t.Fatalf("first Start: %v", err)
	}

	p.mu.RLock()
	oldDone := p.done
	p.mu.RUnlock()

	select {
	case <-firstDialBlocked:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for first handshake to block")
	}

	// Stop times out waiting for the blocked old epoch, then we restart on the same node-a.
	p.Stop()

	ctx2, cancel2 := context.WithCancel(context.Background())
	defer cancel2()
	if err := p.Start(ctx2); err != nil {
		t.Fatalf("second Start: %v", err)
	}
	defer p.Stop()

	select {
	case <-twoAConnsUp:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for two restarted connections on node-a")
	}

	// Now let the stale first handshake fail and wait until the old supervise/epoch defer finishes.
	releaseFirstOnce.Do(func() { close(releaseFirstDial) })
	select {
	case <-oldDone:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for stale first epoch to exit")
	}

	// Migrate to node-b; closeAllSessions must still cancel the new epoch so slots do not redial node-a.
	migrated.Store(true)
	if changed, _ := p.applyRefreshedNodes(ctx2, p.nodeSnapshot(), []NodeConfig{nodeB}, true); !changed {
		t.Fatal("applyRefreshedNodes([nodeB]) returned false")
	}

	select {
	case target := <-postMigrateTarget:
		if target != "node-b" {
			t.Fatalf("first post-migration dial targeted %q while PublicURL()=%q, want node-b", target, p.PublicURL())
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for first post-migration dial")
	}

	select {
	case <-bConnected:
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for node-b to connect after migration")
	}
}

func refreshTestNode(id string) NodeConfig {
	return NodeConfig{
		ID: id, Token: "test-" + id, URL: "https://" + id + ".test",
		Endpoint: "wss://" + id + ".test", HealthURL: "https://" + id + ".test/healthz",
	}
}

func TestPeriodicRefreshCannotRollBackAuthRefresh(t *testing.T) {
	a, b := refreshTestNode("a"), refreshTestNode("b")
	ln := NewStreamListener()
	defer ln.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	started, release, done := make(chan struct{}), make(chan struct{}), make(chan struct{})
	var calls, changes atomic.Int32
	p, err := NewPoolProvider(PoolConfig{
		Listener: ln, Nodes: []NodeConfig{a},
		ProbeClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			return httpOKResponse(r), nil
		})},
		RefreshFunc: func(ctx context.Context) ([]NodeConfig, error) {
			if calls.Add(1) == 1 {
				close(started)
				select {
				case <-release:
					return []NodeConfig{a}, nil
				case <-ctx.Done():
					return nil, ctx.Err()
				}
			}
			return []NodeConfig{b}, nil
		},
		OnEndpointChanged: func(NodeConfig) { changes.Add(1) },
	})
	if err != nil {
		t.Fatal(err)
	}
	go func() {
		defer close(done)
		p.refreshPool(ctx)
	}()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("periodic refresh did not start")
	}
	if !p.refreshOnAuthRejected(ctx, a) {
		t.Fatal("401 refresh did not change the active node")
	}
	close(release)
	select {
	case <-done:
	case <-ctx.Done():
		t.Fatal("periodic refresh did not finish")
	}
	snap := p.nodeSnapshot()
	if snap.active != b || len(snap.nodes) != 1 || snap.nodes[0] != b || changes.Load() != 1 {
		t.Fatalf("stale refresh replaced node B: active=%s changes=%d", snap.active.ID, changes.Load())
	}
}

func TestCanceledReplacementProbePreservesPoolAndAllowsAuthRetry(t *testing.T) {
	a, b := refreshTestNode("a"), refreshTestNode("b")
	ln := NewStreamListener()
	defer ln.Close()
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	var calls, changes int
	p, err := NewPoolProvider(PoolConfig{
		Listener: ln, Nodes: []NodeConfig{a},
		RefreshFunc: func(context.Context) ([]NodeConfig, error) {
			calls++
			return []NodeConfig{b}, nil
		},
		ProbeClient: &http.Client{Transport: roundTripFunc(func(r *http.Request) (*http.Response, error) {
			if calls == 1 {
				cancel()
				return nil, context.Canceled
			}
			return httpOKResponse(r), nil
		})},
		OnEndpointChanged: func(NodeConfig) { changes++ },
	})
	if err != nil {
		t.Fatal(err)
	}
	before := p.nodeSnapshot()
	if p.refreshOnAuthRejected(ctx, a) {
		t.Fatal("canceled refresh reported a change")
	}
	snap := p.nodeSnapshot()
	if snap.version != before.version || len(snap.nodes) != 1 || snap.nodes[0] != a || snap.active != a || changes != 0 {
		t.Fatal("canceled probe published a partial update")
	}
	if !p.refreshOnAuthRejected(context.Background(), a) || calls != 2 || changes != 1 || p.ActiveNode() != b {
		t.Fatal("the canceled probe blocked an immediate retry")
	}
}

func TestProbeCannotRestoreNodeAfterNewerRefresh(t *testing.T) {
	a, b := refreshTestNode("a"), refreshTestNode("b")
	ln := NewStreamListener()
	defer ln.Close()
	p, err := NewPoolProvider(PoolConfig{Listener: ln, Nodes: []NodeConfig{a, b}})
	if err != nil {
		t.Fatal(err)
	}
	ctx := context.Background()
	before := p.nodeSnapshot()
	// The dispatcher removes B while an idle probe or failover is selecting B.
	changed, committed := p.applyRefreshedNodes(ctx, before, []NodeConfig{a}, false)
	if changed || !committed {
		t.Fatal("removing an inactive node must commit without changing the endpoint")
	}
	if p.switchAfterProbe(ctx, before, b, time.Millisecond, nil) || p.ActiveNode() != a {
		t.Fatal("stale probe restored a removed node")
	}
}
