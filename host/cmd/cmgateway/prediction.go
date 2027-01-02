package main

import (
	"bufio"
	"encoding/json"
	"net"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

// Predictions stay on the authorized live stream. They never enter history,
// replay buffers or the persisted items revision.
type composerPrediction struct {
	ThreadID   string `json:"threadId"`
	TurnID     string `json:"turnId"`
	Suggestion string `json:"suggestion"`
}

func (p composerPrediction) event() wire {
	return wire{"kind": "composerPrediction", "threadId": p.ThreadID, "turnId": p.TurnID, "suggestion": p.Suggestion}
}

// Only an unchanged fast sync omits the latest turn. Never trust a mobile
// anchor as proof that the desktop completed that turn.
func (c *rpc) predictionHead(tid, revision string) turn {
	var page struct {
		Data          []rawTurn
		ItemsRevision string
	}
	if c.call("thread/turns/list", wire{
		"threadId": tid, "limit": 1, "itemsView": "notLoaded", "sortDirection": "desc",
	}, &page) != nil || len(page.Data) != 1 || (page.ItemsRevision != "" && page.ItemsRevision != revision) {
		return turn{}
	}
	return turn{ID: page.Data[0].ID, Status: page.Data[0].Status}
}

// The App Server and suggestion feeds are independent. Invalidate on the
// upstream reader before its turn event can queue behind a slow phone.
type predictionGate struct {
	mu                 sync.Mutex
	current, ready     string // latest server turn, and eligible completion
	delivered, visible string // last completion and suggestion sent to the phone
	pending            composerPrediction
}

func (g *predictionGate) advance(t turn) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if t.Status == "inProgress" {
		g.current = t.ID
	}
	g.ready = ""
	if t.ID == g.current && t.Status == "completed" && t.ErrorKind == "" {
		g.ready = t.ID
	}
	if g.pending.TurnID != g.ready {
		g.pending = composerPrediction{}
	}
}

func (g *predictionGate) sent(t turn) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.delivered = ""
	if t.Status == "completed" {
		g.delivered = t.ID
	}
	if g.delivered != g.visible {
		g.visible = ""
	}
}

// Hold exactly one offer while the writer catches up to a completed turn.
// A withdrawal replaces the offer even if the phone is still blocked.
func (g *predictionGate) offer(p composerPrediction) bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if p.TurnID == "" || p.TurnID != g.ready {
		return false
	}
	g.pending = p
	return true
}

func (g *predictionGate) disconnect(tid string) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.pending = composerPrediction{ThreadID: tid, TurnID: g.visible}
}

func (g *predictionGate) next() wire {
	g.mu.Lock()
	defer g.mu.Unlock()
	p := g.pending
	if p.TurnID == "" || p.TurnID != g.ready || p.TurnID != g.delivered {
		return nil
	}
	g.pending = composerPrediction{}
	if p.Suggestion == "" {
		if p.TurnID != g.visible {
			return nil
		}
		g.visible = ""
	} else {
		g.visible = p.TurnID
	}
	return p.event()
}

// Subscribe immediately. The adapter has a short handshake deadline and the
// initial history or mobile snapshot write can take considerably longer.
func subscribePredictions(conn net.Conn, tid string) error {
	conn.SetWriteDeadline(time.Now().Add(time.Second))
	return json.NewEncoder(conn).Encode(wire{"threadId": tid})
}

// Wakeups carry no text. The reader keeps draining the adapter even if the
// phone is slow so a revoked suggestion cannot wait behind an earlier one.
func (g *predictionGate) watch(conn net.Conn, tid string) <-chan struct{} {
	wake := make(chan struct{}, 1)
	go func() {
		defer conn.Close()
		defer close(wake)
		defer g.disconnect(tid)
		readPredictions(conn, tid, func(p composerPrediction) {
			if g.offer(p) {
				select {
				case wake <- struct{}{}:
				default:
				}
			}
		})
	}()
	return wake
}

// Read exactly one bounded JSON record per line. Drop the whole feed on
// malformed input. If normal redaction would alter the text, withhold it.
func readPredictions(conn net.Conn, tid string, offer func(composerPrediction)) {
	r := bufio.NewReaderSize(conn, 64<<10)
	for {
		line, err := r.ReadSlice('\n')
		var p composerPrediction
		if err != nil || !utf8.Valid(line) || json.Unmarshal(line, &p) != nil ||
			p.ThreadID != tid || !validEntityID(p.TurnID) || len(p.Suggestion) > 8192 ||
			strings.ContainsRune(p.Suggestion, utf8.RuneError) {
			return
		}
		if s := p.Suggestion; s != "" && (strings.TrimSpace(s) == "" || redactSecrets(s) != s || redactHomePrefix(s) != s) {
			p.Suggestion = ""
		}
		offer(p)
	}
}
