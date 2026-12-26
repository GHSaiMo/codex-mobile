package main

import (
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/gorilla/websocket"
)

func TestQuotaBuckets(t *testing.T) {
	const fixture = `{
        "accountId":"hidden-id",
        "ordinaryUsageAllowed":false,
        "rateLimitResetCredits":{"availableCount":0, "credits":[{"id":"hidden-credit"}]},
        "rateLimits":{"planType":"PRO","limitId":"codex","primary":{"windowDurationMins":10080,"usedPercent":13},"credits":{"balance":"hidden-value"}},
        "rateLimitsByLimitId":{
            "codex":{"limitId":"codex","primary":{"windowDurationMins":10080,"usedPercent":13}},
            "hidden-other":{"limitId":"hidden-other","limitName":"hidden-name","spendControlReached":true,"primary":{"windowDurationMins":300,"usedPercent":88}},
            "empty":{"secondary":{"usedPercent":101}}}}`
	var r rateResponse
	if err := json.Unmarshal([]byte(fixture), &r); err != nil {
		t.Fatal(err)
	}
	q := r.summary()
	if q.Plan != "pro" || q.Primary.Duration != 10080 || q.Secondary != nil || len(q.Additional) != 1 || q.Resets == nil || *q.Resets != 0 || q.OrdinaryAllowed == nil || *q.OrdinaryAllowed {
		t.Fatal(q)
	}
	a := q.Additional[0]
	if a.Number != 1 || !a.SpendLimited || a.Primary.Duration != 300 || a.Primary.Used != 88 {
		t.Fatal(a)
	}
	b, _ := json.Marshal(q)
	if strings.Contains(string(b), "hidden") || strings.Contains(string(b), "credits") {
		t.Fatal("provider fields leaked")
	}
	r.RateLimits = rateBucket{}
	for i := range 12 {
		b := r.RateLimitsByLimitID["hidden-other"]
		b.LimitID = fmt.Sprint(i)
		r.RateLimitsByLimitID[b.LimitID] = b
	}
	q = r.summary()
	if q.Primary == nil || q.Primary.Duration != 10080 || !q.Partial || len(q.Additional) != 8 {
		t.Fatal(q)
	}
}

func TestQuotaAliases(t *testing.T) {
	var r rateResponse
	if err := json.Unmarshal([]byte(`{
		"rateLimits":{"primary":{"usedPercent":4},"secondary":{"usedPercent":-1}},
		"rateLimitsByLimitId":{
			"codex":{"primary":{"usedPercent":65},"planType":"FREE"},
			"mirror":{"limitId":"codex","secondary":{"usedPercent":6},"spendControlReached":true},
			"another":{"limitId":"extra","primary":{"usedPercent":8}},
			"extra":{"primary":{"usedPercent":7},"secondary":{"usedPercent":9}},
			"legacy":{"limitId":"extra","spendControlReached":true},
			"limited":{"spendControlReached":true}
		}
	}`), &r); err != nil {
		t.Fatal(err)
	}
	q := r.summary()
	if q.Plan != "free" || !q.SpendLimited || q.Primary == nil || q.Primary.Used != 4 || q.Secondary == nil || q.Secondary.Used != 6 || len(q.Additional) != 2 || q.Partial {
		t.Fatalf("lost or duplicated quota %+v", q)
	}
	pool := q.Additional[0]
	if pool.Primary == nil || pool.Primary.Used != 7 || pool.Secondary == nil || pool.Secondary.Used != 9 || !pool.SpendLimited || !q.Additional[1].SpendLimited {
		t.Fatal("alternate ID lost priority or control information")
	}
}

func TestCockpitEnvironmentIgnoresCredentials(t *testing.T) {
	for _, name := range []string{"OPENAI_API_KEY", "CODEX_HOME", "DYLD_INSERT_LIBRARIES", "BASH_ENV"} {
		t.Setenv(name, "hidden-value")
	}
	for _, variable := range cockpitEnvironment() {
		if strings.Contains(variable, "hidden-value") {
			t.Fatal("unexpected CLI environment")
		}
	}
}

func TestCurrentQuotaIncludesFullEmailAndPlan(t *testing.T) {
	c, cleanup := dialTestWS(t, func(ws *websocket.Conn) {
		for {
			var req struct {
				ID     int
				Method string
			}
			if ws.ReadJSON(&req) != nil {
				return
			}
			switch req.Method {
			case "account/rateLimits/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"rateLimits": wire{
						"planType": "pro",
						"limitId":  "codex",
						"primary":  wire{"windowDurationMins": 10080, "usedPercent": 22},
					},
				}})
			case "account/read":
				_ = ws.WriteJSON(wire{"id": req.ID, "result": wire{
					"account": wire{"type": "chatgpt", "email": "alice.pro@example.com", "planType": "pro"},
				}})
			}
		}
	})
	defer cleanup()

	q, err := c.currentQuota()
	if err != nil {
		t.Fatalf("currentQuota() failed: %v", err)
	}
	if q.Email != "alice.pro@example.com" || q.Plan != "pro" || q.Primary == nil || q.Primary.Used != 22 {
		t.Fatalf("unexpected currentQuota summary: %+v", q)
	}
}
