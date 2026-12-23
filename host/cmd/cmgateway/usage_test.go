package main

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestUsageRequiresAccountHistoryGrant(t *testing.T) {
	// An unauthorized request must not even open a call to the app server.
	for _, a := range []access{{Scope: "*", Review: true, PluginAdmin: true, Compact: true}, {Scope: "thread", UsageHistory: true}, {UsageHistory: true}} {
		if _, err := new(rpc).usageHistory(a); err != errDenied {
			t.Fatal("history without grant", err)
		}
	}
}

func TestTokenHistoryProjection(t *testing.T) {
	var h tokenHistory
	if err := json.Unmarshal([]byte(`{"summary":{"lifetimeTokens":5,"currentStreakDays":0,"price":"secret"},"threadUsage":{"id":"secret"},"dailyUsageBuckets":[{"startDate":"2026-01-02","tokens":5,"workspace":"secret"},{"startDate":"2026-01-01","tokens":0}]}`), &h); err != nil {
		t.Fatal(err)
	}
	if err := h.normalize(); err != nil {
		t.Fatal(err)
	}
	if len(h.Days) != 2 || h.Days[0].Date != "2026-01-01" || *h.Days[0].Tokens != 0 || *h.Days[1].Tokens != 5 {
		t.Fatal("bad daily totals")
	}
	buf, err := json.Marshal(h)
	if err != nil || strings.Contains(string(buf), "secret") || strings.Contains(string(buf), "peakDailyTokens") || !strings.Contains(string(buf), `"currentStreakDays":0`) {
		t.Fatal("bad projection", string(buf), err)
	}
	var empty tokenHistory
	if empty.normalize() != nil || empty.Days == nil {
		t.Fatal("empty history must contain an array")
	}
}

func TestTokenHistoryBoundAndValidation(t *testing.T) {
	var h tokenHistory
	start := time.Date(2024, 2, 28, 0, 0, 0, 0, time.UTC)
	for i := 143; i >= 0; i-- {
		n := int64(i)
		h.Days = append(h.Days, tokenDay{Date: start.AddDate(0, 0, i).Format(time.DateOnly), Tokens: &n})
	}
	if h.normalize() != nil || len(h.Days) != 140 || *h.Days[0].Tokens != 4 || *h.Days[139].Tokens != 143 {
		t.Fatal("did not keep newest days")
	}
	valid := h.Days[0]
	neg, large := int64(-1), int64(1<<52+1)
	for _, broken := range []tokenHistory{
		{Days: []tokenDay{valid, valid}},
		{Days: []tokenDay{{Date: "2023-02-29", Tokens: valid.Tokens}}},
		{Days: []tokenDay{{Date: valid.Date}}},
		{Days: []tokenDay{{Date: valid.Date, Tokens: &neg}}},
		{Days: []tokenDay{{Date: valid.Date, Tokens: &large}}},
		{Summary: tokenSummary{Lifetime: &neg}},
		{Summary: tokenSummary{LongestTurn: &neg}},
	} {
		if broken.normalize() != errChanged {
			t.Fatal("invalid history allowed", broken)
		}
	}
}
