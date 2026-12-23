package main

import (
	"fmt"
	"strings"
	"time"
)

// Send only a proposal for review on the desktop. This endpoint accepts no
// free-form RRULEs, MCP methods, target threads, metadata or arbitrary tools.
type suggestion struct {
	Name      string `json:"name"`
	Frequency string `json:"frequency"`
	Hour      int    `json:"hour"`
	Minute    int    `json:"minute"`
	Weekday   int    `json:"weekday"`
	Interval  int    `json:"interval"`
}

func (s suggestion) rule() string {
	if s.Hour < 0 || s.Hour > 23 || s.Minute < 0 || s.Minute > 59 || s.Weekday < 1 || s.Weekday > 7 || s.Interval < 1 || s.Interval > 24 {
		return ""
	}
	var days string
	switch s.Frequency {
	case "hourly":
		return fmt.Sprintf("FREQ=HOURLY;INTERVAL=%d;BYMINUTE=%d", s.Interval, s.Minute)
	case "daily":
		days = "MO,TU,WE,TH,FR,SA,SU"
	case "weekdays":
		days = "MO,TU,WE,TH,FR"
	case "weekly":
		days = []string{"MO", "TU", "WE", "TH", "FR", "SA", "SU"}[s.Weekday-1]
	default:
		return ""
	}
	return fmt.Sprintf("FREQ=WEEKLY;BYDAY=%s;BYHOUR=%d;BYMINUTE=%d", days, s.Hour, s.Minute)
}
func (s suggestion) proposal(prompt string) wire {
	return wire{"mode": "suggested_create", "name": strings.TrimSpace(s.Name), "kind": "heartbeat", "destination": "thread", "prompt": prompt, "rrule": s.rule(), "status": "PAUSED"}
}
func (c *rpc) supportsSuggestion() bool {
	var result struct {
		Data []struct {
			Name  string
			Tools map[string]struct{ InputSchema any }
		}
	}
	if c.call("mcpServerStatus/list", wire{"detail": "toolsAndAuthOnly", "limit": 100}, &result) != nil {
		return false
	}
	for _, s := range result.Data {
		if s.Name != "codex_app" {
			continue
		}
		info, ok := s.Tools["automation_update"]
		return ok && schemaOption(info.InputSchema, "suggested_create") && schemaOption(info.InputSchema, "heartbeat")
	}
	return false
}
func schemaOption(v any, option string) bool {
	switch val := v.(type) {
	case map[string]any:
		if val["const"] == option {
			return true
		}
		if enums, ok := val["enum"].([]any); ok {
			for _, e := range enums {
				if e == option {
					return true
				}
			}
		}
		for _, sub := range val {
			if schemaOption(sub, option) {
				return true
			}
		}
	case []any:
		for _, sub := range val {
			if schemaOption(sub, option) {
				return true
			}
		}
	}
	return false
}
func (g *gateway) propose(c *rpc, device string, grant access, req action) (response, error) {
	var r response
	if grant.Scope != "*" || !c.supportsSuggestion() {
		return r, errDenied
	}
	if g.access(device) != grant {
		return r, errDenied
	}
	var result struct {
		IsError bool
		Content []struct{ Type, Text string }
	}
	params := wire{"threadId": req.Thread, "server": "codex_app", "tool": "automation_update", "arguments": req.Schedule.proposal(req.Text)}
	if err := c.call("mcpServer/tool/call", params, &result); err != nil {
		return r, err
	}
	if result.IsError || len(result.Content) == 0 {
		return r, errChanged
	}
	r.Thread = req.Thread
	return r, nil
}
func (c *rpc) scheduling() (wire, error) {
	return wire{"available": c.supportsSuggestion(), "zone": time.Now().Location().String(), "offset": zoneOffset(time.Now())}, nil
}
func zoneOffset(t time.Time) int { _, offset := t.Zone(); return offset }
