package main

import (
	"errors"
	"net/http"
	"time"
)

// Existing pairings stay at overview-only. Only the local panel can authorize
// a conversation, or opt a device into the entire signed-in desktop account.
type access struct {
	Workspace                                             bool
	PatchApproval                                         bool
	MCPAdmin                                              bool
	MemoryAdmin                                           bool
	Schedules, ScheduleAdmin                              bool
	TerminalCommands, TerminalStop                        bool
	Scope                                                 string
	Review, Changes, Goals, Files, SkillAdmin, MCPDetails bool
	UsageHistory                                          bool
	PluginLifecycle                                       bool
	PluginAdmin                                           bool
	Compact                                               bool
	Account                                               string
}

func (a access) permits(thread string) bool {
	return a.Account != "" && (a.Scope == "*" || (thread != "" && a.Scope == thread))
}

// Only kind=document proves its link against a saved assistant message.
// Every other operation can inspect files beyond the conversation.
func (a access) permitsWorkspace(thread, kind string) bool {
	return thread != "" && a.permits(thread) && (kind == "document" || (a.Files && a.Workspace))
}

func (g *gateway) access(id string) access {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if p.ID == id {
			return p.Access
		}
	}
	return access{}
}
func (g *gateway) setAccess(id, scope string) error { return g.grantAccess(id, access{Scope: scope}) }
func (g *gateway) grantAccess(id string, a access) error {
	scope := a.Scope
	if !a.Files {
		a.Workspace = false
	}
	if !a.Changes {
		a.PatchApproval = false
	}
	if !a.TerminalCommands {
		a.TerminalStop = false
	}
	if !a.Schedules {
		a.ScheduleAdmin = false
	}
	if scope != "*" {
		a.MemoryAdmin = false
		a.Schedules = false
		a.ScheduleAdmin = false
		a.SkillAdmin = false
		a.MCPAdmin = false
		a.MCPDetails = false
		a.UsageHistory = false
		a.PluginLifecycle = false
		a.PluginAdmin = false
	}
	if scope == "" {
		a = access{}
	} else {
		ov := g.overview()
		if !ov.desktop || ov.account == "" {
			return errors.New("no shared desktop")
		}
		if scope != "*" {
			ok := false
			for _, chat := range ov.Chats {
				if chat.ID == scope {
					ok = true
				}
			}
			if !ok {
				return errors.New("unknown thread")
			}
		}
		a.Account = ov.account
	}
	g.mu.Lock()
	defer g.mu.Unlock()
	next := append([]device(nil), g.peers...)
	for i, p := range next {
		if p.ID == id {
			next[i].Access = a
			return g.persist(next)
		}
	}
	return errors.New("unknown device")
}
func (c *rpc) accountKey() string {
	var reply struct {
		Account struct{ Type, Email, WorkspaceName, ID string }
	}
	if c.call("account/read", map[string]bool{"refreshToken": false}, &reply) != nil || reply.Account.Email == "" {
		return ""
	}
	a := reply.Account
	return digest([]byte(a.Type + "\x00" + a.Email + "\x00" + a.WorkspaceName + "\x00" + a.ID))
}
func (c *rpc) visible(id string) bool {
	return c.checkVisible(id) == nil
}
func (c *rpc) checkVisible(id string) error {
	if id == "" {
		return errDenied
	}
	var result struct{ Data []struct{ ID string } }
	if c.call("thread/list", map[string]any{"limit": 1, "includedThreadIds": []string{id}, "currentAccountOnly": true, "archived": false}, &result) != nil {
		return errDesktopUnavailable
	}
	if len(result.Data) != 1 || result.Data[0].ID != id {
		return errDenied
	}
	return nil
}
func (g *gateway) connected(a access, thread string) (*rpc, error) {
	if !a.permits(thread) {
		return nil, errDenied
	}
	ov := g.overview()
	if !ov.desktop || ov.account == "" {
		return nil, errDesktopUnavailable
	}
	if ov.account != a.Account {
		return nil, errDenied
	}
	c, err := dial(ov.endpoint)
	if err != nil {
		g.invalidate()
		return nil, errDesktopUnavailable
	}
	account := c.accountKey()
	if c.pid != ov.pid || account == "" {
		c.ws.Close()
		g.invalidate()
		return nil, errDesktopUnavailable
	}
	if account != a.Account {
		c.ws.Close()
		g.invalidate()
		return nil, errDenied
	}
	if thread != "" {
		if err := c.checkVisible(thread); err != nil {
			c.ws.Close()
			return nil, err
		}
	}
	return c, nil
}
func (g *gateway) invalidate() {
	g.counter.Lock()
	g.updated = time.Time{}
	g.counter.Unlock()
}

type lastSync struct {
	time.Time
	Tailscale bool
}

func (g *gateway) stamp(id string, r *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.last[id] = lastSync{Time: time.Now(), Tailscale: tailIP(sourceIP(r))}
}

var errDesktopUnavailable = errors.New("desktop temporarily unavailable")
var errDenied = errors.New("access denied")
var errChanged = errors.New("state changed")
var errInput = errors.New("invalid input")

func fail(w http.ResponseWriter, err error) {
	code := http.StatusBadGateway
	switch err {
	case errDesktopUnavailable:
		code = http.StatusServiceUnavailable
	case errDenied:
		code = 403
	case errChanged:
		code = 409
	case errInput:
		code = 400
	}
	w.WriteHeader(code)
}
