package relay

import (
	"net"
	"net/http"
	"testing"
	"time"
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
