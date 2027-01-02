package main

import (
	"errors"
	"fmt"
	"path/filepath"
	"sort"
	"strings"
)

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
		for _, t := range uniqueThreadSummaries(out.Data) {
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

type hookMetadata struct {
	Key          string `json:"key"`
	EventName    string `json:"eventName"`
	HandlerType  string `json:"handlerType"`
	Server       string `json:"server"`
	Tool         string `json:"tool"`
	Matcher      string `json:"matcher"`
	Source       string `json:"source"`
	SourcePath   string `json:"sourcePath"`
	Enabled      bool   `json:"enabled"`
	IsManaged    bool   `json:"isManaged"`
	TrustStatus  string `json:"trustStatus"`
	TimeoutSec   uint64 `json:"timeoutSec"`
	Async        bool   `json:"async"`
	PluginID     string `json:"pluginId"`
	DisplayOrder int64  `json:"displayOrder"`
}

func hookScope(source string, managed bool, pluginID string) string {
	if pluginID != "" || source == "plugin" {
		return "plugin"
	}
	if managed {
		return "managed"
	}
	switch source {
	case "user", "project", "system":
		return source
	case "mdm", "cloudRequirements", "cloudManagedConfig", "legacyManagedConfigFile", "legacyManagedConfigMdm":
		return "managed"
	default:
		return "other"
	}
}

func hookHandlerLabel(h hookMetadata) string {
	switch h.HandlerType {
	case "command":
		if h.Async {
			return "异步命令"
		}
		return "命令"
	case "mcpTool":
		if h.Server != "" && h.Tool != "" && printable(h.Server) && printable(h.Tool) {
			return fmt.Sprintf("MCP · %s/%s", h.Server, h.Tool)
		}
		return "MCP 工具"
	case "prompt":
		return "提示词"
	case "agent":
		return "子代理"
	default:
		return "Hook"
	}
}

func hookSourceLabel(scope string) string {
	switch scope {
	case "user":
		return "用户"
	case "project":
		return "项目"
	case "plugin":
		return "插件"
	case "system":
		return "系统"
	case "managed":
		return "托管"
	default:
		return ""
	}
}

func projectRoots(projects []projectRecord) []string {
	seen := map[string]bool{}
	roots := []string{}
	for _, p := range projects {
		for _, r := range p.Roots {
			if !filepath.IsAbs(r.Path) {
				continue
			}
			clean := filepath.Clean(r.Path)
			key := clean
			if windowsHost {
				key = strings.ToLower(clean)
			}
			if !seen[key] {
				seen[key] = true
				roots = append(roots, clean)
			}
		}
	}
	return roots
}

// Read-only lifecycle hooks inventory. Never exposes raw shell commands,
// sourcePath, cwd, or hook errors containing local filesystem paths.
func (c *rpc) hooksList(cwds []string) ([]resource, error) {
	if cwds == nil {
		cwds = []string{}
	}
	var out struct {
		Data []struct {
			Hooks []hookMetadata `json:"hooks"`
		} `json:"data"`
	}
	if err := c.call("hooks/list", wire{"cwds": cwds}, &out); err != nil {
		if c.accountStale {
			return nil, errDesktopUnavailable
		}
		if errors.Is(err, errRPC) {
			return []resource{}, nil
		}
		return []resource{}, nil
	}
	seen := map[string]bool{}
	list := []resource{}
	for _, entry := range out.Data {
		for _, h := range entry.Hooks {
			if h.EventName == "" || !printable(h.EventName) {
				continue
			}
			id := digest([]byte(strings.Join([]string{"hook", h.Key, h.EventName, h.HandlerType, h.Source, h.SourcePath}, "\x00")))
			if seen[id] {
				continue
			}
			seen[id] = true
			scope := hookScope(h.Source, h.IsManaged, h.PluginID)
			name := h.EventName
			if matcher := cleanToolDetail(h.Matcher, 64); matcher != "" && !looksLikePathOrSecret(matcher) {
				name = fmt.Sprintf("%s · %s", name, matcher)
			}
			parts := []string{hookHandlerLabel(h)}
			if src := hookSourceLabel(scope); src != "" {
				parts = append(parts, src)
			}
			if h.TimeoutSec > 0 && h.TimeoutSec <= 86400 {
				parts = append(parts, fmt.Sprintf("%ds", h.TimeoutSec))
			}
			switch h.TrustStatus {
			case "untrusted":
				parts = append(parts, "未信任")
			case "modified":
				parts = append(parts, "已修改")
			}
			list = append(list, resource{
				ID:         id,
				Name:       name,
				Detail:     strings.Join(parts, " · "),
				Enabled:    h.Enabled,
				SkillScope: scope,
			})
		}
	}
	sort.SliceStable(list, func(i, j int) bool {
		if list[i].Enabled != list[j].Enabled {
			return list[i].Enabled
		}
		if list[i].Name != list[j].Name {
			return list[i].Name < list[j].Name
		}
		return list[i].ID < list[j].ID
	})
	return list, nil
}

type accountSessionRow struct {
	Number       int    `json:"number"`
	Label        string `json:"label,omitempty"`
	Workspace    string `json:"workspace,omitempty"`
	Kind         string `json:"kind,omitempty"`
	Current      bool   `json:"current"`
	SwitchHandle string `json:"switchHandle,omitempty"`
}

type accountSessionsReport struct {
	Supported bool                `json:"supported"`
	Sessions  []accountSessionRow `json:"sessions"`
}

// Saved Codex desktop sessions for silent native switching. Never exposes raw
// sessionId, accountId, userId, activeSessionId, or deactivated/SSO workspaces.
func (g *gateway) savedSessions(c *rpc, a access) (accountSessionsReport, error) {
	if a.Scope != "*" || a.Account == "" || (!a.AccountSwitch && !a.CockpitQuotas) {
		return accountSessionsReport{}, errDenied
	}
	var raw struct {
		ActiveSessionID                 string `json:"activeSessionId"`
		SupportsChatgptAccountSwitching bool   `json:"supportsChatgptAccountSwitching"`
		Sessions                        []struct {
			SessionID                  string `json:"sessionId"`
			Email                      string `json:"email"`
			IsActive                   bool   `json:"isActive"`
			SelectedWorkspaceAccountID string `json:"selectedWorkspaceAccountId"`
			Workspaces                 []struct {
				AccountID                   string `json:"accountId"`
				Name                        string `json:"name"`
				Kind                        string `json:"kind"`
				CanAccessWithSession        *bool  `json:"canAccessWithSession"`
				IsDeactivated               bool   `json:"isDeactivated"`
				IsFedrampCompliantWorkspace bool   `json:"isFedrampCompliantWorkspace"`
			} `json:"workspaces"`
		} `json:"sessions"`
	}
	out := accountSessionsReport{Sessions: []accountSessionRow{}}
	if err := c.call("accountSession/list", wire{"refreshWorkspaceMetadata": false}, &raw); err != nil {
		if c.accountStale {
			return out, errDesktopUnavailable
		}
		if errors.Is(err, errRPC) {
			return out, nil
		}
		return out, err
	}
	seen := map[string]bool{}
	for _, s := range raw.Sessions {
		if s.SessionID == "" {
			continue
		}
		if !raw.SupportsChatgptAccountSwitching && !s.IsActive {
			continue
		}
		label := cleanEmail(s.Email)
		for _, ws := range s.Workspaces {
			if ws.AccountID == "" || ws.IsDeactivated || ws.IsFedrampCompliantWorkspace {
				continue
			}
			isCurrent := s.IsActive && ((s.SelectedWorkspaceAccountID != "" && s.SelectedWorkspaceAccountID == ws.AccountID) || (s.SelectedWorkspaceAccountID == "" && len(s.Workspaces) == 1))
			canAccess := ws.CanAccessWithSession != nil && *ws.CanAccessWithSession
			if !isCurrent && !canAccess {
				continue
			}
			pairKey := s.SessionID + "\x00" + ws.AccountID
			if seen[pairKey] {
				continue
			}
			seen[pairKey] = true
			if len(out.Sessions) >= maxCockpitAccounts {
				break
			}
			var wsKind string
			switch ws.Kind {
			case "personal", "workspace":
				wsKind = ws.Kind
			}
			var wsName string
			if wsKind == "workspace" {
				if cleaned := cleanThreadTitle(ws.Name); cleaned != "" && !looksLikePathOrSecret(cleaned) {
					if runes := []rune(cleaned); len(runes) > 64 {
						cleaned = string(runes[:64]) + "…"
					}
					wsName = cleaned
				}
			}
			var handle string
			if !isCurrent && a.AccountSwitch {
				handle = g.cockpit.registerSwitchHandle(a.Account, switchTarget{
					engine:    "native",
					sessionID: s.SessionID,
					accountID: ws.AccountID,
				})
			}
			out.Sessions = append(out.Sessions, accountSessionRow{
				Number:       len(out.Sessions) + 1,
				Label:        label,
				Workspace:    wsName,
				Kind:         wsKind,
				Current:      isCurrent,
				SwitchHandle: handle,
			})
		}
	}
	out.Supported = raw.SupportsChatgptAccountSwitching || len(out.Sessions) > 1
	return out, nil
}
