package main

import (
	"slices"
	"strings"
)

// The service can silently fall back to standard speed for an unadvertised
// tier. Pin the intended model even when the desktop's choice is inherited.
type turnSpeed struct {
	Model string `json:"model"`
	Tier  string `json:"tier"`
}

func (a action) validateSpeed() error {
	if a.Speed == nil {
		return nil
	}
	switch a.Kind {
	case "start":
	case "create", "standalone":
		if a.Model == "" {
			return errInput
		}
	default:
		return errInput
	}
	if !modelName(a.Speed.Model) || (a.Model != "" && a.Model != a.Speed.Model) {
		return errInput
	}
	switch a.Speed.Tier {
	case "priority", "ultrafast", "default":
		return nil
	default:
		return errInput
	}
}

func modelName(id string) bool {
	return len(id) <= 150 && printable(id) && strings.TrimSpace(id) == id && !strings.ContainsAny(id, "\n\t")
}

type catalogModel struct {
	ID, Model, DisplayName, Description, DefaultReasoningEffort string
	Hidden, IsDefault                                           bool
	SupportedReasoningEfforts                                   []struct{ ReasoningEffort string }
	InputModalities                                             []string
	ServiceTiers                                                []struct{ ID string }
}

type speedRules struct {
	SupportsIndependentSpeedModes bool
	Requirements                  struct{ FeatureRequirements map[string]bool }
}

func (r speedRules) allowed(tier string) bool {
	if !r.SupportsIndependentSpeedModes {
		return false
	}
	key := ""
	switch tier {
	case "priority":
		key = "fast_mode"
	case "ultrafast":
		key = "ultrafast_mode"
	default:
		return false
	}
	enabled, ok := r.Requirements.FeatureRequirements[key]
	return !ok || enabled
}
func effortName(name string) bool {
	switch name {
	case "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "persistent":
		return true
	}
	return false
}

func (m catalogModel) row(r speedRules) (resource, bool) {
	if m.Model == "" {
		m.Model = m.ID
	}
	if m.Hidden || !modelName(m.Model) {
		return resource{}, false
	}
	if !printable(m.DisplayName) {
		m.DisplayName = m.Model
	}
	if !printable(m.Description) {
		m.Description = ""
	}
	v := resource{ID: m.Model, Name: m.DisplayName, Detail: m.Description, Enabled: m.IsDefault}
	for _, opt := range m.SupportedReasoningEfforts {
		if name := opt.ReasoningEffort; effortName(name) && !slices.Contains(v.Options, name) {
			v.Options = append(v.Options, name)
		}
	}
	if def := m.DefaultReasoningEffort; effortName(def) && (len(v.Options) == 0 || slices.Contains(v.Options, def)) {
		v.Default = def
	}
	if m.InputModalities != nil {
		images := slices.Contains(m.InputModalities, "image")
		v.Images = &images
	}
	for _, tier := range m.ServiceTiers {
		if r.allowed(tier.ID) && !slices.Contains(v.Speeds, tier.ID) {
			v.Speeds = append(v.Speeds, tier.ID)
		}
	}
	return v, true
}

func (c *rpc) modelRows(provider string) ([]resource, error) {
	return catalogRows(c.call, provider)
}

func catalogRows(call func(string, any, any) error, provider string) ([]resource, error) {
	rows := []resource{}
	ids := map[string]bool{}
	cursors := map[string]bool{}
	params := wire{"limit": 100}
	if provider != "" {
		params["modelProvider"] = provider
	}
	var policy speedRules
	checked := false
	for page := 0; page < 8; page++ {
		var out struct {
			Data       []catalogModel
			NextCursor string
		}
		if err := call("model/list", params, &out); err != nil {
			return nil, err
		}
		if len(out.Data) > 100 {
			return nil, errChanged
		}
		for _, m := range out.Data {
			if !checked && !m.Hidden && len(m.ServiceTiers) > 0 {
				checked = true
				if call("configRequirements/read", nil, &policy) != nil {
					policy = speedRules{}
				}
			}
			row, ok := m.row(policy)
			if !ok || ids[row.ID] {
				continue
			}
			ids[row.ID] = true
			rows = append(rows, row)
		}
		next := out.NextCursor
		if next == "" {
			return rows, nil
		}
		if len(next) > 4096 || cursors[next] {
			return nil, errChanged
		}
		cursors[next] = true
		params["cursor"] = next
	}
	return nil, errChanged
}
func (a action) checkCapabilities(rows []resource, model string) error {
	if a.Speed != nil && a.Speed.Model != model {
		return errModelUnavailable
	}
	for _, row := range rows {
		if row.ID != model {
			continue
		}
		if a.Effort != "" && row.Default != a.Effort && !slices.Contains(row.Options, a.Effort) {
			return errModelUnavailable
		}
		if len(a.Images) > 0 && row.Images != nil && !*row.Images {
			return errModelUnavailable
		}
		if a.Speed != nil && (len(row.Speeds) == 0 || (a.Speed.Tier != "default" && !slices.Contains(row.Speeds, a.Speed.Tier))) {
			return errModelUnavailable
		}
		return nil
	}
	return errModelUnavailable
}

func (a action) modelForCheck(settings threadSettings) (string, bool) {
	model := a.Model
	if model == "" {
		model = settings.Model
		if model == "" {
			model = settings.CollaborationMode.Settings.Model
		}
	}
	// A photo can be sent to an inherited model, including by a client
	// without catalog access. Don't guess a model for an unstarted draft.
	return model, a.Model != "" || a.Effort != "" || a.Speed != nil || (len(a.Images) > 0 && model != "")
}

func (c *rpc) checkModel(a action, settings threadSettings) error {
	model, check := a.modelForCheck(settings)
	if !check {
		return nil
	}
	rows, err := c.modelRows(settings.ModelProvider)
	if err != nil {
		return err
	}
	return a.checkCapabilities(rows, model)
}
