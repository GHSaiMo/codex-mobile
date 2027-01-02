//go:build darwin

package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"testing/synctest"
	"time"
)

const fixtureThread = "01234567-89ab-4cde-9000-000000000001"
const fixtureTurn = "01234567-89ab-4cde-9000-000000000002"
const fixtureOther = "01234567-89ab-4cde-9000-000000000003"
const checkRequest = `{"method":"thread/sample","id":"thread/sample:test","params":{"threadId":"` + fixtureThread + `","expectedTurnId":"` + fixtureTurn + `","threadSource":"composer_predictions","turnTrigger":"composer_predictions","responsesapiClientMetadata":{"prediction_source_thread_id":"` + fixtureThread + `","prediction_source_turn_id":"` + fixtureTurn + `"}}}`
const checkReply = `{"id":"thread/sample:test","result":{"sourceTurnId":"` + fixtureTurn + `","text":"{\"suggestion\":\"\\ufeff  试试 👩🏽‍💻  e\\u0301，é。\\n\"}"}}`
const checkDisplay = "试试 👩🏽‍💻  e\u0301，é。"

func predictionFixture(t *testing.T) (string, string) {
	t.Helper()
	dir, err := os.MkdirTemp("/private/tmp", "mx-probe-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(dir) })
	t.Setenv("HOME", dir)
	day := filepath.Join(dir, "Library/Logs/com.openai.codex", time.Now().UTC().Format("2006/01/02"))
	if err := os.MkdirAll(day, 0700); err != nil {
		t.Fatal(err)
	}
	return dir, filepath.Join(day, "codex-desktop-"+fixtureOther+"-4231-t0-i0-local-0.log")
}

func writeDecision(t *testing.T, log string, deny bool) {
	t.Helper()
	f, err := os.OpenFile(log, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	value := "false"
	if deny {
		value = "true"
	}
	if _, err = f.WriteString(time.Now().UTC().Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + fixtureThread + " sourceTurnId=" + fixtureTurn + " suppressed=" + value + "\n"); err != nil {
		t.Fatal(err)
	}
}

func TestPredictionPrivateStream(t *testing.T) {
	dir, log := predictionFixture(t)
	request, response, stop := observePredictions(t.Context(), dir, 4231)
	t.Cleanup(stop)
	addr := filepath.Join(dir, "pred.sock")
	if st, err := os.Lstat(addr); err != nil || st.Mode().Perm() != 0600 || st.Mode().Type() != os.ModeSocket {
		t.Fatal("missing private listener")
	}
	subscribe := func(thread string) net.Conn {
		c, err := net.DialTimeout("unix", addr, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		if err := json.NewEncoder(c).Encode(map[string]string{"threadId": thread}); err != nil {
			t.Fatal(err)
		}
		return c
	}
	read := func(c net.Conn, want string) {
		t.Helper()
		c.SetReadDeadline(time.Now().Add(3 * time.Second))
		var event prediction
		if err := json.NewDecoder(c).Decode(&event); err != nil || event != (prediction{fixtureThread, fixtureTurn, want}) {
			t.Fatal("unexpected prediction or revocation", err)
		}
	}
	silence := func(c net.Conn) {
		t.Helper()
		c.SetReadDeadline(time.Now().Add(100 * time.Millisecond))
		var buf [1]byte
		if n, err := c.Read(buf[:]); n != 0 || !os.IsTimeout(err) {
			t.Fatal("unverified text or disconnected client")
		}
	}
	a, b := subscribe(fixtureThread), subscribe(fixtureOther)
	raw := []byte(checkRequest)
	request(raw)
	response([]byte(`{"id":"thread/sample:test","method":"item/commandExecution/requestApproval"}`))
	response([]byte(`{"method":"thread/sample/textDelta","params":{"delta":"partial"}}`))
	response([]byte(strings.Replace(checkReply, "test", "other", 1)))
	reply := []byte(checkReply)
	response(reply)
	if !bytes.Equal(raw, []byte(checkRequest)) || !bytes.Equal(reply, []byte(checkReply)) {
		t.Fatal("modified desktop frames")
	}
	silence(a)
	writeDecision(t, log, false)
	read(a, checkDisplay)
	silence(b)
	// Reading a long history in another desktop tab must not retract this
	// turn. Every fresh phone subscription gets the same authorized bytes.
	response([]byte(`{"id":"thread/read:other","result":{"history":"` + strings.Repeat("x", maxObservedFrame) + `"}}`))
	for range 4 {
		c := subscribe(fixtureThread)
		read(c, checkDisplay)
		c.Close()
	}
	late := subscribe(fixtureThread)
	read(late, checkDisplay)
	writeDecision(t, log, true)
	read(a, "")
	read(late, "")
	silence(b)
}

func TestPredictionLifetime(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := &predictions{ctx: t.Context(), current: make(map[string]*sample), changed: make(chan struct{})}
		p.request([]byte(checkRequest))
		p.mu.Lock()
		verified := p.current[fixtureThread]
		verified.Text, verified.published = checkDisplay, true
		p.mu.Unlock()
		p.request([]byte(strings.ReplaceAll(strings.Replace(checkRequest, "sample:test", "sample:pending", 1), fixtureThread, fixtureOther)))
		if p.pending("thread/sample:pending") == nil {
			t.Fatal("expected two pending timers")
		}
		time.Sleep(15 * time.Minute)
		synctest.Wait()
		if len(p.current) != 1 || p.current[fixtureThread] != verified || !verified.published || verified.Text != checkDisplay {
			t.Fatal("a confirmed offer expired or an unverified request survived")
		}
		p.response([]byte(`{"method":"turn/started","params":{"threadId":"` + fixtureThread + `"}}`))
		if verified.published || verified.Text != "" {
			t.Fatal("the next turn must revoke the old offer")
		}
	})
}

func TestPredictionCapacity(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := &predictions{ctx: t.Context(), current: make(map[string]*sample), changed: make(chan struct{})}
		add := func(i int) *sample {
			key := fmt.Sprintf("01234567-89ab-4cde-9001-%012d", i)
			p.request([]byte(strings.ReplaceAll(strings.Replace(checkRequest, "sample:test", fmt.Sprintf("sample:%d", i), 1), fixtureThread, key)))
			p.mu.Lock()
			defer p.mu.Unlock()
			s := p.current[key]
			if s != nil {
				s.Text, s.published = checkDisplay, true
			}
			return s
		}
		oldest := add(0)
		time.Sleep(time.Second)
		for i := 1; i < maxPredictionThreads; i++ {
			if add(i) == nil {
				t.Fatal("could not fill the bounded set")
			}
		}
		if add(maxPredictionThreads) != nil {
			t.Fatal("evicted a recent decision")
		}
		time.Sleep(predictionDecisionTimeout)
		synctest.Wait()
		next := add(maxPredictionThreads + 1)
		if next == nil || len(p.current) != maxPredictionThreads || oldest.Text != "" || oldest.published || p.current[oldest.Thread] != nil {
			t.Fatal("older offers blocked new conversations or escaped the bound")
		}
		next.timer.Stop()
	})
}

func TestPredictionRejectsUnverified(t *testing.T) {
	for _, raw := range []string{
		strings.Replace(checkReply, fixtureTurn, fixtureOther, 1),
		strings.Replace(checkReply, `"result"`, `"error":{},"result"`, 1),
		`{"result":{"sourceTurnId":"` + fixtureTurn + `","text":"{\"suggestion\":null}"}}`,
		strings.Replace(checkReply, "试试", strings.Repeat("a", 8193), 1),
		strings.Replace(checkReply, "试试", `\\u0000`, 1),
		strings.Replace(checkReply, "suggestion", "draft", 1),
	} {
		if suggestion([]byte(raw), fixtureTurn) != "" {
			t.Fatal("invalid reply accepted")
		}
	}
	if suggestion([]byte(checkReply), fixtureTurn) != checkDisplay {
		t.Fatal("changed suggestion bytes")
	}
}

func TestPredictionInvalidation(t *testing.T) {
	for name, change := range map[string]func(*predictions){
		"large incoming attachment": func(p *predictions) { p.request(make([]byte, maxObservedFrame+1)) },
		"large unknown reply":       func(p *predictions) { p.response(make([]byte, maxObservedFrame+1)) },
		"large sample reply": func(p *predictions) {
			p.response([]byte(`{"id":"thread/sample:test","result":{"text":"` + strings.Repeat("x", maxObservedFrame) + `"}}`))
		},
		"duplicate sample": func(p *predictions) { p.request([]byte(strings.Replace(checkRequest, "test", "another", 1))) },
		"cancellation": func(p *predictions) {
			p.request([]byte(`{"method":"thread/sample/cancel","params":{"requestId":"thread/sample:test"}}`))
		},
		"duplicate reply": func(p *predictions) { p.response([]byte(checkReply)) },
		"account":         func(p *predictions) { p.response([]byte(`{"method":"account/updated"}`)) },
		"new turn": func(p *predictions) {
			p.response([]byte(`{"method":"turn/started","params":{"threadId":"` + fixtureThread + `"}}`))
		},
		"unrelated completion": func(p *predictions) {
			p.response([]byte(`{"method":"turn/completed","params":{"threadId":"` + fixtureThread + `","turn":{"id":"` + fixtureOther + `","status":"completed"}}}`))
		},
		"request id collision": func(p *predictions) { p.request([]byte(strings.ReplaceAll(checkRequest, fixtureThread, fixtureOther))) },
	} {
		t.Run(name, func(t *testing.T) {
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			p := &predictions{ctx: ctx, logs: t.TempDir(), pid: 4231, current: make(map[string]*sample), changed: make(chan struct{})}
			p.request([]byte(strings.Replace(checkRequest, "composer_predictions", "other", 1)))
			if len(p.current) != 0 {
				t.Fatal("observed an unrelated sample")
			}
			p.request([]byte(checkRequest))
			s := p.current[fixtureThread]
			if s == nil || s.id == "" {
				t.Fatal("no matching request")
			}
			s.Text = checkDisplay
			s.published = true
			changed := p.changed
			change(p)
			p.request([]byte(checkRequest))
			p.response([]byte(checkReply))
			for _, attempt := range p.current {
				attempt.timer.Stop()
			}
			if s.Text != "" || s.id != "" || s.published || changed == p.changed {
				t.Fatal("stale text available")
			}
		})
	}
}

func TestPredictionRacingCancel(t *testing.T) {
	dir, _ := predictionFixture(t)
	request, response, stop := observePredictions(t.Context(), dir, 4231)
	defer stop()
	request([]byte(checkRequest))
	var wg sync.WaitGroup
	wg.Go(func() { response([]byte(checkReply)) })
	wg.Go(func() { response([]byte(`{"method":"account/updated"}`)) })
	wg.Go(func() { request([]byte(checkRequest)) })
	wg.Wait()
}

func TestPredictionDisabledWithoutDesktop(t *testing.T) {
	req, resp, stop := observePredictions(t.Context(), t.TempDir(), 0)
	defer stop()
	if req != nil || resp != nil {
		t.Fatal("unexpected observer")
	}
}

func TestPredictionSharedWatcherAndLargeFrames(t *testing.T) {
	dir, logPath := predictionFixture(t)
	request, response, stop := observePredictions(t.Context(), dir, 4231)
	defer stop()
	addr := filepath.Join(dir, "pred.sock")
	subscribe := func(thread string) net.Conn {
		c, err := net.DialTimeout("unix", addr, time.Second)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { c.Close() })
		if err := json.NewEncoder(c).Encode(map[string]string{"threadId": thread}); err != nil {
			t.Fatal(err)
		}
		return c
	}
	read := func(c net.Conn, thread, turn, want string) {
		t.Helper()
		c.SetReadDeadline(time.Now().Add(3 * time.Second))
		var event prediction
		if err := json.NewDecoder(c).Decode(&event); err != nil || event != (prediction{thread, turn, want}) {
			t.Fatalf("unexpected prediction: got=%+v want={%s %s %q} err=%v", event, thread, turn, want, err)
		}
	}
	silence := func(c net.Conn) {
		t.Helper()
		c.SetReadDeadline(time.Now().Add(150 * time.Millisecond))
		var buf [1]byte
		if n, err := c.Read(buf[:]); n != 0 || !os.IsTimeout(err) {
			t.Fatalf("unexpected traffic on unrelated thread: n=%d err=%v", n, err)
		}
	}

	const threadB = fixtureOther
	const turnB = "01234567-89ab-4cde-9000-000000000004"
	reqB := strings.NewReplacer(
		fixtureThread, threadB,
		fixtureTurn, turnB,
		"sample:test", "sample:b",
	).Replace(checkRequest)
	replyB := strings.NewReplacer(
		fixtureTurn, turnB,
		"sample:test", "sample:b",
	).Replace(checkReply)

	subA, subB := subscribe(fixtureThread), subscribe(threadB)
	request([]byte(checkRequest))
	response([]byte(checkReply))
	writeDecision(t, logPath, false)
	read(subA, fixtureThread, fixtureTurn, checkDisplay)

	// Register a second thread while the single shared watcher is already running.
	request([]byte(reqB))
	response([]byte(replyB))
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteString(time.Now().UTC().Format(time.RFC3339Nano) + decisionMarker + "sourceThreadId=" + threadB + " sourceTurnId=" + turnB + " suppressed=false\n")
	f.Close()
	if err != nil {
		t.Fatal(err)
	}
	read(subB, threadB, turnB, checkDisplay)

	// Large numeric-ID JSON-RPC results must NOT wipe confirmed suggestions.
	response([]byte(`{"jsonrpc":"2.0","id":42,"result":{"history":"` + strings.Repeat("x", maxObservedFrame) + `"}}`))
	silence(subA)
	silence(subB)

	// Large turn/start attachment in threadB must invalidate ONLY threadB, not threadA.
	request([]byte(`{"method":"turn/start","id":99,"params":{"threadId":"` + threadB + `","input":"` + strings.Repeat("x", maxObservedFrame) + `"}}`))
	read(subB, threadB, turnB, "")
	silence(subA)
}
