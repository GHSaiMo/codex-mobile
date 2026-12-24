package main

type resource struct {
	Images     *bool          `json:"images,omitempty"`
	Speeds     []string       `json:"speeds,omitempty"`
	Memory     *memoryProfile `json:"memory,omitempty"`
	Plugin     *pluginInfo    `json:"plugin,omitempty"`
	Server     *mcpInventory  `json:"server,omitempty"`
	SkillScope string         `json:"skillScope,omitempty"`
	Version    string         `json:"version,omitempty"`
	ID         string         `json:"id"`
	Name       string         `json:"name"`
	Detail     string         `json:"detail"`
	Enabled    bool           `json:"enabled"`
	Options    []string       `json:"options,omitempty"`
	Default    string         `json:"preferred,omitempty"`
}
type window struct {
	Used     int   `json:"usedPercent"`
	Duration int   `json:"windowDurationMins"`
	Reset    int64 `json:"resetsAt"`
}

// Return only the fields the app renders. Avoid paths, credentials, full tools
// schemas, custom instructions and OAuth responses.
func (c *rpc) library(kind string) (any, error) {
	list := []resource{}
	switch kind {
	case "tasks":
		var out struct{ Data []threadSummary }
		if err := c.call("thread/list", wire{"limit": 100, "currentAccountOnly": true, "archived": false, "sortKey": "updated_at"}, &out); err != nil {
			return nil, err
		}
		for _, t := range out.Data {
			if t.Status.Type != "active" {
				continue
			}
			list = append(list, resource{ID: t.ID, Name: t.card(nil).Title, Enabled: true, Detail: t.Model})
		}
	case "models":
		return c.modelRows("")
	case "limits":
		return c.currentQuota()
	default:
		return nil, errInput
	}
	return list, nil
}
