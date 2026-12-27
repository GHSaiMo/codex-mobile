package main

import (
	"errors"
	"regexp"
	"strings"
)

type registration struct {
	Command, URL string
	Enabled      *bool
	Required     bool
	Environment  string `json:"environment_id"`
}
type mcpConfig struct {
	Servers map[string]registration `json:"mcp_servers"`
}
type mcpSettings struct {
	Config mcpConfig
	Layers []struct {
		Name    struct{ Type string }
		Config  mcpConfig
		Version string
	}
}

func (c *rpc) serverSettings() (mcpSettings, error) {
	var result mcpSettings
	err := c.call("config/read", wire{"includeLayers": true, "excludeOrigins": true}, &result)
	return result, err
}

var personalMCPName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_-]{0,95}$`)

// A runtime registration by itself never grants a write. Match a single,
// local user-owned definition against the effective config. Leave desktop
// integrations, required services and layered entries under desktop control.
func (s *mcpSettings) personal(name string) (version string, enabled bool) {
	lower := strings.ToLower(name)
	if !personalMCPName.MatchString(name) || lower == "codex" || strings.HasPrefix(lower, "codex_") || strings.HasPrefix(lower, "plugin_") || lower == "cua_repl" || lower == "node_repl" {
		return "", false
	}
	effective, ok := s.Config.Servers[name]
	if !ok || effective.Enabled == nil || effective.Required || effective.Environment != "local" {
		return "", false
	}
	var user registration
	for _, l := range s.Layers {
		item, has := l.Config.Servers[name]
		if l.Name.Type != "user" {
			if has {
				return "", false
			}
			continue
		}
		if !has || version != "" || l.Version == "" {
			return "", false
		}
		user = item
		version = l.Version
	}
	if version == "" || user.Required || user.Environment != "" && user.Environment != "local" || (user.URL == "") == (user.Command == "") || user.Command != effective.Command || user.URL != effective.URL || user.Enabled != nil && *user.Enabled != *effective.Enabled {
		return "", false
	}
	return version, *effective.Enabled
}

func (s *mcpSettings) annotate(list []resource, thread string) {
	names := map[string]int{}
	for _, v := range list {
		names[v.Name]++
	}
	for i := range list {
		item := &list[i]
		if names[item.Name] != 1 || item.Server == nil || item.Server.ambiguous {
			continue
		}
		// Hosts may identify the default environment as "local" or omit it.
		if item.ID != digest([]byte(item.Name+"\x00")) && item.ID != digest([]byte(item.Name+"\x00local")) {
			continue
		}
		version, enabled := s.personal(item.Name)
		if version == "" {
			continue
		}
		state := "off"
		if enabled {
			state = "on"
		}
		item.Server.Configured = &enabled
		item.Version = digest([]byte(strings.Join([]string{"mcp", version, thread, item.ID, state}, "\x00")))
	}
}

func (c *rpc) mcpBoard(thread string, grant access) ([]resource, mcpSettings, error) {
	var settings mcpSettings
	if grant.Scope != "*" || grant.Account == "" {
		return nil, settings, errDenied
	}
	list, err := c.mcpList(thread, grant.MCPDetails)
	if err != nil || !grant.MCPAdmin {
		return list, settings, err
	}
	settings, err = c.serverSettings()
	if err == nil {
		settings.annotate(list, thread)
	}
	// Servers without layered configuration support remain browsable.
	return list, settings, nil
}

func (a action) mcpChange() bool { return a.Kind == "enableMCP" || a.Kind == "disableMCP" }

func (g *gateway) updateMCP(c *rpc, device string, grant access, req action) (response, error) {
	var receipt response
	if !grant.MCPAdmin || !req.mcpChange() {
		return receipt, errDenied
	}
	list, settings, err := c.mcpBoard(req.Thread, grant)
	if err != nil {
		return receipt, err
	}
	for _, item := range list {
		if item.ID != req.Entry || item.Version == "" || item.Version != req.Version || item.Server.Configured == nil {
			continue
		}
		version, before := settings.personal(item.Name)
		enabled := req.Kind == "enableMCP"
		if version == "" || enabled == before {
			return receipt, errChanged
		}
		if c.accountKey() != grant.Account || req.Thread != "" && !c.visible(req.Thread) || g.accessFor(device, grant.Account) != grant {
			return receipt, errDenied
		}
		saved, err := c.writePreference(`mcp_servers."`+item.Name+`".enabled`, &enabled, version)
		if err != nil {
			return receipt, err
		}
		after, err := c.serverSettings()
		if err != nil {
			return receipt, err
		}
		observed, now := after.personal(item.Name)
		if saved != observed || now != enabled {
			return receipt, errors.New("MCP preference not confirmed")
		}
		receipt.Thread = req.Thread
		return receipt, nil
	}
	return receipt, errChanged
}

// Reload MCP server configurations via Codex App Server. Requires full scope
// and MCPAdmin. Per Codex ClientRequest schema, config/mcpServer/reload takes
// null params.
func (g *gateway) reloadMCP(c *rpc, device string, grant access, req action) (response, error) {
	var receipt response
	if grant.Scope != "*" || !grant.MCPAdmin {
		return receipt, errDenied
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return receipt, err
	}
	if err := c.call("config/mcpServer/reload", nil, nil); err != nil {
		return receipt, err
	}
	receipt.Thread = req.Thread
	return receipt, nil
}
