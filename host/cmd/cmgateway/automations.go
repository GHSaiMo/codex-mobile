package main

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"slices"
	"sort"
	"strings"
	"time"

	"github.com/pelletier/go-toml/v2"
)

// The desktop publishes local automation metadata in its user profile. Read
// these files only for discovery and verification. All writes go through the
// desktop's registered tool, never through TOML or its scheduler database.
type heartbeat struct {
	ID            string `toml:"id"`
	Kind          string `toml:"kind"`
	Thread        string `toml:"target_thread_id"`
	Name          string `toml:"name"`
	Prompt        string `toml:"prompt"`
	Rule          string `toml:"rrule"`
	Status        string `toml:"status"`
	Notification  string `toml:"notification_policy"`
	Updated       int64  `toml:"updated_at"`
	key, revision string
}

type scheduledItem struct {
	ID      string      `json:"id"`
	Chat    Chat        `json:"chat"`
	Name    string      `json:"name"`
	Prompt  string      `json:"prompt"`
	Active  bool        `json:"active"`
	Muted   bool        `json:"muted"`
	Timing  *suggestion `json:"timing,omitempty"`
	Version string      `json:"version,omitempty"`
}
type scheduleBoard struct {
	Available bool            `json:"available"`
	Offset    int             `json:"offset"`
	Zone      string          `json:"zone"`
	Read      bool            `json:"read"`
	Create    bool            `json:"create"`
	Items     []scheduledItem `json:"items"`
	Partial   bool            `json:"partial"`
}

type scheduleSupport struct{ preview, create, update bool }

func (c *rpc) scheduleSupport(thread string) scheduleSupport {
	var info struct {
		Data []struct {
			Name  string
			Tools map[string]struct{ InputSchema any }
		}
	}
	params := wire{"detail": "toolsAndAuthOnly", "limit": 100}
	if thread != "" {
		params["threadId"] = thread
	}
	if c.call("mcpServerStatus/list", params, &info) != nil {
		return scheduleSupport{}
	}
	for _, server := range info.Data {
		if server.Name != "codex_app" {
			continue
		}
		schema := server.Tools["automation_update"].InputSchema
		if !schemaOption(schema, "heartbeat") {
			continue
		}
		return scheduleSupport{schemaOption(schema, "suggested_create"), schemaOption(schema, "create"), schemaOption(schema, "update")}
	}
	return scheduleSupport{}
}

// Never accept an arbitrary path reported by the server. Confirm that the
// selected user config belongs to the gateway user's default desktop profile.
func (g *gateway) automationHome(c *rpc) (string, error) {
	home := filepath.Join(filepath.Dir(g.dir), ".codex")
	var result struct {
		Layers []struct{ Name struct{ Type, File string } }
	}
	if err := c.call("config/read", wire{"includeLayers": true, "excludeOrigins": true}, &result); err != nil {
		return "", err
	}
	for _, layer := range result.Layers {
		if layer.Name.Type != "user" {
			continue
		}
		file := layer.Name.File
		if filepath.Base(file) != "config.toml" || !filepath.IsAbs(file) {
			break
		}
		a, err := os.Lstat(home)
		if err != nil || !a.IsDir() {
			break
		}
		b, err := os.Stat(filepath.Dir(file))
		if err != nil || !os.SameFile(a, b) {
			break
		}
		return home, nil
	}
	return "", errDenied
}

func readHeartbeat(root *os.Root, folder string) (heartbeat, error) {
	var h heartbeat
	d, err := root.Lstat(folder)
	if err != nil || !d.IsDir() {
		return h, errChanged
	}
	dir, err := root.OpenRoot(folder)
	if err != nil {
		return h, err
	}
	defer dir.Close()
	const leaf = "automation.toml"
	const maxSize = 128 << 10
	info, err := dir.Lstat(leaf)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > maxSize {
		return h, errChanged
	}
	f, err := dir.Open(leaf)
	if err != nil {
		return h, err
	}
	defer f.Close()
	if st, e := f.Stat(); e != nil || !os.SameFile(info, st) {
		return h, errChanged
	}
	body, err := io.ReadAll(io.LimitReader(f, maxSize+1))
	if err != nil || len(body) > maxSize || toml.Unmarshal(body, &h) != nil {
		return h, errChanged
	}
	if h.Kind != "heartbeat" || h.Status == "DELETED" {
		return heartbeat{}, nil
	}
	if h.ID != folder || h.Thread == "" || len(h.Thread) > 150 || len(h.ID) > 192 || strings.ContainsAny(h.ID, "/\\\x00\r\n") ||
		(h.Status != "ACTIVE" && h.Status != "PAUSED") || strings.TrimSpace(h.Name) == "" || strings.TrimSpace(h.Prompt) == "" || h.Rule == "" {
		return heartbeat{}, errChanged
	}
	h.key = digest([]byte("heartbeat\x00" + h.Thread + "\x00" + h.ID))
	h.revision = digest(body)
	return h, nil
}

func localHeartbeats(home string) ([]heartbeat, bool, error) {
	base, err := os.OpenRoot(home)
	if err != nil {
		return nil, false, err
	}
	defer base.Close()
	st, err := base.Lstat("automations")
	if os.IsNotExist(err) {
		return nil, false, nil
	}
	if err != nil || !st.IsDir() {
		return nil, false, errDenied
	}
	root, err := base.OpenRoot("automations")
	if err != nil {
		return nil, false, err
	}
	defer root.Close()
	list, err := root.Open(".")
	if err != nil {
		return nil, false, err
	}
	defer list.Close()
	dirs, err := list.ReadDir(257)
	if err != nil && !errors.Is(err, io.EOF) {
		return nil, false, err
	}
	if len(dirs) > 256 {
		return nil, true, nil
	}
	rows := []heartbeat{}
	partial := false
	for _, dir := range dirs {
		if !dir.IsDir() || strings.HasPrefix(dir.Name(), ".") {
			continue
		}
		h, err := readHeartbeat(root, dir.Name())
		if err != nil {
			partial = true
			continue
		}
		if h.ID != "" {
			rows = append(rows, h)
		}
	}
	sort.Slice(rows, func(i, j int) bool {
		if rows[i].Updated == rows[j].Updated {
			return rows[i].ID < rows[j].ID
		}
		return rows[i].Updated > rows[j].Updated
	})
	return rows, partial, nil
}

func (h heartbeat) editable() bool {
	return h.timing() != nil && (h.Notification == "" || h.Notification == "failed_runs_only") && len(h.Name) <= 160 && len(h.Prompt) <= 16000
}

func (c *rpc) scheduledThreads(rows []heartbeat) (map[string]Chat, bool, error) {
	ids := []string{}
	for _, h := range rows {
		if !slices.Contains(ids, h.Thread) {
			ids = append(ids, h.Thread)
		}
	}
	chats := map[string]Chat{}
	partial := false
	for len(ids) > 0 {
		n := min(80, len(ids))
		batch := ids[:n]
		var result struct {
			Data       []threadSummary
			NextCursor string
		}
		if err := c.call("thread/list", wire{"currentAccountOnly": true, "archived": false, "includedThreadIds": batch, "limit": len(batch)}, &result); err != nil {
			return nil, true, err
		}
		for _, t := range result.Data {
			if slices.Contains(batch, t.ID) {
				chats[t.ID] = t.card(nil)
			}
		}
		partial = partial || result.NextCursor != ""
		ids = ids[n:]
	}
	return chats, partial, nil
}

func (g *gateway) scheduleList(c *rpc, grant access, current string) (scheduleBoard, error) {
	now := time.Now()
	out := scheduleBoard{Offset: zoneOffset(now), Zone: now.Location().String(), Items: []scheduledItem{}}
	if grant.Scope != "*" {
		return out, errDenied
	}
	support := c.scheduleSupport(current)
	out.Available = support.preview
	if !grant.Schedules {
		return out, nil
	}
	home, err := g.automationHome(c)
	if err != nil {
		return out, err
	}
	rows, partial, err := localHeartbeats(home)
	if err != nil {
		return out, err
	}
	chats, more, err := c.scheduledThreads(rows)
	if err != nil {
		return out, err
	}
	out.Read = true
	out.Partial = partial || more
	out.Create = grant.ScheduleAdmin && support.create && !out.Partial
	size := 0
	for _, h := range rows {
		chat, ok := chats[h.Thread]
		if !ok {
			continue
		}
		size += len(h.Name) + len(h.Prompt)
		if size > 2<<20 {
			out.Partial = true
			break
		}
		item := scheduledItem{ID: h.key, Name: h.Name, Prompt: h.Prompt, Chat: chat, Active: h.Status == "ACTIVE", Muted: h.Notification == "failed_runs_only", Timing: h.timing()}
		if grant.ScheduleAdmin && support.update && h.editable() {
			item.Version = h.revision
		}
		out.Items = append(out.Items, item)
	}
	return out, nil
}
