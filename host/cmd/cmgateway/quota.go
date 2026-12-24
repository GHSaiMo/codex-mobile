package main

import (
	"maps"
	"slices"
	"strings"
	"time"
)

// Quota data never includes tokens, email, account IDs, credit IDs or the
// unfiltered limit names / descriptions supplied by the provider.
type quotaSummary struct {
	Plan            string      `json:"plan,omitempty"`
	Primary         *window     `json:"primary"`
	Secondary       *window     `json:"secondary"`
	Resets          *int        `json:"resets,omitempty"`
	Updated         int64       `json:"updated,omitempty"`
	Additional      []quotaPool `json:"additional,omitempty"`
	Partial         bool        `json:"partial,omitempty"`
	SpendLimited    bool        `json:"spendLimited,omitempty"`
	OrdinaryAllowed *bool       `json:"ordinaryAllowed,omitempty"`
}

type quotaPool struct {
	Number       int     `json:"number"`
	Primary      *window `json:"primary"`
	Secondary    *window `json:"secondary"`
	SpendLimited bool    `json:"spendLimited,omitempty"`
}

type rateBucket struct {
	LimitID, PlanType   string
	Primary, Secondary  *codexWindow
	SpendControlReached bool
}

type rateResponse struct {
	RateLimits            rateBucket
	RateLimitsByLimitID   map[string]rateBucket
	RateLimitResetCredits struct{ AvailableCount *int }
	OrdinaryUsageAllowed  *bool
}

// Both the compatibility bucket and a named bucket may have only part of
// the same limit. Fill missing slots without adding or averaging percentages.
func (b rateBucket) complete(other rateBucket) rateBucket {
	if b.Primary.summary() == nil {
		b.Primary = other.Primary
	}
	if b.Secondary.summary() == nil {
		b.Secondary = other.Secondary
	}
	if planName(b.PlanType) == "" {
		b.PlanType = other.PlanType
	}
	b.SpendControlReached = b.SpendControlReached || other.SpendControlReached
	return b
}

// Prefer an explicit limit ID to a map alias. Only anonymous ordinals
// leave the gateway for additional buckets.
func (r rateResponse) summary() quotaSummary {
	first := r.RateLimits
	key := first.LimitID
	if key == "" {
		key = "codex"
	}
	buckets := make(map[string]rateBucket)
	for _, alias := range slices.Sorted(maps.Keys(r.RateLimitsByLimitID)) {
		b := r.RateLimitsByLimitID[alias]
		id := b.LimitID
		if id == "" {
			id = alias
		}
		if id == "" {
			continue
		}
		if id == alias {
			buckets[id] = b.complete(buckets[id])
		} else {
			buckets[id] = buckets[id].complete(b)
		}
	}
	first = first.complete(buckets[key])
	delete(buckets, key)
	q := quotaSummary{Plan: planName(first.PlanType), Primary: first.Primary.summary(), Secondary: first.Secondary.summary(),
		Resets:       validResetCount(r.RateLimitResetCredits.AvailableCount),
		SpendLimited: first.SpendControlReached, OrdinaryAllowed: r.OrdinaryUsageAllowed, Updated: time.Now().Unix()}
	for _, id := range slices.Sorted(maps.Keys(buckets)) {
		b := buckets[id]
		primary, secondary := b.Primary.summary(), b.Secondary.summary()
		if primary == nil && secondary == nil && !b.SpendControlReached {
			continue
		}
		if len(q.Additional) == 8 {
			q.Partial = true
			break
		}
		q.Additional = append(q.Additional, quotaPool{Number: len(q.Additional) + 1, Primary: primary, Secondary: secondary, SpendLimited: b.SpendControlReached})
	}
	return q
}

type codexWindow struct {
	Used     *int  `json:"usedPercent"`
	Duration int   `json:"windowDurationMins"`
	Reset    int64 `json:"resetsAt"`
}

func quotaWindow(used, minutes int, reset int64) *window {
	if used < 0 || used > 100 {
		return nil
	}
	if minutes < 0 || minutes > 366*24*60 {
		minutes = 0
	}
	if reset < 0 || reset > 253402300799 {
		reset = 0
	}
	return &window{Used: used, Duration: minutes, Reset: reset}
}

func (w *codexWindow) summary() *window {
	if w == nil || w.Used == nil {
		return nil
	}
	return quotaWindow(*w.Used, w.Duration, w.Reset)
}

func planName(value string) string {
	switch v := strings.ToLower(strings.TrimSpace(value)); v {
	case "free", "go", "plus", "pro", "prolite", "promax", "business", "team", "enterprise", "edu", "edu_plus", "edu_pro", "sci", "sci_plus", "hc_consumption", "finserv", "law":
		return v
	case "self_serve_business_prolite", "self_serve_business_usage_based":
		return "business"
	case "ent26", "enterprise_cbp_automation", "enterprise_cbp_usage_based":
		return "enterprise"
	default:
		return ""
	}
}

func validResetCount(n *int) *int {
	if n == nil || *n < 0 || *n > 1000000 {
		return nil
	}
	return n
}

func (c *rpc) currentQuota() (quotaSummary, error) {
	var out rateResponse
	if err := c.call("account/rateLimits/read", wire{}, &out); err != nil {
		return quotaSummary{}, err
	}
	s := out.summary()
	if s.Plan == "" {
		var result struct{ Account struct{ PlanType string } }
		if c.call("account/read", wire{"refreshToken": false}, &result) == nil {
			s.Plan = planName(result.Account.PlanType)
		}
	}
	return s, nil
}
