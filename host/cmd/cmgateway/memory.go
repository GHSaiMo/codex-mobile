package main

import (
	"encoding/json"
	"errors"
	"fmt"
)

// Project exactly three booleans. A nil value is inherited, never an implicit
// false. Index readiness is independent of whether the feature is enabled.
type memoryFlags struct {
	Feature  *bool `json:"feature"`
	Use      *bool `json:"use"`
	Generate *bool `json:"generate"`
}
type memoryConfig struct {
	Features struct{ Memories *bool }
	Memories struct {
		Use      *bool `json:"use_memories"`
		Generate *bool `json:"generate_memories"`
	}
}

func (v memoryConfig) flags() memoryFlags {
	return memoryFlags{v.Features.Memories, v.Memories.Use, v.Memories.Generate}
}

type memoryProfile struct {
	Ready     *bool        `json:"ready"`
	Count     *int         `json:"count"`
	User      *memoryFlags `json:"user,omitempty"`
	Effective *memoryFlags `json:"effective,omitempty"`
	version   string
}

func (c *rpc) memorySettings() (memoryProfile, error) {
	var cfg struct {
		Config *memoryConfig
		Layers []struct {
			Name    struct{ Type string }
			Config  *memoryConfig
			Version string
		}
	}
	var p memoryProfile
	if err := c.call("config/read", wire{"includeLayers": true, "excludeOrigins": true}, &cfg); err != nil {
		return p, err
	}
	if cfg.Config == nil {
		return p, errChanged
	}
	effective := cfg.Config.flags()
	p.Effective = &effective
	for _, l := range cfg.Layers {
		if l.Name.Type != "user" {
			continue
		}
		if p.User != nil || l.Config == nil {
			return memoryProfile{}, errChanged
		}
		user := l.Config.flags()
		p.User = &user
		p.version = l.Version
	}
	return p, nil
}

// Bind confirmation to the entire user layer and the observed effective
// values. Never include the actual config, origins or server version in a row.
func (p memoryProfile) revision() string {
	if p.version == "" || p.User == nil || p.Effective == nil {
		return ""
	}
	b, _ := json.Marshal([]any{p.version, p.User, p.Effective})
	return digest(b)
}

func (c *rpc) memoryRows(a access) ([]resource, error) {
	if a.Scope != "*" || a.Account == "" {
		return nil, errDenied
	}
	var index struct {
		V2Ready               *bool
		V2ConsolidatedThreads *int
	}
	err := c.call("memory/status", wire{}, &index)
	p, configErr := c.memorySettings()
	if err != nil && configErr != nil {
		return nil, err
	}
	if err == nil {
		p.Ready = index.V2Ready
		if n := index.V2ConsolidatedThreads; n != nil && *n >= 0 {
			p.Count = n
		}
	}
	r := resource{ID: "memory", Name: "全局记忆", Detail: "索引状态未知", Memory: &p, Enabled: p.Ready != nil && *p.Ready}
	if p.Count != nil {
		r.Detail = fmt.Sprintf("已整合 %d 条对话", *p.Count)
	}
	if a.MemoryAdmin && p.Ready != nil {
		r.Version = p.revision()
	}
	return []resource{r}, nil
}

func (a action) memoryChange() bool {
	return a.Kind == "enableMemory" || a.Kind == "disableMemory" || a.Kind == "inheritMemory"
}
func (a action) memoryValue() *bool {
	if a.Kind == "inheritMemory" {
		return nil
	}
	value := a.Kind == "enableMemory"
	return &value
}
func (f memoryFlags) preference(entry string) (string, *bool) {
	switch entry {
	case "feature":
		return "features.memories", f.Feature
	case "use":
		return "memories.use_memories", f.Use
	case "generate":
		return "memories.generate_memories", f.Generate
	}
	return "", nil
}
func samePreference(x, y *bool) bool { return x == y || x != nil && y != nil && *x == *y }

func (a action) validateMemory() error {
	key, _ := memoryFlags{}.preference(a.Entry)
	if key == "" || len(a.Version) != 64 || a.Thread != "" || a.Turn != "" || a.Text != "" || a.Project != "" || a.Model != "" || a.Effort != "" || a.Goal != nil || a.Schedule != nil || a.Reply != nil || a.Mode != nil || len(a.Images) > 0 || len(a.Skills) > 0 {
		return errInput
	}
	return nil
}
func (g *gateway) updateMemory(c *rpc, device string, grant access, req action) (response, error) {
	var receipt response
	if !grant.MemoryAdmin || grant.Scope != "*" || grant.Account == "" {
		return receipt, errDenied
	}
	rows, err := c.memoryRows(grant)
	if err != nil {
		return receipt, err
	}
	r := rows[0]
	if r.Version == "" || r.Version != req.Version {
		return receipt, errChanged
	}
	key, previous := r.Memory.User.preference(req.Entry)
	value := req.memoryValue()
	if key == "" || !req.memoryChange() || samePreference(value, previous) {
		return receipt, errChanged
	}
	if c.accountKey() != grant.Account || g.access(device) != grant {
		return receipt, errDenied
	}
	// Omitting filePath targets the user layer. A JSON null clears only this
	// override. Never reset the store or force a reload of running sessions.
	params := wire{"expectedVersion": r.Memory.version, "keyPath": key, "value": value, "mergeStrategy": "replace"}
	var result struct {
		Status, Version    string
		OverriddenMetadata *json.RawMessage
	}
	if err = c.call("config/value/write", params, &result); err != nil {
		return receipt, err
	}
	unconfirmed := errors.New("memory preference not confirmed")
	if result.Status != "ok" || result.Version == "" || result.OverriddenMetadata != nil {
		return receipt, unconfirmed
	}
	after, err := c.memorySettings()
	if err != nil || after.User == nil || result.Version != after.version {
		return receipt, unconfirmed
	}
	_, saved := after.User.preference(req.Entry)
	_, effective := after.Effective.preference(req.Entry)
	if !samePreference(saved, value) || value != nil && !samePreference(effective, value) {
		return receipt, unconfirmed
	}
	return receipt, nil
}
