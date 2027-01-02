package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

type cockpitFixture struct {
	rows       []cockpitAccount
	quotaCalls atomic.Int32
	maxWorkers atomic.Int32
	workers    atomic.Int32
}

func (f *cockpitFixture) accounts(ctx context.Context) ([]cockpitAccount, error) {
	return f.rows, ctx.Err()
}
func (f *cockpitFixture) quota(_ context.Context, id string) (cockpitQuota, error) {
	f.quotaCalls.Add(1)
	now := f.workers.Add(1)
	defer f.workers.Add(-1)
	for {
		max := f.maxWorkers.Load()
		if max >= now || f.maxWorkers.CompareAndSwap(max, now) {
			break
		}
	}
	var value cockpitQuota
	if id == "broken" {
		return value, fmt.Errorf("privacy sentinel")
	}
	if id == "empty" {
		value.Status = "unavailable"
		return value, nil
	}
	raw := `{"status":"available","data":{"hourly":{"remainingPercent":41,"windowMinutes":43200,"resetAt":1770000000},"weekly":{"remainingPercent":0,"windowMinutes":10080},"resetCreditsAvailable":2,"unknown":"privacy sentinel"},"updatedAt":1769990000}`
	return value, json.Unmarshal([]byte(raw), &value)
}

func TestCockpitSeparateGrant(t *testing.T) {
	for _, a := range []access{
		{}, {Account: "a", Scope: "*", UsageHistory: true, PluginAdmin: true},
		{Account: "a", Scope: "t", CockpitQuotas: true}, {Scope: "*", CockpitQuotas: true},
	} {
		if _, e := new(gateway).cockpitQuotas(t.Context(), nil, a); e != errDenied {
			t.Fatal("must not launch CLI without explicit grant")
		}
	}
}

func TestCockpitFilterAndProjection(t *testing.T) {
	f := &cockpitFixture{rows: []cockpitAccount{
		{"current", "a@example.test", "pro"},
		{"same", "A@example.test", "team"},
		{"personal-identifier", "trial@example.test", "FREE"},
		{"personal-identifier", "trial@example.test", "free"},
		{"empty", "missing@demo.invalid", "privacy sentinel"},
		{"broken", "bad input", "plus"},
		{"--refresh", "flag@invalid", "free"},
	}}
	report, e := readCockpit(t.Context(), f, "a@example.test")
	if e != nil || !report.Partial || len(report.Backups) != 3 || f.quotaCalls.Load() != 3 || report.CurrentLabel != "a@example.test" {
		t.Fatal("wrong snapshot", e)
	}
	first := report.Backups[0]
	if first.Label != "trial@example.test" || first.Plan != "free" || first.Status != "available" || first.Primary.Used != 59 || first.Primary.Duration != 43200 || first.Secondary.Used != 100 || *first.Resets != 2 || first.Updated != 1769990000 {
		t.Fatal("quota values changed", first)
	}
	if report.Backups[1].Status != "unavailable" || report.Backups[1].Label != "missing@demo.invalid" || report.Backups[2].Status != "failed" || report.Backups[2].Label != "" {
		t.Fatal("failure states collapsed")
	}
	b, e := json.Marshal(report)
	if e != nil || !bytes.Contains(b, []byte(`"primary"`)) {
		t.Fatal("missing windows", e)
	}
	for _, bad := range []string{"privacy sentinel", "personal-identifier", "bad input", "--refresh"} {
		if bytes.Contains(b, []byte(bad)) {
			t.Fatalf("unexpected field forwarded: %s", bad)
		}
	}
	for _, bad := range []string{"", "--refresh", "../x", "a b", "test\n", "test@example", "\\cmd", "bad;args", "/" + strings.Repeat("x", 130)} {
		if validCockpitID(bad) {
			t.Fatal("bad CLI argument accepted")
		}
	}
}

func TestCockpitWorkLimits(t *testing.T) {
	f := &cockpitFixture{}
	for i := 0; i < 70; i++ {
		f.rows = append(f.rows, cockpitAccount{ID: fmt.Sprintf("id-%d", i)})
	}
	report, err := readCockpit(t.Context(), f, "current@example.test")
	if err != nil || len(report.Backups) != maxCockpitAccounts || !report.Partial || f.maxWorkers.Load() > 2 || f.quotaCalls.Load() != maxCockpitAccounts {
		t.Fatal("unbounded reader", err)
	}
	var data boundedCockpitOutput
	if n, e := data.Write(make([]byte, (1<<20)+1)); n != 0 || e == nil {
		t.Fatal("CLI output cap lost")
	}
}

func TestCockpitCacheIsAccountBound(t *testing.T) {
	var c cockpitCache
	var loads atomic.Int32
	load := func() cockpitReport {
		loads.Add(1)
		time.Sleep(time.Millisecond)
		return cockpitReport{Status: "available", CurrentLabel: "one"}
	}
	var wg sync.WaitGroup
	for range 10 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			v, err := c.get(t.Context(), "one", load)
			if err != nil || v.CurrentLabel != "one" {
				t.Error("failed cache read", err)
			}
		}()
	}
	wg.Wait()
	if loads.Load() != 1 {
		t.Fatal("reads were not coalesced")
	}
	second, e := c.get(t.Context(), "two", func() cockpitReport { return cockpitReport{Status: "missing"} })
	if e != nil || second.Status != "missing" || second.CurrentLabel != "" {
		t.Fatal("old account leaked")
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, e = c.get(ctx, "other", load); e == nil {
		t.Fatal("cancelled load")
	}
}

func TestQuotaValidity(t *testing.T) {
	for _, v := range []string{"invalid", "current@email.test", "personal-account", "unknown"} {
		if planName(v) != "" {
			t.Fatal("unknown label")
		}
	}
	for raw, want := range map[string]string{
		"API_KEY":        "api",
		"api":            "api",
		"pro":            "pro",
		"pro_200":        "pro",
		"pro-20x":        "pro",
		"prolite":        "prolite",
		"pro-100":        "prolite",
		"pro_5x":         "prolite",
		"promax":         "promax",
		"pro_500":        "promax",
		"chatgptpromax":  "promax",
		"PLUS":           "plus",
		"FREE":           "free",
	} {
		if got := planName(raw); got != want {
			t.Fatalf("planName(%q) = %q, want %q", raw, got, want)
		}
	}
	for raw, want := range map[string]string{
		"  user.name+tag@Example.COM  ": "user.name+tag@Example.COM",
		"bad input":                     "",
		"no-at-sign":                    "",
		"a@b@c.com":                     "",
		"line\nbreak@example.com":       "",
		"":                              "",
	} {
		if got := cleanEmail(raw); got != want {
			t.Fatalf("cleanEmail(%q) = %q, want %q", raw, got, want)
		}
	}
	for _, s := range []string{`{}`, `{"usedPercent":null}`, `{"usedPercent":-1}`, `{"usedPercent":101}`} {
		var w codexWindow
		if json.Unmarshal([]byte(s), &w) != nil || w.summary() != nil {
			t.Fatal("missing or invalid percentage was treated as valid", s)
		}
	}
	var w codexWindow
	if json.Unmarshal([]byte(`{"usedPercent":0,"windowDurationMins":45,"resetsAt":null}`), &w) != nil || w.summary().Duration != 45 || w.summary().Used != 0 {
		t.Fatal("zero or short window lost")
	}
	var q cockpitQuota
	q.Status = "stale"
	v := 9
	q.Data.Hourly = &cockpitWindow{RemainingPercent: &v}
	if summary, status := savedQuota(q, "pro"); status != "stale" || summary.Primary.Used != 91 || summary.Primary.Duration != 0 {
		t.Fatal("stale or unknown duration fabricated")
	}
	q.Status = "failed"
	if summary, _ := savedQuota(q, "pro"); summary.Primary != nil {
		t.Fatal("failed read appears valid")
	}
}

func TestCockpitCachePanicRecoveryAndConcurrentRefresh(t *testing.T) {
	var c cockpitCache
	c.refreshCooldown = 30 * time.Second

	// 1. A panic inside load() must clear/close pending so waiters unblock and later calls succeed.
	started := make(chan struct{})
	releasePanic := make(chan struct{})
	panicDone := make(chan struct{})
	go func() {
		defer func() {
			_ = recover()
			close(panicDone)
		}()
		_, _ = c.get(context.Background(), "acct-1", func() cockpitReport {
			close(started)
			<-releasePanic
			panic("boom")
		})
	}()
	<-started

	waiterDone := make(chan cockpitReport, 1)
	go func() {
		rep, err := c.get(context.Background(), "acct-1", func() cockpitReport {
			return cockpitReport{Status: "available", CurrentLabel: "recovered"}
		})
		if err != nil {
			t.Errorf("waiter failed after panic recovery: %v", err)
			return
		}
		waiterDone <- rep
	}()
	time.Sleep(10 * time.Millisecond)
	close(releasePanic)
	<-panicDone

	select {
	case rep := <-waiterDone:
		if rep.CurrentLabel != "recovered" {
			t.Fatalf("unexpected recovered report: %+v", rep)
		}
	case <-time.After(1 * time.Second):
		t.Fatal("cockpitCache deadlocked waiting after loader panic")
	}

	// 2. Concurrent refresh=true arriving during an in-flight non-refresh load must wait and run an actual refresh.
	var c2 cockpitCache
	c2.refreshCooldown = 30 * time.Second
	nonRefreshStarted := make(chan struct{})
	releaseNonRefresh := make(chan struct{})
	var sawRefresh atomic.Bool

	nonRefreshDone := make(chan struct{})
	go func() {
		defer close(nonRefreshDone)
		_, _, _ = c2.getOrRefresh(context.Background(), "acct-2", false, func(doRefresh bool) cockpitReport {
			close(nonRefreshStarted)
			<-releaseNonRefresh
			return cockpitReport{Status: "available", CurrentLabel: "cached-stale"}
		})
	}()
	<-nonRefreshStarted

	refreshResult := make(chan cockpitReport, 1)
	refreshWait := make(chan int, 1)
	go func() {
		rep, waitSec, err := c2.getOrRefresh(context.Background(), "acct-2", true, func(doRefresh bool) cockpitReport {
			if doRefresh {
				sawRefresh.Store(true)
				return cockpitReport{Status: "available", CurrentLabel: "fresh"}
			}
			return cockpitReport{Status: "available", CurrentLabel: "not-refreshed"}
		})
		if err != nil {
			t.Errorf("refresh failed: %v", err)
			return
		}
		refreshResult <- rep
		refreshWait <- waitSec
	}()
	time.Sleep(10 * time.Millisecond)
	close(releaseNonRefresh)
	<-nonRefreshDone

	rep := <-refreshResult
	waitSec := <-refreshWait
	if !sawRefresh.Load() || rep.CurrentLabel != "fresh" || waitSec != 0 {
		t.Fatalf("expected concurrent refresh to execute after in-flight load, got sawRefresh=%v rep=%+v wait=%d", sawRefresh.Load(), rep, waitSec)
	}
}
