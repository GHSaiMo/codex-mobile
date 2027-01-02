package main

import (
	"errors"
	"strconv"
	"strings"
	"time"
)

// Read only schedules the native editor can represent. Never round an
// anchored, timezone-specific, or multi-time recurrence to a simpler one.
func (h heartbeat) timing() *suggestion {
	s := suggestion{Name: h.Name, Weekday: 1, Interval: 1}
	fields := map[string]string{}
	for _, pair := range strings.Split(strings.TrimPrefix(h.Rule, "RRULE:"), ";") {
		k, v, ok := strings.Cut(pair, "=")
		if !ok || v == "" || fields[k] != "" {
			return nil
		}
		switch k {
		case "FREQ", "BYHOUR", "BYMINUTE", "BYDAY", "INTERVAL":
		default:
			return nil
		}
		fields[k] = v
	}
	number := func(k string, def int) int {
		v, ok := fields[k]
		if !ok {
			return def
		}
		for _, r := range v {
			if r < '0' || r > '9' {
				return -1
			}
		}
		n, err := strconv.Atoi(v)
		if err != nil {
			return -1
		}
		return n
	}
	s.Hour = number("BYHOUR", -1)
	s.Minute = number("BYMINUTE", -1)
	s.Interval = number("INTERVAL", 1)
	if s.Interval < 1 {
		return nil
	}
	switch fields["FREQ"] {
	case "MINUTELY":
		if fields["BYMINUTE"] != "" || fields["BYHOUR"] != "" || fields["BYDAY"] != "" {
			return nil
		}
		s.Frequency = "minutes"
		s.Minute = 0
		s.Hour = 0
	case "HOURLY":
		if fields["BYHOUR"] != "" || fields["BYDAY"] != "" {
			return nil
		}
		s.Frequency = "hourly"
		s.Hour = 0
	case "DAILY":
		if s.Interval != 1 || fields["BYDAY"] != "" {
			return nil
		}
		s.Frequency = "daily"
	case "WEEKLY":
		if s.Interval != 1 {
			return nil
		}
		switch fields["BYDAY"] {
		case "MO,TU,WE,TH,FR":
			s.Frequency = "weekdays"
		case "MO,TU,WE,TH,FR,SA,SU":
			s.Frequency = "daily"
		default:
			for i, day := range []string{"MO", "TU", "WE", "TH", "FR", "SA", "SU"} {
				if fields["BYDAY"] == day {
					s.Frequency = "weekly"
					s.Weekday = i + 1
				}
			}
		}
	default:
		return nil
	}
	if s.rule() == "" {
		return nil
	}
	return &s
}

func (a action) scheduleChange() bool {
	switch a.Kind {
	case "createSchedule", "pauseSchedule", "resumeSchedule", "editSchedule", "muteSchedule", "unmuteSchedule":
		return true
	}
	return false
}
func (a action) validateSchedule() error {
	if a.Thread == "" || a.Project != "" || a.Turn != "" || a.Model != "" || a.Effort != "" || a.Goal != nil || a.Reply != nil || a.Mode != nil || len(a.Skills) > 0 || len(a.Images) > 0 {
		return errInput
	}
	if a.Kind == "createSchedule" || a.Kind == "schedule" {
		if a.Entry != "" || a.Version != "" {
			return errInput
		}
	} else if len(a.Entry) != 64 || len(a.Version) != 64 {
		return errInput
	}
	switch a.Kind {
	case "createSchedule", "schedule", "editSchedule":
		if a.Schedule == nil || a.Schedule.rule() == "" || strings.TrimSpace(a.Schedule.Name) == "" || len(a.Schedule.Name) > 160 || strings.TrimSpace(a.Text) == "" || len(a.Text) > 16000 {
			return errInput
		}
	default:
		if !a.scheduleChange() || a.Text != "" || a.Schedule != nil {
			return errInput
		}
	}
	return nil
}

func desiredSchedule(req action, rows []heartbeat) (heartbeat, wire, error) {
	var h heartbeat
	if req.Kind == "createSchedule" {
		h = heartbeat{Kind: "heartbeat", Thread: req.Thread, Name: strings.TrimSpace(req.Schedule.Name), Prompt: req.Text, Rule: req.Schedule.rule(), Status: "PAUSED"}
		for _, v := range rows {
			if v.Thread == req.Thread && v.Name == h.Name {
				return h, nil, errChanged
			}
		}
	} else {
		for _, v := range rows {
			if v.Thread == req.Thread && v.key == req.Entry && v.revision == req.Version {
				h = v
				break
			}
		}
		if h.ID == "" || !h.editable() {
			return h, nil, errChanged
		}
	}
	args := wire{"kind": "heartbeat", "mode": "update", "destination": "thread", "id": h.ID}
	switch req.Kind {
	case "createSchedule":
		args["mode"] = "create"
		delete(args, "id")
	case "pauseSchedule":
		if h.Status != "ACTIVE" {
			return h, nil, errChanged
		}
		h.Status = "PAUSED"
	case "resumeSchedule":
		if h.Status != "PAUSED" {
			return h, nil, errChanged
		}
		h.Status = "ACTIVE"
	case "muteSchedule":
		if h.Notification != "" {
			return h, nil, errChanged
		}
		h.Notification = "failed_runs_only"
		args["notificationPolicy"] = h.Notification
	case "unmuteSchedule":
		if h.Notification != "failed_runs_only" {
			return h, nil, errChanged
		}
		h.Notification = ""
		args["notificationPolicy"] = nil
	case "editSchedule":
		h.Name = strings.TrimSpace(req.Schedule.Name)
		h.Prompt = req.Text
		if h.timing().rule() != req.Schedule.rule() {
			h.Rule = req.Schedule.rule()
		}
	default:
		return h, nil, errInput
	}
	args["name"] = h.Name
	args["prompt"] = h.Prompt
	args["status"] = h.Status
	args["rrule"] = h.Rule
	return h, args, nil
}

func (want heartbeat) confirmed(rows []heartbeat) bool {
	count := 0
	for _, h := range rows {
		if want.ID != "" && h.ID != want.ID {
			continue
		}
		if h.Thread == want.Thread && h.Name == want.Name && h.Prompt == want.Prompt && h.Status == want.Status && h.Notification == want.Notification && h.timing() != nil && h.timing().rule() == want.timing().rule() {
			count++
		}
	}
	return count == 1
}

func (g *gateway) updateSchedule(c *rpc, device string, grant access, req action) (response, error) {
	var none response
	op := c.scheduleSupport(req.Thread)
	create := req.Kind == "createSchedule"
	if create && !op.create || !create && !op.update {
		return none, errChanged
	}
	home, err := g.automationHome(c)
	if err != nil {
		return none, err
	}
	if c.accountKey() != grant.Account || !c.visible(req.Thread) {
		return none, errDenied
	}
	rows, partial, err := localHeartbeats(home)
	if err != nil {
		return none, err
	}
	if partial && create {
		return none, errChanged
	}
	h, args, err := desiredSchedule(req, rows)
	if err != nil {
		return none, err
	}
	if g.accessFor(device, grant.Account) != grant {
		return none, errDenied
	}
	var reply struct {
		IsError bool
		Content []struct{ Type string }
	}
	if err := c.call("mcpServer/tool/call", wire{"threadId": req.Thread, "tool": "automation_update", "server": "codex_app", "arguments": args}, &reply); err != nil {
		return none, err
	}
	if reply.IsError {
		return none, errors.New("schedule write not confirmed")
	}
	// A transport success, a text directive or a suggested card alone does
	// not prove a task was changed. Never retry the write to disambiguate.
	for i := 0; i < 7; i++ {
		if i > 0 {
			time.Sleep(140 * time.Millisecond)
		}
		if g.accessFor(device, grant.Account) != grant {
			return none, errDenied
		}
		next, _, err := localHeartbeats(home)
		if err == nil && h.confirmed(next) {
			return response{Thread: req.Thread}, nil
		}
	}
	return none, errors.New("schedule write not confirmed")
}
