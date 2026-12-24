//go:build darwin || linux || windows

package main

import "testing"

func TestServerArgs(t *testing.T) {
	for _, a := range [][]string{
		{"app-server"},
		{"-c", "features.code_mode_host=true", "app-server", "--analytics-default-enabled", "-c", "analytics.enabled=false", "--mcp-launch-cwd", "sample", "unused", "/tmp", "--plugin-mcp-launch-cwd", "demo", "unused", "/tmp"},
	} {
		if !isDefaultServer(a) {
			t.Errorf("missed %q", a)
		}
	}
	for _, a := range [][]string{
		{"exec", "app-server"}, {"app-server", "--help"}, {"app-server", "daemon", "version"}, {"app-server", "--listen", "off"},
		{"app-server", "--print-startup-config"}, {"app-server", "--startup-oauth"}, {"app-server", "--startup-sign-out"},
		{"app-server", "--mcp-launch-cwd", "test", "unused"}, {"-c", "app-server"}, {"app-server", "proxy"}, {"app-server", "--stdio"},
	} {
		if isDefaultServer(a) {
			t.Errorf("should pass through %q", a)
		}
	}
}
