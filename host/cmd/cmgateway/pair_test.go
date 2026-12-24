package main

import (
	"bytes"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestGrant(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	g.issue()
	key := g.offer.Code
	if _, _, err = g.pair("not-invited", "iPhone"); err == nil {
		t.Fatal("wrong invitation")
	}
	var wg sync.WaitGroup
	var winners atomic.Int64
	var token, id string
	for i := 0; i < 20; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if tok, device, e := g.pair(key, "iPhone"); e == nil {
				token, id = tok, device
				winners.Add(1)
			}
		}()
	}
	wg.Wait()
	if winners.Load() != 1 {
		t.Fatal("invitation replay")
	}
	data, _ := os.ReadFile(filepath.Join(stateDir(dir), "peers.json"))
	if bytes.Contains(data, []byte(token)) {
		t.Fatal("raw credential saved")
	}
	next, _, e := load(dir)
	if e != nil || next.pin != g.pin {
		t.Fatal("identity not durable")
	}
	r := httptest.NewRequest("GET", "https://example.org/v1/state", nil)
	r.RemoteAddr = "127.0.0.1:45320"
	res := httptest.NewRecorder()
	next.mobile(res, r)
	if res.Code != 401 {
		t.Fatal("unauthenticated request")
	}
	r.Header.Set("Authorization", "Bearer "+token)
	if next.authorize(r) != id {
		t.Fatal("valid peer")
	}
	if next.revoke(id) != nil || next.authorize(r) != "" {
		t.Fatal("revoke")
	}
	next.issue()
	next.offer.Until = time.Now().Add(-time.Second)
	if _, _, e = next.pair(next.offer.Code, "old"); e == nil {
		t.Fatal("expired invitation")
	}
}
