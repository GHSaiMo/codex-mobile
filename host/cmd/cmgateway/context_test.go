package main

import (
	"encoding/json"
	"testing"
)

func TestCompactOnlyAuthorizedIdleSnapshot(t *testing.T) {
	req := action{Kind: "compact", Thread: "thread", Turn: "last", RequestID: random(16)}
	grant := access{Scope: "*", Account: "user", Review: true, Goals: true, Changes: true}
	g := gateway{peers: []device{{ID: "p", Access: grant}}}
	if _, err := g.mutate("p", grant, req); err != errDenied {
		t.Fatal("implicit compact permission")
	}
	if req.validate() != nil || req.check(rawTurn{ID: "last", Status: "completed"}) != nil {
		t.Fatal("expected valid action")
	}
	for _, current := range []rawTurn{{ID: "last", Status: "inProgress"}, {ID: "last", Status: "unavailable"}, {ID: "other", Status: "completed"}, {ID: "last", Status: "completed", Items: []json.RawMessage{json.RawMessage(`{"type":"contextCompaction","id":"item"}`)}}} {
		if req.check(current) != errChanged {
			t.Fatal("compacted wrong state", current)
		}
	}
	for _, change := range []func(*action){func(a *action) { a.Turn = "" }, func(a *action) { a.Text = "extra" }, func(a *action) { a.Goal = &goalChange{} }, func(a *action) { a.Model = "override" }} {
		a := req
		change(&a)
		if a.validate() != errInput {
			t.Fatal("accepted compound or untargeted operation")
		}
	}
}
func TestUsageDistinguishesWindowFromCumulative(t *testing.T) {
	var n notification
	err := json.Unmarshal([]byte(`{"method":"thread/tokenUsage/updated","params":{"threadId":"a","turnId":"t","tokenUsage":{"modelContextWindow":10000,"last":{"totalTokens":240,"inputTokens":200,"outputTokens":40,"cachedInputTokens":100,"reasoningOutputTokens":20},"total":{"totalTokens":12500}}}}`), &n)
	if err != nil {
		t.Fatal(err)
	}
	u := n.event("a")
	if n.event("b") != nil || u["turnId"] != "t" || u["tokens"] != int64(240) || u["total"] != int64(12500) || u["input"] != int64(200) || u["cached"] != int64(100) || u["reasoning"] != int64(20) {
		t.Fatalf("bad usage %v", u)
	}
	n.Params.TokenUsage.ModelContextWindow = 0
	if n.event("a") != nil {
		t.Fatal("displayed unknown usage")
	}
}
