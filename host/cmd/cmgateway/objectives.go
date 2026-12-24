package main

import (
	"encoding/json"
	"slices"
	"strings"
)

type goalChange struct {
	Operation string `json:"operation"`
	Version   string `json:"version"`
	Objective string `json:"objective,omitempty"`
	Budget    *int64 `json:"budget,omitempty"`
}

func goalVersion(g *objective) string {
	// Usage counters can change while someone is reading a running goal. Only
	// changes to the actual instructions, budget or state invalidate the view.
	if g == nil {
		return digest([]byte("unset"))
	}
	data, _ := json.Marshal([]any{g.CreatedAt, g.Objective, g.Status, g.TokenBudget})
	return digest(data)
}
func (m goalChange) valid() bool {
	if len(m.Version) != 64 {
		return false
	}
	switch m.Operation {
	case "save":
		return strings.TrimSpace(m.Objective) != "" && len(m.Objective) <= 16000 && (m.Budget == nil || *m.Budget > 0)
	case "activate", "pause", "clear":
		return m.Objective == "" && m.Budget == nil
	}
	return false
}
func editableGoal(status string) bool {
	return slices.Contains([]string{"paused", "blocked", "budgetLimited", "usageLimited"}, status)
}
func (m goalChange) parameters(thread string, current *objective) (wire, error) {
	if !m.valid() {
		return nil, errInput
	}
	if goalVersion(current) != m.Version {
		return nil, errChanged
	}
	params := wire{"threadId": thread, "origin": "user"}
	if m.Operation == "save" {
		if current != nil && !editableGoal(current.Status) {
			return nil, errChanged
		}
		params["objective"] = strings.TrimSpace(m.Objective)
		params["status"] = "paused"
		params["tokenBudget"] = m.Budget
		return params, nil
	}
	if current == nil {
		return nil, errChanged
	}
	switch m.Operation {
	case "activate":
		if !editableGoal(current.Status) || (current.TokenBudget != nil && current.TokensUsed >= *current.TokenBudget) {
			return nil, errChanged
		}
		params["status"] = "active"
	case "pause":
		if current.Status != "active" {
			return nil, errChanged
		}
		params["status"] = "paused"
	case "clear":
		if !editableGoal(current.Status) && current.Status != "complete" {
			return nil, errChanged
		}
	}
	return params, nil
}

func (g *gateway) updateObjective(c *rpc, device string, a access, req action) (response, error) {
	var none response
	if !a.Goals || !a.permits(req.Thread) || req.Goal == nil {
		return none, errDenied
	}
	current, err := c.goal(req.Thread)
	if err != nil {
		return none, err
	}
	params, err := req.Goal.parameters(req.Thread, current)
	if err != nil {
		return none, err
	}
	if err := g.checkOwner(c, device, a); err != nil {
		return none, err
	}
	defer g.invalidate()
	if req.Goal.Operation == "clear" {
		var reply struct{ Cleared bool }
		if err := c.call("thread/goal/clear", params, &reply); err != nil {
			return none, err
		}
		if !reply.Cleared {
			return none, errChanged
		}
	} else {
		var reply struct {
			Goal struct {
				ThreadID, Status, Objective string
				TokenBudget                 *int64
			}
		}
		if err := c.call("thread/goal/set", params, &reply); err != nil {
			return none, err
		}
		if reply.Goal.ThreadID != req.Thread {
			return none, errChanged
		}
		if req.Goal.Operation == "save" {
			// A budget-limited goal can keep its status until the user explicitly restarts it.
			b, got := req.Goal.Budget, reply.Goal.TokenBudget
			if !editableGoal(reply.Goal.Status) || reply.Goal.Objective != params["objective"] || (b == nil) != (got == nil) || (b != nil && *b != *got) {
				return none, errChanged
			}
		} else if reply.Goal.Status != params["status"] {
			return none, errChanged
		}
	}
	return response{Thread: req.Thread}, nil
}
