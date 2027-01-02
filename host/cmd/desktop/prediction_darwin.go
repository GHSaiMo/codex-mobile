package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"
)

// The desktop owns generation and filtering. These hooks only observe complete
// frames. No sampling, approval, log reads or socket I/O on the forwarding path.
const predictionDecisionTimeout = 2 * time.Minute
const maxPredictionThreads = 12
const maxObservedFrame = 512 << 10

var predictionUUID = regexp.MustCompile("^" + decisionUUID + "$")

type prediction struct {
	Thread string `json:"threadId"`
	Turn   string `json:"turnId"`
	Text   string `json:"suggestion"`
}

type sample struct {
	prediction
	id        string
	since     time.Time
	published bool
	watch     *decisionWatch
	timer     *time.Timer
}

type predictions struct {
	ctx            context.Context
	logs           string
	pid            int
	mu             sync.Mutex
	current        map[string]*sample
	changed        chan struct{}
	watcherRunning bool
	watchWake      chan struct{}
}

func (p *predictions) notify() {
	close(p.changed)
	p.changed = make(chan struct{})
}

func (p *predictions) signalWatcherLocked() {
	if p.watchWake == nil {
		return
	}
	select {
	case p.watchWake <- struct{}{}:
	default:
	}
}

// Keep a rejected attempt as a tombstone. Two predictions for
// the same turn cannot be distinguished by the desktop's decision record.
func (p *predictions) reject(s *sample) {
	if s.watch != nil {
		s.watch = nil
		p.signalWatcherLocked()
	}
	s.Text, s.id = "", ""
	if s.published {
		s.published = false
		p.notify()
	}
}

// Large attachment and history frames can reach 100 MiB. Never decode or
// copy their payloads for predictions. A gap invalidates offers, not the RPC.
func (p *predictions) gap() {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, s := range p.current {
		p.reject(s)
	}
}

// A history read in another tab can produce a very large JSON-RPC result.
// Inspect only a bounded prefix for a valid ID + result envelope (string or
// numeric ID, with optional "jsonrpc":"2.0"). Unknown envelopes and replies
// to an observed sample still invalidate the feed.
func (p *predictions) unrelatedResult(line []byte) bool {
	d := json.NewDecoder(bytes.NewReader(line[:min(len(line), 1024)]))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return false
	}
	var strID string
	hasID := false
	for range 4 {
		tok, err := d.Token()
		if err != nil {
			return false
		}
		key, ok := tok.(string)
		if !ok {
			return false
		}
		switch key {
		case "jsonrpc":
			var v string
			if d.Decode(&v) != nil || v != "2.0" {
				return false
			}
		case "id":
			if hasID {
				return false
			}
			var raw json.RawMessage
			if d.Decode(&raw) != nil || len(raw) == 0 {
				return false
			}
			var s string
			var num float64
			if json.Unmarshal(raw, &s) == nil && s != "" {
				strID = s
				hasID = true
			} else if json.Unmarshal(raw, &num) == nil {
				hasID = true
			} else {
				return false
			}
		case "result":
			return hasID && (strID == "" || p.pending(strID) == nil)
		default:
			return false
		}
	}
	return false
}

// Inspect only a bounded prefix of an oversized desktop request (such as a
// turn/start carrying a large image attachment) to scope invalidation to that
// thread rather than clearing confirmed offers on unrelated conversations.
func (p *predictions) largeRequestThread(line []byte) (string, bool) {
	d := json.NewDecoder(bytes.NewReader(line[:min(len(line), 2048)]))
	if token, err := d.Token(); err != nil || token != json.Delim('{') {
		return "", false
	}
	var method, strID string
	for range 5 {
		tok, err := d.Token()
		if err != nil {
			return "", false
		}
		key, ok := tok.(string)
		if !ok {
			return "", false
		}
		switch key {
		case "jsonrpc":
			var v string
			if d.Decode(&v) != nil || v != "2.0" {
				return "", false
			}
		case "method":
			if d.Decode(&method) != nil {
				return "", false
			}
			switch method {
			case "turn/start", "thread/revert", "thread/archive", "thread/delete":
			default:
				return "", false
			}
		case "id":
			var raw json.RawMessage
			if d.Decode(&raw) != nil {
				return "", false
			}
			_ = json.Unmarshal(raw, &strID)
		case "params":
			if method == "" {
				return "", false
			}
			if strID != "" && p.pending(strID) != nil {
				return "", false
			}
			if tok, err := d.Token(); err != nil || tok != json.Delim('{') {
				return "", false
			}
			for range 6 {
				pk, err := d.Token()
				if err != nil {
					return "", false
				}
				pkey, ok := pk.(string)
				if !ok {
					return "", false
				}
				if pkey == "threadId" {
					var tid string
					if d.Decode(&tid) != nil || !predictionUUID.MatchString(tid) {
						return "", false
					}
					return tid, true
				}
				var skip json.RawMessage
				if d.Decode(&skip) != nil {
					return "", false
				}
			}
			return "", false
		default:
			return "", false
		}
	}
	return "", false
}

// Only unconfirmed samples time out. Keep confirmed text solely in this
// desktop process, bounded by the most recent threads. Never evict a recent
// attempt whose decision might still be in flight or ambiguous.
func (p *predictions) makeRoom() bool {
	if len(p.current) < maxPredictionThreads {
		return true
	}
	var oldest *sample
	for _, s := range p.current {
		if oldest == nil || s.since.Before(oldest.since) {
			oldest = s
		}
	}
	if time.Since(oldest.since) < predictionDecisionTimeout {
		return false
	}
	oldest.timer.Stop()
	p.reject(oldest)
	delete(p.current, oldest.Thread)
	return true
}

func (p *predictions) request(line []byte) {
	if len(line) > maxObservedFrame {
		if tid, ok := p.largeRequestThread(line); ok {
			p.mu.Lock()
			if s := p.current[tid]; s != nil {
				p.reject(s)
			}
			p.mu.Unlock()
			return
		}
		p.gap()
		return
	}
	if !bytes.Contains(line, []byte("thread/sample")) && !bytes.Contains(line, []byte("turn/start")) &&
		!bytes.Contains(line, []byte("thread/revert")) && !bytes.Contains(line, []byte("thread/archive")) &&
		!bytes.Contains(line, []byte("thread/delete")) {
		return
	}
	var r struct {
		Method string
		ID     json.RawMessage
		Params struct {
			ThreadID, ExpectedTurnID, ThreadSource, TurnTrigger, RequestID string
			ResponsesAPIClientMetadata                                     *struct {
				Thread string `json:"prediction_source_thread_id"`
				Turn   string `json:"prediction_source_turn_id"`
			}
		}
	}
	if json.Unmarshal(line, &r) != nil {
		return
	}
	a := r.Params
	var id string
	_ = json.Unmarshal(r.ID, &id)
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.ctx.Err() != nil {
		return
	}
	if id != "" {
		for _, other := range p.current {
			if other.id == id {
				p.reject(other)
				return
			}
		}
	}
	old := p.current[a.ThreadID]
	switch r.Method {
	case "thread/sample/cancel":
		for _, s := range p.current {
			if s.id != "" && s.id == a.RequestID {
				p.reject(s)
			}
		}
	case "turn/start", "thread/revert", "thread/archive", "thread/delete":
		if old != nil {
			p.reject(old)
		}
	case "thread/sample":
		if a.ThreadSource != "composer_predictions" || a.TurnTrigger != "composer_predictions" || !predictionUUID.MatchString(a.ThreadID) || !predictionUUID.MatchString(a.ExpectedTurnID) {
			return
		}
		if old != nil {
			p.reject(old)
			if old.Turn == a.ExpectedTurnID {
				return
			}
			old.timer.Stop()
			delete(p.current, a.ThreadID)
		}
		if !p.makeRoom() {
			return
		}
		s := &sample{prediction: prediction{Thread: a.ThreadID, Turn: a.ExpectedTurnID}, since: time.Now().UTC().Truncate(time.Millisecond)}
		p.current[s.Thread] = s
		s.timer = time.AfterFunc(predictionDecisionTimeout, func() {
			p.mu.Lock()
			defer p.mu.Unlock()
			if p.current[s.Thread] == s && !s.published {
				p.reject(s)
				delete(p.current, s.Thread)
			}
		})
		meta := a.ResponsesAPIClientMetadata
		if id == "" || len(id) > 512 || (meta != nil && (meta.Thread != s.Thread || meta.Turn != s.Turn)) {
			return
		}
		s.id = id
	}
}

func suggestion(line []byte, turn string) string {
	var reply struct {
		Error  json.RawMessage
		Result struct{ SourceTurnID, Text string }
	}
	if !utf8.Valid(line) || json.Unmarshal(line, &reply) != nil || len(reply.Error) != 0 || reply.Result.SourceTurnID != turn {
		return ""
	}
	var fields map[string]json.RawMessage
	var text string
	if json.Unmarshal([]byte(reply.Result.Text), &fields) != nil || json.Unmarshal(fields["suggestion"], &text) != nil || strings.ContainsRune(text, utf8.RuneError) {
		return ""
	}
	// JS String.trim() includes BOM and excludes U+0085. Preserve every
	// internal character and whitespace, including combining characters.
	text = strings.TrimFunc(text, func(r rune) bool { return r == '\ufeff' || r != '\u0085' && unicode.IsSpace(r) })
	if len(text) > 8192 || strings.IndexFunc(text, func(r rune) bool { return unicode.IsControl(r) && r != '\n' && r != '\t' && r != '\r' }) >= 0 {
		return ""
	}
	return strings.Clone(text)
}

func (p *predictions) response(line []byte) {
	p.mu.Lock()
	active := len(p.current) > 0
	p.mu.Unlock()
	if !active {
		return
	}
	if len(line) > maxObservedFrame {
		if !p.unrelatedResult(line) {
			p.gap()
		}
		return
	}
	// Skip the common delta path and decode bounded envelopes outside the lock.
	if !bytes.Contains(line, []byte("turn/")) && !bytes.Contains(line, []byte("thread/")) && !bytes.Contains(line, []byte("account/updated")) &&
		!bytes.Contains(line, []byte(`"result"`)) && !bytes.Contains(line, []byte(`"error"`)) {
		return
	}
	var r struct {
		Method string
		ID     json.RawMessage
		Params struct {
			ThreadID string
			Turn     struct{ ID, Status string }
		}
	}
	if json.Unmarshal(line, &r) != nil {
		return
	}
	if r.Method != "" {
		p.mu.Lock()
		defer p.mu.Unlock()
		if r.Method == "account/updated" {
			for _, s := range p.current {
				p.reject(s)
			}
			return
		}
		if s := p.current[r.Params.ThreadID]; s != nil {
			switch r.Method {
			case "turn/started", "thread/reverted", "thread/closed", "thread/deleted", "thread/archived":
				p.reject(s)
			case "turn/completed":
				if r.Params.Turn.ID != s.Turn || r.Params.Turn.Status != "completed" {
					p.reject(s)
				}
			}
		}
		return
	}
	var id string
	if json.Unmarshal(r.ID, &id) != nil || id == "" {
		return
	}
	s := p.pending(id)
	if s == nil {
		return
	}
	text := suggestion(line, s.Turn)
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.current[s.Thread] != s || s.id != id {
		return
	}
	if s.Text != "" || text == "" {
		p.reject(s)
		return
	}
	w := newDecisionWatch(s.since, s.Thread, s.Turn, func(deny bool) {
		p.mu.Lock()
		defer p.mu.Unlock()
		if p.current[s.Thread] != s || s.id == "" || s.watch == nil {
			return
		}
		if deny || p.ctx.Err() != nil || s.published || time.Since(s.since) >= predictionDecisionTimeout {
			p.reject(s)
			return
		}
		s.published = true
		p.notify()
	})
	if w == nil {
		p.reject(s)
		return
	}
	s.Text = text
	s.watch = w
	p.ensureWatcherLocked()
}

func (p *predictions) pending(id string) *sample {
	p.mu.Lock()
	defer p.mu.Unlock()
	for _, s := range p.current {
		if s.id == id {
			return s
		}
	}
	return nil
}

func (p *predictions) ensureWatcherLocked() {
	if p.watchWake == nil {
		p.watchWake = make(chan struct{}, 1)
	}
	if p.watcherRunning {
		p.signalWatcherLocked()
		return
	}
	p.watcherRunning = true
	wake := p.watchWake
	go p.runDecisionWatcher(wake)
}

func (p *predictions) runDecisionWatcher(wake <-chan struct{}) {
	for {
		snapshot := func() []*decisionWatch {
			p.mu.Lock()
			defer p.mu.Unlock()
			var list []*decisionWatch
			for _, s := range p.current {
				if s.watch != nil {
					list = append(list, s.watch)
				}
			}
			return list
		}
		// A decision is evidence of approval, not of the window's visibility.
		err := watchDecisionSet(p.ctx, p.logs, p.pid, snapshot, wake)
		p.mu.Lock()
		if err != nil {
			for _, s := range p.current {
				if s.watch != nil {
					p.reject(s)
				}
			}
		}
		hasMore := false
		if p.ctx.Err() == nil && err == nil {
			for _, s := range p.current {
				if s.watch != nil {
					hasMore = true
					break
				}
			}
		}
		if !hasMore {
			p.watcherRunning = false
			p.mu.Unlock()
			return
		}
		p.mu.Unlock()
	}
}

func observePredictions(parent context.Context, dir string, pid int) (func([]byte), func([]byte), func()) {
	noop := func() {}
	if pid <= 1 || privateDir(dir) != nil {
		return nil, nil, noop
	}
	path := filepath.Join(dir, "pred.sock")
	l, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		return nil, nil, noop
	}
	if os.Chmod(path, 0600) != nil {
		l.Close()
		return nil, nil, noop
	}
	ctx, cancel := context.WithCancel(parent)
	p := &predictions{
		ctx: ctx, pid: pid,
		logs:    filepath.Join(os.Getenv("HOME"), "Library", "Logs", "com.openai.codex"),
		current: make(map[string]*sample), changed: make(chan struct{}),
	}
	go func() {
		slots := make(chan struct{}, 32)
		for {
			conn, err := l.AcceptUnix()
			if err != nil {
				return
			}
			select {
			case slots <- struct{}{}:
				go func() { defer func() { <-slots }(); p.serve(conn) }()
			default:
				conn.Close()
			}
		}
	}()
	return p.request, p.response, func() {
		cancel()
		l.Close()
		p.mu.Lock()
		defer p.mu.Unlock()
		for _, s := range p.current {
			s.timer.Stop()
			p.reject(s)
		}
		clear(p.current)
	}
}

// The per-runtime socket has the same user boundary as rpc.sock. A client
// subscribes to exactly one conversation. Slow clients cannot stall stdio.
func (p *predictions) serve(conn net.Conn) {
	defer conn.Close()
	stop := context.AfterFunc(p.ctx, func() { conn.Close() })
	defer stop()
	conn.SetReadDeadline(time.Now().Add(3 * time.Second))
	r := bufio.NewReaderSize(conn, 512)
	line, err := r.ReadSlice('\n')
	var sub struct {
		Thread string `json:"threadId"`
	}
	if err != nil || json.Unmarshal(line, &sub) != nil || !predictionUUID.MatchString(sub.Thread) {
		return
	}
	conn.SetReadDeadline(time.Time{})
	done := make(chan struct{})
	go func() { r.ReadByte(); close(done) }()
	var last prediction
	for {
		p.mu.Lock()
		wake := p.changed
		var next prediction
		if s := p.current[sub.Thread]; s != nil && s.published {
			next = s.prediction
		}
		p.mu.Unlock()
		if next != last {
			evt := next
			if next.Text == "" {
				evt = last
				evt.Text = ""
			}
			conn.SetWriteDeadline(time.Now().Add(2 * time.Second))
			if json.NewEncoder(conn).Encode(evt) != nil {
				return
			}
			last = next
		}
		select {
		case <-done:
			return
		case <-p.ctx.Done():
			return
		case <-wake:
		}
	}
}
