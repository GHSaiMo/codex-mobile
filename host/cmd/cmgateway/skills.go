package main

import (
	"encoding/base64"
	"errors"
	"path/filepath"
)

// Resolve references against the desktop's enabled skills at submission time.
// Device input never specifies a path or receives the metadata used for loading.
type skill struct {
	Name, Description, ShortDescription, Path, Scope, PluginID string
	Enabled                                                    bool
}

func (s skill) key() string { return digest([]byte(s.Name + "\x00" + s.Path)) }
func (c *rpc) skills(thread string) ([]skill, error) {
	return c.skillCatalog(thread, false)
}
func (c *rpc) skillCatalog(thread string, reload bool) ([]skill, error) {
	var out struct{ Data []struct{ Skills []skill } }
	args := wire{}
	if reload {
		args["forceReload"] = true
	}
	if thread != "" {
		var detail struct{ Thread struct{ ID, Cwd string } }
		if err := c.call("thread/read", wire{"threadId": thread, "includeTurns": false}, &detail); err != nil {
			return nil, err
		}
		if detail.Thread.ID != thread || detail.Thread.Cwd == "" {
			return nil, errChanged
		}
		args["cwds"] = []string{detail.Thread.Cwd}
	}
	if err := c.call("skills/list", args, &out); err != nil {
		return nil, err
	}
	var list []skill
	seen := map[string]bool{}
	for _, row := range out.Data {
		for _, s := range row.Skills {
			if s.Name == "" || s.Path == "" || seen[s.key()] {
				continue
			}
			seen[s.key()] = true
			list = append(list, s)
		}
	}
	return list, nil
}
func (c *rpc) skillList(thread string, admin bool) ([]resource, error) {
	available, err := c.skills(thread)
	if err != nil {
		return nil, err
	}
	result := []resource{}
	for _, s := range available {
		summary := s.Description
		if summary == "" {
			summary = s.ShortDescription
		}
		item := resource{ID: s.key(), Name: s.Name, Detail: summary, Enabled: s.Enabled, SkillScope: s.category()}
		if admin {
			item.Version = s.revision()
		}
		result = append(result, item)
	}
	return result, nil
}
func (a action) input(available []skill) ([]wire, error) {
	input := []wire{}
	if a.Text != "" {
		input = append(input, wire{"type": "text", "text": a.Text})
	}
	for _, photo := range a.Images {
		input = append(input, wire{"type": "image", "url": "data:image/jpeg;base64," + base64.StdEncoding.EncodeToString(photo)})
	}
	enabled := map[string]skill{}
	for _, s := range available {
		if s.Enabled && s.Path != "" {
			enabled[s.key()] = s
		}
	}
	for _, key := range a.Skills {
		s, ok := enabled[key]
		if !ok {
			return nil, errChanged
		}
		delete(enabled, key)
		input = append(input, wire{"type": "skill", "name": s.Name, "path": s.Path})
	}
	return input, nil
}

func (s skill) category() string {
	if s.PluginID != "" {
		return "plugin"
	}
	switch s.Scope {
	case "user", "system", "admin", "repo":
		return s.Scope
	}
	return "other"
}
func (s skill) revision() string {
	if s.category() != "user" || !filepath.IsAbs(s.Path) || filepath.Base(s.Path) != "SKILL.md" {
		return ""
	}
	state := "off"
	if s.Enabled {
		state = "on"
	}
	return digest([]byte(s.key() + "\x00" + state + "\x00" + s.Description + "\x00" + s.ShortDescription))
}
func (a action) skillChange() bool { return a.Kind == "enableSkill" || a.Kind == "disableSkill" }

// Only resolve an opaque key from the freshly reloaded desktop catalog.
// A user skill affects other conversations too. Never use a name selector,
// which could apply to a different instance supplied by a project or plugin.
func (g *gateway) updateSkill(c *rpc, device string, a access, req action) (response, error) {
	if !a.SkillAdmin || a.Scope != "*" || !a.permits(req.Thread) {
		return response{}, errDenied
	}
	list, e := c.skillCatalog(req.Thread, true)
	if e != nil {
		return response{}, e
	}
	enabled := req.Kind == "enableSkill"
	for _, s := range list {
		if s.key() != req.Entry {
			continue
		}
		if s.revision() == "" || s.revision() != req.Version || s.Enabled == enabled {
			return response{}, errChanged
		}
		if c.accountKey() != a.Account || g.accessFor(device, a.Account) != a {
			return response{}, errDenied
		}
		var result struct{ EffectiveEnabled *bool }
		if e = c.call("skills/config/write", wire{"path": s.Path, "enabled": enabled}, &result); e != nil {
			return response{}, e
		}
		if result.EffectiveEnabled != nil && *result.EffectiveEnabled == enabled {
			fresh, err := c.skillCatalog(req.Thread, true)
			if err == nil && g.accessFor(device, a.Account) == a {
				for _, after := range fresh {
					if after.key() == req.Entry && after.revision() != "" && after.Enabled == enabled {
						return response{Thread: req.Thread}, nil
					}
				}
			}
		}
		return response{}, errors.New("skill configuration unconfirmed")
	}
	return response{}, errChanged
}
