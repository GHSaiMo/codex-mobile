package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func sampleRegistration(t *testing.T, name string) mcpSettings {
	t.Helper()
	var s mcpSettings
	b, _ := json.Marshal(wire{
		"config": wire{"mcp_servers": wire{name: wire{"environment_id": "local", "enabled": true, "command": "private-program", "args": []string{"private-arg"}}}},
		"layers": []wire{
			{"name": wire{"type": "user"}, "version": "private-version", "config": wire{"mcp_servers": wire{name: wire{"command": "private-program", "env": wire{"secret": "private-env"}}}}},
			{"name": wire{"type": "system"}, "config": wire{}},
		},
	})
	if err := json.Unmarshal(b, &s); err != nil {
		t.Fatal(err)
	}
	return s
}

func TestMCPConfigurationBoundary(t *testing.T) {
	const name = "release_qa"
	enabled := false
	s := sampleRegistration(t, name)
	item := mcpStatus{Name: name}
	list := []resource{item.entry(false)}
	s.annotate(list, "one")
	r := list[0]
	if len(r.Version) != 64 || r.Server.Configured == nil || !*r.Server.Configured || r.Server.State != "unknown" || r.Enabled {
		t.Fatal("configured state confused with runtime inventory")
	}
	data, _ := json.Marshal(r)
	if strings.Contains(string(data), "private-") {
		t.Fatal("configuration exposed")
	}
	other := []resource{item.entry(false)}
	s.annotate(other, "two")
	if other[0].Version == r.Version {
		t.Fatal("revision transferable between chats")
	}
	s.Layers[0].Version = "changed"
	s.annotate(other, "one")
	if other[0].Version == r.Version {
		t.Fatal("revision ignored edits")
	}
	for _, bad := range []string{"x.y", `x".a`, "codex_app", "node_repl", "cua_repl", "plugin_e", "codex_apps", "Codex", "x/y", "x\nx"} {
		cfg := sampleRegistration(t, bad)
		if v, _ := cfg.personal(bad); v != "" {
			t.Errorf("editable service %q", bad)
		}
	}
	for i, change := range []func(*mcpSettings){
		func(s *mcpSettings) { s.Layers[0].Version = "" },
		func(s *mcpSettings) { s.Layers[1].Config = s.Layers[0].Config },
		func(s *mcpSettings) { s.Layers = append(s.Layers, s.Layers[0]) },
		func(s *mcpSettings) { s.Layers[0].Config.Servers[name] = registration{Command: "other"} },
		func(s *mcpSettings) {
			s.Layers[0].Config.Servers[name] = registration{Command: "private-program", Required: true}
		},
		func(s *mcpSettings) {
			s.Layers[0].Config.Servers[name] = registration{Command: "private-program", Enabled: &enabled}
		},
		func(s *mcpSettings) { s.Layers[0].Name.Type = "project" },
		func(s *mcpSettings) {
			x := s.Config.Servers[name]
			x.Environment = "remote"
			s.Config.Servers[name] = x
		},
		func(s *mcpSettings) { x := s.Config.Servers[name]; x.Required = true; s.Config.Servers[name] = x },
		func(s *mcpSettings) { delete(s.Config.Servers, name) },
	} {
		cfg := sampleRegistration(t, name)
		change(&cfg)
		if v, _ := cfg.personal(name); v != "" {
			t.Error("editable override", i)
		}
	}
	remote := mcpStatus{Name: name, EnvironmentID: "remote"}
	ambiguous := item.entry(false)
	ambiguous.Server.ambiguous = true
	for _, rows := range [][]resource{{item.entry(false), remote.entry(false)}, {remote.entry(false)}, {ambiguous}} {
		s.annotate(rows, "one")
		for _, row := range rows {
			if row.Version != "" || row.Server.Configured != nil {
				t.Fatal("ambiguous or remote target")
			}
		}
	}
}
func TestMCPConfigurationGrants(t *testing.T) {
	for _, k := range []string{"enableMCP", "disableMCP"} {
		req := action{Kind: k, Entry: digest([]byte("target")), Version: digest([]byte("current")), RequestID: random(16)}
		if req.validate() != nil {
			t.Fatal("invalid configuration action")
		}
		for _, grant := range []access{{Scope: "*", MCPDetails: true, Account: "a"}, {Scope: "thread", MCPAdmin: true, Account: "a"}} {
			g := gateway{peers: []device{{ID: "one", Access: grant}}}
			req.Thread = "thread"
			if _, err := g.mutate("one", grant, req); err != errDenied {
				t.Fatal("incorrect access", err)
			}
		}
		for _, edit := range []func(*action){func(a *action) { a.Text = "command" }, func(a *action) { a.Entry = "release_qa" }, func(a *action) { a.Version = "" }, func(a *action) { a.Turn = "other" }, func(a *action) { a.Schedule = &suggestion{} }, func(a *action) { a.Mode = &modeChange{} }, func(a *action) { a.Goal = &goalChange{} }} {
			cp := req
			edit(&cp)
			if cp.validate() != errInput {
				t.Fatal("extraneous input")
			}
		}
	}
}
