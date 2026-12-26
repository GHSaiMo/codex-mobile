package main

import (
	"errors"
	"sort"
	"time"
)

// A missing observation is different from a day with zero usage.
type tokenSummary struct {
	Lifetime    *int64 `json:"lifetimeTokens,omitempty"`
	Peak        *int64 `json:"peakDailyTokens,omitempty"`
	Current     *int64 `json:"currentStreakDays,omitempty"`
	Longest     *int64 `json:"longestStreakDays,omitempty"`
	LongestTurn *int64 `json:"longestRunningTurnSec,omitempty"`
}
type tokenDay struct {
	Date   string `json:"startDate"`
	Tokens *int64 `json:"tokens"`
}
type tokenHistory struct {
	Summary tokenSummary `json:"summary"`
	Days    []tokenDay   `json:"dailyUsageBuckets"`
}

func (h *tokenHistory) normalize() error {
	s := h.Summary
	for _, v := range []*int64{s.Lifetime, s.Peak, s.Current, s.Longest, s.LongestTurn} {
		if v != nil && *v < 0 {
			return errChanged
		}
	}
	sort.Slice(h.Days, func(i, j int) bool { return h.Days[i].Date < h.Days[j].Date })
	previous := ""
	for _, d := range h.Days {
		if _, err := time.Parse(time.DateOnly, d.Date); err != nil || d.Date == previous || d.Tokens == nil || *d.Tokens < 0 || *d.Tokens > 1<<52 {
			return errChanged
		}
		previous = d.Date
	}
	if len(h.Days) > 140 {
		h.Days = h.Days[len(h.Days)-140:]
	}
	if h.Days == nil {
		h.Days = []tokenDay{}
	}
	return nil
}

func (c *rpc) usageHistory(a access) (tokenHistory, error) {
	var out tokenHistory
	if a.Scope != "*" || !a.UsageHistory {
		return out, errDenied
	}
	if err := c.call("account/usage/read", wire{}, &out); err != nil {
		if errors.Is(err, errRPC) && c.identity().isNonChatGPT() {
			return tokenHistory{Days: []tokenDay{}}, nil
		}
		return tokenHistory{}, err
	}
	if err := out.normalize(); err != nil {
		return tokenHistory{}, err
	}
	return out, nil
}
