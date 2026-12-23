package main

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"
)

// The App Server inventory also contains URLs, resources, authentication
// metadata and errors. Decode only the fields used by the board.
type mcpStatus struct {
	Name, EnvironmentID, RuntimeStatus string
	ServerInfo                         struct{ Version string }
	Tools                              map[string]json.RawMessage
}

type mcpInventory struct {
	Configured *bool `json:"configured,omitempty"`
	ambiguous  bool
	State      string        `json:"state"`
	Release    string        `json:"release,omitempty"`
	Tools      []toolSummary `json:"tools,omitempty"`
}
type toolSummary struct {
	Name        string      `json:"name"`
	Description string      `json:"description"`
	Parameters  []parameter `json:"parameters"`
	Limited     bool        `json:"limited"`
}
type parameter struct {
	Name     string `json:"name"`
	Type     string `json:"type"`
	Required bool   `json:"required"`
}

func toolInfo(name string, raw json.RawMessage) toolSummary {
	tool := toolSummary{Name: name, Parameters: []parameter{}}
	var data struct {
		Description string
		InputSchema struct {
			Properties map[string]json.RawMessage
			Required   []string
		}
	}
	if json.Unmarshal(raw, &data) != nil {
		tool.Limited = true
		return tool
	}
	text := strings.TrimSpace(data.Description)
	if r := []rune(text); len(r) > 600 {
		text = string(r[:600]) + "…"
	}
	tool.Description = text
	schema := data.InputSchema
	if schema.Properties == nil {
		tool.Limited = true
	}
	required := map[string]bool{}
	for _, key := range schema.Required {
		required[key] = true
	}
	for key, p := range schema.Properties {
		if key == "" || len(key) > 128 {
			tool.Limited = true
			continue
		}
		var meta struct{ Type string }
		if json.Unmarshal(p, &meta) != nil {
			meta.Type = ""
		}
		switch meta.Type {
		case "string", "integer", "boolean", "number", "array", "object", "null":
		default:
			meta.Type = ""
		}
		tool.Parameters = append(tool.Parameters, parameter{Name: key, Type: meta.Type, Required: required[key]})
	}
	sort.Slice(tool.Parameters, func(i, j int) bool {
		x, y := tool.Parameters[i], tool.Parameters[j]
		if x.Required != y.Required {
			return x.Required
		}
		return x.Name < y.Name
	})
	if len(tool.Parameters) > 40 {
		tool.Limited = true
		tool.Parameters = tool.Parameters[:40]
	}
	return tool
}
func (s mcpStatus) entry(details bool) resource {
	server := &mcpInventory{State: "unknown"}
	switch s.RuntimeStatus {
	case "notStarted", "starting", "connected", "authenticationRequired", "failed", "cancelled", "disabled":
		server.State = s.RuntimeStatus
	}
	if details && len(s.ServerInfo.Version) < 64 {
		server.Release = s.ServerInfo.Version
	}
	v := resource{ID: digest([]byte(s.Name + "\x00" + s.EnvironmentID)), Name: s.Name, Detail: fmt.Sprintf("%d 个工具", len(s.Tools)), Enabled: len(s.Tools) > 0, Server: server}
	for key := range s.Tools {
		v.Options = append(v.Options, key)
	}
	sort.Strings(v.Options)
	if details {
		for _, key := range v.Options {
			server.Tools = append(server.Tools, toolInfo(key, s.Tools[key]))
		}
	}
	return v
}

func (c *rpc) mcpList(thread string, details bool) ([]resource, error) {
	params := wire{"detail": "toolsAndAuthOnly", "limit": 100}
	if thread != "" {
		params["threadId"] = thread
	}
	list := []resource{}
	seen := map[string]int{}
	// Fail a repeating or excessive page sequence rather than presenting a
	// partial inventory as the complete list.
	for page := 0; page < 10; page++ {
		var out struct {
			Data       []mcpStatus
			NextCursor string
		}
		if err := c.call("mcpServerStatus/list", params, &out); err != nil {
			return nil, err
		}
		for _, s := range out.Data {
			if s.Name == "" {
				continue
			}
			item := s.entry(details)
			if index, ok := seen[item.ID]; ok {
				list[index].Server.ambiguous = true
			} else {
				seen[item.ID] = len(list)
				list = append(list, item)
			}
		}
		if out.NextCursor == "" {
			return list, nil
		}
		if params["cursor"] == out.NextCursor {
			return nil, errChanged
		}
		params["cursor"] = out.NextCursor
	}
	return nil, errChanged
}
