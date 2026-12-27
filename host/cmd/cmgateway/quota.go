package main

import (
	"errors"
	"maps"
	"slices"
	"strings"
	"time"
)

// Quota data never includes tokens, account IDs, credit IDs or the
// unfiltered limit names / descriptions supplied by the provider.
type resetCreditInfo struct {
	Index     int    `json:"index"`
	ExpiresAt int64  `json:"expiresAt,omitempty"`
	ResetType string `json:"resetType,omitempty"`
}

type quotaSummary struct {
	Email           string            `json:"email,omitempty"`
	Plan            string            `json:"plan,omitempty"`
	Primary         *window           `json:"primary"`
	Secondary       *window           `json:"secondary"`
	Resets          *int              `json:"resets,omitempty"`
	ResetCredits    []resetCreditInfo `json:"resetCredits,omitempty"`
	Updated         int64             `json:"updated,omitempty"`
	Additional      []quotaPool       `json:"additional,omitempty"`
	Partial         bool              `json:"partial,omitempty"`
	SpendLimited    bool              `json:"spendLimited,omitempty"`
	OrdinaryAllowed *bool             `json:"ordinaryAllowed,omitempty"`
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

type rawResetCredit struct {
	ExpiresAt *int64 `json:"expiresAt"`
	ResetType string `json:"resetType"`
	Status    string `json:"status"`
}

type rateResponse struct {
	RateLimits            rateBucket
	RateLimitsByLimitID   map[string]rateBucket
	RateLimitResetCredits struct {
		AvailableCount *int             `json:"availableCount"`
		Credits        []rawResetCredit `json:"credits"`
	}
	OrdinaryUsageAllowed *bool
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
	if (q.Resets == nil || *q.Resets > 0) && len(r.RateLimitResetCredits.Credits) > 0 {
		for _, item := range r.RateLimitResetCredits.Credits {
			if item.Status != "" && !strings.EqualFold(item.Status, "available") {
				continue
			}
			if len(q.ResetCredits) >= 16 {
				break
			}
			info := resetCreditInfo{
				Index:     len(q.ResetCredits) + 1,
				ResetType: resetCreditTypeName(item.ResetType),
			}
			if item.ExpiresAt != nil && *item.ExpiresAt > 0 && *item.ExpiresAt <= 253402300799 {
				info.ExpiresAt = *item.ExpiresAt
			}
			q.ResetCredits = append(q.ResetCredits, info)
		}
	}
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
	case "api", "api_key", "apikey", "official_api":
		return "api"
	case "pro_100", "pro-100", "pro_lite", "pro-lite", "pro_5x", "pro-5x", "codex_pro_5x", "codex-pro-5x", "chatgptprolite":
		return "prolite"
	case "pro_200", "pro-200", "pro_20x", "pro-20x", "codex_pro_20x", "codex-pro-20x", "chatgptpro":
		return "pro"
	case "pro_500", "pro-500", "pro_max", "pro-max", "chatgptpromax":
		return "promax"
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

func resetCreditTypeName(raw string) string {
	switch strings.TrimSpace(raw) {
	case "codexRateLimits":
		return "codexRateLimits"
	case "unknown":
		return "unknown"
	default:
		return ""
	}
}

func (c *rpc) currentQuota() (quotaSummary, error) {
	var out rateResponse
	if err := c.call("account/rateLimits/read", wire{}, &out); err != nil {
		if errors.Is(err, errRPC) && c.identity().isNonChatGPT() {
			return quotaSummary{Plan: "api", Updated: time.Now().Unix()}, nil
		}
		return quotaSummary{}, err
	}
	s := out.summary()
	var result struct {
		Account struct {
			Email    string `json:"email"`
			PlanType string `json:"planType"`
		} `json:"account"`
	}
	if c.call("account/read", wire{"refreshToken": false}, &result) == nil {
		if s.Plan == "" {
			s.Plan = planName(result.Account.PlanType)
		}
		if email := cleanEmail(result.Account.Email); email != "" {
			s.Email = email
		}
	}
	return s, nil
}

func (g *gateway) consumeResetCreditWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" || !grant.ResetCredit {
		return r, errDenied
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}
	defer g.invalidate()
	var out struct {
		Outcome string `json:"outcome"`
	}
	if err := c.call("account/rateLimitResetCredit/consume", wire{"idempotencyKey": a.RequestID}, &out); err != nil {
		return r, err
	}
	switch out.Outcome {
	case "reset", "nothingToReset", "noCredit", "alreadyRedeemed":
		r.Outcome = out.Outcome
		return r, nil
	default:
		return r, errRPC
	}
}
