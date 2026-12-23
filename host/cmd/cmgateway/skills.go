package main

import "encoding/base64"

// Resolve references against the desktop's enabled skills at submission time.
// Device input never specifies a path or receives the metadata used for loading.
type skill struct {
	Name, Description, ShortDescription, Path string
	Enabled                                   bool
}

func (s skill) key() string { return digest([]byte(s.Name + "\x00" + s.Path)) }
func (c *rpc) skills(thread string) ([]skill, error) {
	var out struct{ Data []struct{ Skills []skill } }
	args := wire{}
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
func (c *rpc) skillList(thread string) ([]resource, error) {
	available, err := c.skills(thread)
	if err != nil {
		return nil, err
	}
	result := []resource{}
	for _, s := range available {
		summary := s.ShortDescription
		if summary == "" {
			summary = s.Description
		}
		result = append(result, resource{ID: s.key(), Name: s.Name, Detail: summary, Enabled: s.Enabled})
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
