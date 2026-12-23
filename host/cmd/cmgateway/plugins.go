package main

import (
	"encoding/json"
	"errors"
	"path/filepath"
	"regexp"
	"slices"
)

// Only a catalog entry obtained on the connected desktop may become a
// mutation target. The mobile representation excludes the source and path.
type pluginRecord struct {
	ID, Name, Version, LocalVersion, Availability, InstallPolicy, InstallPolicySource, DisabledReason string
	Enabled, Installed, MustShowInstallationInterstitial                                              bool
	Interface                                                                                         struct{ DisplayName, ShortDescription, DeveloperName, Category string }
	Source                                                                                            json.RawMessage
	Market, Path                                                                                      string `json:"-"`
}
type pluginInfo struct {
	Market      string `json:"market"`
	Installed   bool   `json:"installed"`
	Release     string `json:"release,omitempty"`
	Available   string `json:"available,omitempty"`
	Developer   string `json:"developer,omitempty"`
	Category    string `json:"category,omitempty"`
	Restriction string `json:"restriction,omitempty"`
	Toggle      bool   `json:"toggle"`
	Package     bool   `json:"package"`
}
type pluginLayer struct {
	Version string
	Config  struct {
		Plugins map[string]struct{ Enabled *bool }
	}
	Name struct{ Type string }
}

func (c *rpc) pluginLayer() (pluginLayer, error) {
	// Request the write precondition, not an unversioned configuration write.
	// Do not retain or forward the other settings or layer origins.
	var out struct{ Layers []pluginLayer }
	err := c.call("config/read", wire{"includeLayers": true, "excludeOrigins": true}, &out)
	if err != nil {
		return pluginLayer{}, err
	}
	for _, l := range out.Layers {
		if l.Name.Type == "user" && l.Version != "" {
			return l, nil
		}
	}
	return pluginLayer{}, errChanged
}
func (c *rpc) plugins(market bool) ([]pluginRecord, error) {
	method := "plugin/installed"
	args := wire{}
	if market {
		method = "plugin/list"
		args["forceRefetch"] = false
	}
	var out struct {
		Marketplaces []struct {
			Name, Path string
			Plugins    []pluginRecord
		}
		MarketplaceLoadErrors []json.RawMessage
	}
	if err := c.call(method, args, &out); err != nil {
		return nil, err
	}
	var catalog []pluginRecord
	for _, m := range out.Marketplaces {
		for _, p := range m.Plugins {
			if p.ID == "" || (!market && !p.Installed) {
				continue
			}
			p.Market = m.Name
			p.Path = m.Path
			catalog = append(catalog, p)
		}
	}
	if len(out.MarketplaceLoadErrors) > 0 && len(catalog) == 0 {
		return nil, errors.New("marketplace unavailable")
	}
	return catalog, nil
}

var pluginName = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}$`)

func (p pluginRecord) restriction() string {
	if p.Availability == "DISABLED_BY_ADMIN" || p.DisabledReason == "disabled_by_admin" {
		return "组织禁用"
	}
	if p.DisabledReason == "plan_not_eligible" {
		return "套餐不支持"
	}
	if p.DisabledReason == "required_app_unavailable" {
		return "缺少依赖"
	}
	if p.DisabledReason != "" || p.Availability != "AVAILABLE" {
		return "状态受限"
	}
	if p.MustShowInstallationInterstitial {
		return "需在电脑确认"
	}
	if p.InstallPolicy != "AVAILABLE" || p.InstallPolicySource != "" {
		return "由主机管理"
	}
	if !pluginName.MatchString(p.Name) || !pluginName.MatchString(p.Market) || p.ID != p.Name+"@"+p.Market || p.Path != "" && !filepath.IsAbs(p.Path) {
		return "仅电脑端"
	}
	return ""
}
func (p pluginRecord) selector() wire {
	params := wire{"pluginName": p.Name}
	if p.Path != "" {
		params["marketplacePath"] = p.Path
	} else {
		params["remoteMarketplaceName"] = p.Market
	}
	return params
}
func (p pluginRecord) revision(layer string) string {
	// Bind the selection to the advertised version, policy, identity and
	// source as well as the state the user saw. No source is sent to the phone.
	payload, err := json.Marshal([]any{p, p.Path, p.Market, layer})
	if err != nil {
		return ""
	}
	return digest(payload)
}
func (p pluginRecord) row(a access, layer pluginLayer) resource {
	name := p.Interface.DisplayName
	if name == "" {
		name = p.Name
	}
	info := &pluginInfo{Market: p.Market, Installed: p.Installed, Release: p.LocalVersion, Available: p.Version,
		Developer: p.Interface.DeveloperName, Category: p.Interface.Category, Restriction: p.restriction()}
	r := resource{ID: p.ID, Name: name, Detail: p.Interface.ShortDescription, Enabled: p.Enabled, Plugin: info}
	if a.Scope == "*" && info.Restriction == "" {
		state := layer.Config.Plugins[p.ID].Enabled
		info.Toggle = p.Installed && a.PluginAdmin && state != nil && *state == p.Enabled && layer.Version != ""
		info.Package = a.PluginLifecycle
		if info.Toggle || info.Package {
			r.Version = p.revision(layer.Version)
		}
	}
	return r
}
func (c *rpc) pluginRows(a access, market bool) ([]resource, error) {
	if a.Scope != "*" || market && !a.PluginLifecycle {
		return nil, errDenied
	}
	catalog, err := c.plugins(market)
	if err != nil {
		return nil, err
	}
	var layer pluginLayer
	if a.PluginAdmin && !market {
		layer, _ = c.pluginLayer()
	}
	seen := map[string]int{}
	for _, p := range catalog {
		seen[p.ID]++
	}
	rows := []resource{}
	for _, p := range catalog {
		if seen[p.ID] == 0 || market && p.Installed {
			continue
		}
		r := p.row(a, layer)
		if seen[p.ID] > 1 {
			r.Plugin.Toggle = false
			r.Plugin.Package = false
			r.Version = ""
			r.Plugin.Restriction = "来源重复"
		}
		seen[p.ID] = 0
		rows = append(rows, r)
	}
	return rows, nil
}

func (a action) pluginChange() bool {
	return slices.Contains([]string{"enablePlugin", "disablePlugin", "installPlugin", "uninstallPlugin"}, a.Kind)
}
func (a action) pluginAllowed(grant access) bool {
	if grant.Scope != "*" {
		return false
	}
	switch a.Kind {
	case "enablePlugin", "disablePlugin":
		return grant.PluginAdmin
	case "installPlugin", "uninstallPlugin":
		return grant.PluginLifecycle
	}
	return false
}
func (a action) validatePlugin() error {
	if a.Thread != "" || a.Turn != "" || len(a.Entry) == 0 || len(a.Entry) > 257 || len(a.Version) != 64 || a.Text != "" || a.Project != "" || a.Model != "" || a.Effort != "" || a.Goal != nil || a.Reply != nil || a.Schedule != nil || a.Mode != nil || len(a.Skills)+len(a.Images) != 0 {
		return errInput
	}
	return nil
}

func selectPlugin(catalog []pluginRecord, id string) (pluginRecord, error) {
	var found pluginRecord
	for _, p := range catalog {
		if p.ID != id {
			continue
		}
		if found.ID != "" {
			return pluginRecord{}, errChanged
		}
		found = p
	}
	if found.ID == "" || found.restriction() != "" {
		return pluginRecord{}, errChanged
	}
	return found, nil
}

func (g *gateway) updatePlugin(c *rpc, device string, grant access, req action) (response, error) {
	var receipt response
	if !req.pluginAllowed(grant) {
		return receipt, errDenied
	}
	install := req.Kind == "installPlugin"
	uninstall := req.Kind == "uninstallPlugin"
	catalog, err := c.plugins(install)
	if err != nil {
		return receipt, err
	}
	p, err := selectPlugin(catalog, req.Entry)
	if err != nil || p.Installed == install {
		return receipt, errChanged
	}
	var layer pluginLayer
	if grant.PluginAdmin && !install {
		layer, err = c.pluginLayer()
		if err != nil {
			return receipt, err
		}
	}
	r := p.row(grant, layer)
	if req.Version == "" || req.Version != r.Version {
		return receipt, errChanged
	}
	if c.accountKey() != grant.Account || g.access(device) != grant {
		return receipt, errDenied
	}
	enable := req.Kind == "enablePlugin"
	switch {
	case install:
		var reply struct{ AppsNeedingAuth []json.RawMessage }
		if err = c.call("plugin/install", p.selector(), &reply); err != nil {
			return receipt, err
		}
		receipt.NeedsLogin = len(reply.AppsNeedingAuth) > 0
	case uninstall:
		if err = c.call("plugin/uninstall", wire{"pluginId": p.ID}, nil); err != nil {
			return receipt, err
		}
	default:
		if !r.Plugin.Toggle || enable == p.Enabled {
			return receipt, errChanged
		}
		var out struct {
			Status, Version    string
			OverriddenMetadata *json.RawMessage
		}
		params := wire{"keyPath": `plugins."` + p.ID + `".enabled`, "value": enable, "mergeStrategy": "replace", "expectedVersion": layer.Version}
		if err = c.call("config/value/write", params, &out); err != nil {
			return receipt, err
		}
		if out.Status != "ok" || out.OverriddenMetadata != nil || out.Version == "" {
			return receipt, errors.New("plugin configuration not confirmed")
		}
	}
	// An empty installed list is not sufficient evidence for uninstall. Check
	// that the exact marketplace still advertises this entry as uninstalled.
	fresh, err := c.plugins(uninstall)
	if err != nil {
		return receipt, err
	}
	after, e := selectPlugin(fresh, p.ID)
	if e != nil || after.Path != p.Path || after.Market != p.Market || after.Installed == uninstall || (!install && !uninstall && after.Enabled != enable) {
		return receipt, errors.New("plugin state not confirmed")
	}
	if g.access(device) != grant {
		return response{}, errDenied
	}
	return receipt, nil
}
