package main

// A mode change is an explicit part of a new turn. No separate write to edit
// settings is required, and no instruction text is accepted from the phone.
type modeChange struct {
	From string `json:"from"`
	To   string `json:"to"`
}
type threadSettings struct {
	permissionSettings
	isFork            bool
	forkedFromID      string
	itemsRevision     string
	threadStatus      string
	ModelProvider     string
	ServiceTier       string
	Model             string
	ReasoningEffort   string
	CollaborationMode struct {
		Mode     string
		Settings struct {
			Model  string
			Effort string `json:"reasoning_effort"`
		}
	}
}

func validMode(m string) bool { return m == "default" || m == "plan" }
func (s threadSettings) visible() wire {
	mode := s.CollaborationMode.Mode
	if !validMode(mode) {
		mode = ""
	}
	values := wire{"mode": mode, "model": s.Model, "effort": s.ReasoningEffort}
	if permission := s.currentPermission(); permission != "" {
		values["permission"] = permission
	}
	switch s.ServiceTier {
	case "priority", "ultrafast", "default":
		values["speed"] = s.ServiceTier
	}
	return values
}
func (c *rpc) supportsModes() bool {
	var catalog struct{ Data []struct{ Mode string } }
	if c.call("collaborationMode/list", wire{}, &catalog) != nil {
		return false
	}
	var plan, normal bool
	for _, v := range catalog.Data {
		switch v.Mode {
		case "plan":
			plan = true
		case "default":
			normal = true
		}
	}
	return plan && normal
}
func (c *rpc) resumeSettings(tid string) (threadSettings, error) {
	var res struct {
		Thread struct {
			ID, ForkedFromID string
			Status           struct {
				Type string
			}
		}
		ItemsRevision string `json:"itemsRevision"`
		threadSettings
	}
	if err := c.call("thread/resume", wire{"threadId": tid, "excludeTurns": true}, &res); err != nil {
		return threadSettings{}, err
	}
	if res.Thread.ID != tid {
		return threadSettings{}, errChanged
	}
	res.status = res.Thread.Status.Type
	res.isFork = res.Thread.ForkedFromID != ""
	res.forkedFromID = res.Thread.ForkedFromID
	res.itemsRevision = res.ItemsRevision
	res.threadStatus = res.Thread.Status.Type
	return res.threadSettings, nil
}
func (a action) modeParams(s threadSettings) (wire, error) {
	if a.Mode == nil || a.Kind != "start" || !validMode(a.Mode.To) || !validMode(a.Mode.From) || a.Mode.To == a.Mode.From {
		return nil, errInput
	}
	if s.CollaborationMode.Mode != a.Mode.From {
		return nil, errChanged
	}
	model, effort := s.Model, s.ReasoningEffort
	if model == "" {
		model = s.CollaborationMode.Settings.Model
	}
	if effort == "" {
		effort = s.CollaborationMode.Settings.Effort
	}
	if a.Model != "" {
		model = a.Model
		effort = ""
	}
	if a.Effort != "" {
		effort = a.Effort
	}
	if model == "" {
		return nil, errChanged
	}
	settings := wire{"model": model, "reasoning_effort": nil, "developer_instructions": nil}
	if effort != "" {
		settings["reasoning_effort"] = effort
	}
	return wire{"mode": a.Mode.To, "settings": settings}, nil
}

type planStep struct {
	Step   string `json:"step"`
	Status string `json:"status"`
}

func planEvent(id string, steps []planStep) wire {
	if id == "" || len(steps) > 100 || steps == nil {
		return nil
	}
	for _, step := range steps {
		if step.Status != "completed" && step.Status != "inProgress" && step.Status != "pending" {
			return nil
		}
		if !printable(step.Step) {
			return nil
		}
	}
	return wire{"kind": "plan", "turnId": id, "steps": steps}
}
