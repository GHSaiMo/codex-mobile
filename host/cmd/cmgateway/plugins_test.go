package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func examplePlugin() pluginRecord {
	p := pluginRecord{
		ID: "local-release@approved", Name: "local-release", Market: "approved", Path: fixturePath("/private/fixture/marketplace.json"),
		Installed: true, Enabled: true, Availability: "AVAILABLE", InstallPolicy: "AVAILABLE", LocalVersion: "1.0.0",
		Source: json.RawMessage(`{"type":"local","path":"/private/fixture/plugin"}`),
	}
	p.Interface.DisplayName = "Release"
	return p
}
func TestPluginGrantsAndSelector(t *testing.T) {
	p := examplePlugin()
	a := access{Scope: "*", Account: "acct", SkillAdmin: true, MCPDetails: true, Review: true}
	layer := pluginLayer{Version: "config-version"}
	enabled := true
	layer.Config.Plugins = map[string]struct{ Enabled *bool }{p.ID: {Enabled: &enabled}}
	if v := p.row(a, layer); v.Plugin.Package || v.Plugin.Toggle || v.Version != "" {
		t.Fatal("implicit grant")
	}
	for _, kind := range []string{"enablePlugin", "disablePlugin", "installPlugin", "uninstallPlugin"} {
		req := action{Kind: kind, RequestID: random(16), Entry: p.ID, Version: p.revision(layer.Version)}
		if req.validate() != nil {
			t.Fatal(kind)
		}
		g := gateway{peers: []device{{ID: "phone", Access: a}}}
		if _, err := g.mutate("phone", a, req); err != errDenied {
			t.Errorf("%s without grant: %v", kind, err)
		}
		if req.pluginAllowed(access{Scope: "one", Account: "acct", PluginAdmin: true, PluginLifecycle: true}) {
			t.Error("single thread grant")
		}
		if req.pluginAllowed(access{Scope: "*", PluginAdmin: true}) != (kind == "enablePlugin" || kind == "disablePlugin") {
			t.Error("config and package permissions overlap")
		}
		if req.pluginAllowed(access{Scope: "*", PluginLifecycle: true}) != (kind == "installPlugin" || kind == "uninstallPlugin") {
			t.Error("package and config permissions overlap")
		}
		req.Text = "other/path"
		if req.validate() != errInput {
			t.Error("accepted path")
		}
		req.Text = ""
		req.Thread = "other"
		if req.validate() != errInput {
			t.Error("accepted thread")
		}
	}
	a.PluginAdmin = true
	r := p.row(a, layer)
	if !r.Plugin.Toggle || r.Plugin.Package || r.Version == "" {
		t.Fatal("toggle not offered")
	}
	encoded, _ := json.Marshal(r)
	if strings.Contains(string(encoded), "private") || strings.Contains(string(encoded), "config-version") {
		t.Fatal("metadata leak")
	}
	enabled = false
	if p.row(a, layer).Plugin.Toggle {
		t.Fatal("effective state differs from user layer")
	}
	if r.Version == p.revision("new-version") {
		t.Fatal("missing configuration precondition")
	}
	local := p.selector()
	if len(local) != 2 || local["marketplacePath"] != p.Path || local["pluginName"] != p.Name {
		t.Fatal("local selector")
	}
	p.Path = ""
	if s := p.selector(); len(s) != 2 || s["remoteMarketplaceName"] != p.Market || s["pluginName"] != p.Name {
		t.Fatal("remote selector")
	}
	if r.Version == p.revision(layer.Version) {
		t.Fatal("changed source")
	}
}
func TestPluginPoliciesAndAmbiguity(t *testing.T) {
	p := examplePlugin()
	if _, err := selectPlugin([]pluginRecord{p, p}, p.ID); err != errChanged {
		t.Fatal("ambiguous plugin")
	}
	for _, change := range []func(*pluginRecord){
		func(p *pluginRecord) { p.InstallPolicy = "INSTALLED_BY_DEFAULT" },
		func(p *pluginRecord) { p.InstallPolicySource = "WORKSPACE_SETTING" },
		func(p *pluginRecord) { p.Availability = "DISABLED_BY_ADMIN" },
		func(p *pluginRecord) { p.DisabledReason = "plan_not_eligible" },
		func(p *pluginRecord) { p.MustShowInstallationInterstitial = true },
		func(p *pluginRecord) { p.Path = "relative" },
		func(p *pluginRecord) { p.Name = `name".other`; p.ID = p.Name + "@" + p.Market },
		func(p *pluginRecord) { p.ID = "different@approved" },
	} {
		next := p
		change(&next)
		if _, err := selectPlugin([]pluginRecord{next}, next.ID); err != errChanged {
			t.Fatal("unsafe configuration target")
		}
		r := next.row(access{Scope: "*", PluginAdmin: true, PluginLifecycle: true}, pluginLayer{})
		if r.Plugin.Toggle || r.Plugin.Package || r.Version != "" || r.Plugin.Restriction == "" {
			t.Error("unexpected write controls")
		}
	}
}
