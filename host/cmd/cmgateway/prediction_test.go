package main

import (
	"bufio"
	"encoding/json"
	"io"
	"net"
	"strings"
	"testing"
	"time"
)

func TestGatewayPredictionReader(t *testing.T) {
	const text = "再看看 👩🏽‍💻  e\u0301，é。\n第二行"
	valid, _ := json.Marshal(composerPrediction{"thread", "turn", text})
	for name, tc := range map[string]struct {
		line   string
		want   string
		record bool
	}{
		"exact":         {string(valid) + "\n", text, true},
		"oversized":     {strings.Replace(string(valid), "再看看", strings.Repeat("x", 8193), 1) + "\n", "", false},
		"no newline":    {string(valid), "", false},
		"invalid UTF-8": {strings.Replace(string(valid), "再看看", "\xff", 1) + "\n", "", false},
		"wrong thread":  {strings.Replace(string(valid), "\"thread\"", "\"other\"", 1) + "\n", "", false},
		"redacted":      {strings.Replace(string(valid), "再看看", "secret=abcdefghijk", 1) + "\n", "", true},
	} {
		t.Run(name, func(t *testing.T) {
			server, conn := net.Pipe()
			defer server.Close()
			defer conn.Close()
			server.SetDeadline(time.Now().Add(2 * time.Second))
			out := make(chan composerPrediction, 1)
			go func() {
				defer close(out)
				if subscribePredictions(conn, "thread") == nil {
					readPredictions(conn, "thread", func(p composerPrediction) { out <- p })
				}
			}()
			line, err := bufio.NewReader(server).ReadString('\n')
			if err != nil || line != "{\"threadId\":\"thread\"}\n" {
				t.Fatal("wrong subscription")
			}
			if _, err := io.WriteString(server, tc.line); err != nil {
				t.Fatal(err)
			}
			server.Close()
			p, ok := <-out
			if ok != tc.record || p.Suggestion != tc.want {
				t.Fatal("unexpected frame handling")
			}
			if _, ok := <-out; ok {
				t.Fatal("failed to stop on EOF")
			}
		})
	}
}

func TestGatewayPredictionTurnGate(t *testing.T) {
	g := predictionGate{current: "a"}
	first := turn{ID: "a", Status: "completed"}
	g.advance(first)
	g.sent(first)
	a := composerPrediction{"thread", "a", "test"}
	b := composerPrediction{"thread", "b", "test"}
	if !g.offer(a) || g.next() == nil || g.offer(b) {
		t.Fatal("snapshot not bound to completed turn")
	}
	second := turn{ID: "b", Status: "inProgress"}
	g.advance(second)
	if g.offer(a) {
		t.Fatal("suggestion for stale turn while phone was slow")
	}
	g.sent(second)
	if g.offer(b) {
		t.Fatal("suggestion for a running turn")
	}
	g.advance(first)
	g.sent(first)
	if g.offer(a) {
		t.Fatal("stale completion reopened first turn")
	}
	second.Status = "failed"
	g.advance(second)
	g.sent(second)
	if g.offer(b) {
		t.Fatal("suggestion for failed turn")
	}
}

func TestGatewayPredictionBeforeTurnDelivery(t *testing.T) {
	for _, mode := range []string{"complete", "withdraw", "disconnect", "new turn"} {
		t.Run(mode, func(t *testing.T) {
			g := predictionGate{}
			started := turn{ID: "a", Status: "inProgress"}
			finished := turn{ID: "a", Status: "completed"}
			p := composerPrediction{"thread", "a", "test"}
			g.advance(started)
			g.advance(finished)
			if !g.offer(p) || g.next() != nil {
				t.Fatal("must hold prediction until the phone receives its turn")
			}
			g.sent(started)
			if g.next() != nil {
				t.Fatal("writer sent only the start event")
			}
			switch mode {
			case "withdraw":
				g.offer(composerPrediction{"thread", "a", ""})
			case "disconnect":
				g.disconnect("thread")
			case "new turn":
				g.advance(turn{ID: "b", Status: "inProgress"})
			}
			g.sent(finished)
			got := g.next()
			if mode == "complete" {
				if got == nil || got["turnId"] != "a" || got["suggestion"] != p.Suggestion {
					t.Fatal("lost prediction during turn delivery")
				}
			} else if got != nil {
				t.Fatal("released a stale prediction")
			}
			if g.next() != nil || g.pending.Suggestion != "" {
				t.Fatal("retained a handled prediction")
			}
		})
	}
}
