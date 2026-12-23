package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestCollaborationMode(t *testing.T) {
	a := action{Kind: "start", Text: "draft", Thread: "chat", RequestID: random(16), Mode: &modeChange{From: "default", To: "plan"}}
	s := threadSettings{Model: "current", ReasoningEffort: "medium"}
	s.CollaborationMode.Mode = "default"
	m, err := a.modeParams(s)
	if a.validate() != nil || err != nil || m["mode"] != "plan" || m["settings"].(wire)["model"] != "current" || m["settings"].(wire)["reasoning_effort"] != "medium" {
		t.Fatal(m, err)
	}
	a.Model = "other"
	a.Effort = "high"
	m, err = a.modeParams(s)
	if err != nil || m["settings"].(wire)["model"] != "other" || m["settings"].(wire)["reasoning_effort"] != "high" {
		t.Fatal(m, err)
	}
	s.CollaborationMode.Mode = "plan"
	if _, err = a.modeParams(s); err != errChanged {
		t.Fatal("stale mode")
	}
	a.Kind = "steer"
	a.Turn = "t"
	a.Model = ""
	a.Effort = ""
	if a.validate() != errInput {
		t.Fatal("mode during steer")
	}
	a.Kind = "start"
	a.Mode.To = "custom"
	if a.validate() != errInput {
		t.Fatal("unknown mode")
	}
}
func TestPlanAndSettingsEvents(t *testing.T) {
	var n notification
	if json.Unmarshal([]byte(`{"method":"thread/settings/updated","params":{"threadId":"chat","threadSettings":{"model":"selected","cwd":"/private","collaborationMode":{"mode":"plan","settings":{"developer_instructions":"private"}}}}}`), &n) != nil {
		t.Fatal("decode")
	}
	encoded, _ := json.Marshal(n.event("chat"))
	if strings.Contains(string(encoded), "private") || !strings.Contains(string(encoded), `"mode":"plan"`) || n.event("other") != nil {
		t.Fatal(string(encoded))
	}
	if json.Unmarshal([]byte(`{"method":"turn/plan/updated","params":{"threadId":"chat","turnId":"t","plan":[{"step":"Read","status":"completed"},{"step":"Write","status":"inProgress"},{"step":"Verify","status":"pending"}]}}`), &n) != nil {
		t.Fatal("decode plan")
	}
	evt := n.event("chat")
	if evt["kind"] != "plan" || len(evt["steps"].([]planStep)) != 3 || n.event("other") != nil {
		t.Fatal(evt)
	}
	n.Params.Plan[0].Status = "unknown"
	if n.event("chat") != nil {
		t.Fatal("unknown status")
	}
}
