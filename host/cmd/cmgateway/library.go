package main

import (
	"fmt"
	"sort"
)

type resource struct {
	SkillScope string   `json:"skillScope,omitempty"`
	Version    string   `json:"version,omitempty"`
	ID         string   `json:"id"`
	Name       string   `json:"name"`
	Detail     string   `json:"detail"`
	Enabled    bool     `json:"enabled"`
	Options    []string `json:"options,omitempty"`
	Default    string   `json:"preferred,omitempty"`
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
		var out struct {
			Data []struct {
				ID, Model, DisplayName, Description, DefaultReasoningEffort string
				Hidden, IsDefault                                           bool
				SupportedReasoningEfforts                                   []struct{ ReasoningEffort string }
			}
		}
		if err := c.call("model/list", wire{"limit": 100}, &out); err != nil {
			return nil, err
		}
		for _, m := range out.Data {
			if m.Hidden {
				continue
			}
			if m.Model == "" {
				m.Model = m.ID
			}
			if m.DisplayName == "" {
				m.DisplayName = m.Model
			}
			v := resource{ID: m.Model, Name: m.DisplayName, Detail: m.Description, Enabled: m.IsDefault, Default: m.DefaultReasoningEffort}
			for _, o := range m.SupportedReasoningEfforts {
				v.Options = append(v.Options, o.ReasoningEffort)
			}
			list = append(list, v)
		}
	case "mcp":
		var out struct {
			Data []struct {
				Name  string
				Tools map[string]any
			}
		}
		if err := c.call("mcpServerStatus/list", wire{"detail": "toolsAndAuthOnly", "limit": 100}, &out); err != nil {
			return nil, err
		}
		for _, s := range out.Data {
			v := resource{ID: s.Name, Name: s.Name, Detail: fmt.Sprintf("%d 个工具", len(s.Tools)), Enabled: len(s.Tools) > 0}
			for key := range s.Tools {
				v.Options = append(v.Options, key)
			}
			sort.Strings(v.Options)
			list = append(list, v)
		}
	case "skills":
		return c.skillList("", false)
	case "plugins":
		var out struct {
			Marketplaces []struct {
				Plugins []struct {
					ID, Name, Version  string
					Enabled, Installed bool
					Interface          struct{ DisplayName, ShortDescription string }
				}
			}
		}
		if err := c.call("plugin/installed", wire{}, &out); err != nil {
			return nil, err
		}
		for _, market := range out.Marketplaces {
			for _, p := range market.Plugins {
				if !p.Installed {
					continue
				}
				if p.Interface.DisplayName != "" {
					p.Name = p.Interface.DisplayName
				}
				list = append(list, resource{ID: p.ID, Name: p.Name, Detail: p.Interface.ShortDescription, Enabled: p.Enabled})
			}
		}
	case "memory":
		var out struct {
			V2Ready               bool
			V2ConsolidatedThreads int
		}
		if err := c.call("memory/status", wire{}, &out); err != nil {
			return nil, err
		}
		list = append(list, resource{ID: "memory", Name: "全局记忆", Detail: fmt.Sprintf("已整合 %d 条对话", out.V2ConsolidatedThreads), Enabled: out.V2Ready})
	case "limits":
		var out struct {
			RateLimits struct{ Primary, Secondary *window }
		}
		if err := c.call("account/rateLimits/read", wire{}, &out); err != nil {
			return nil, err
		}
		return wire{"primary": out.RateLimits.Primary, "secondary": out.RateLimits.Secondary}, nil
	default:
		return nil, errInput
	}
	return list, nil
}
