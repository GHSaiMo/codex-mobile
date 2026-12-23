package main

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestMCPDetailsAreOptIn(t *testing.T) {
	var s mcpStatus
	if err := json.Unmarshal([]byte(`{
  "name":"release","environmentId":"internal-environment","runtimeStatus":"connected","httpUrl":"internal-url",
  "toolsError":"internal-error","serverInfo":{"version":"1.0.0","title":"internal-title"},
  "tools":{"deploy":{"description":"Review only","inputSchema":{"properties":{
    "optional":{"type":["null","boolean"]},"target":{"type":"string","default":"internal-default","description":"internal-doc"}
  },"required":["target"]},"_meta":{"internal":true}}}
 }`), &s); err != nil {
		t.Fatal(err)
	}
	for _, allow := range []bool{false, true} {
		v := s.entry(allow)
		b, _ := json.Marshal(v)
		if strings.Contains(string(b), "internal") || strings.Contains(string(b), "Review only") != allow || strings.Contains(string(b), "target") != allow {
			t.Fatal("metadata leak or omission")
		}
		if len(v.Options) != 1 || v.Options[0] != "deploy" || v.Server.State != "connected" {
			t.Fatal("wrong tool list")
		}
		if allow {
			params := v.Server.Tools[0].Parameters
			if len(params) != 2 || !params[0].Required || params[0].Name != "target" || params[0].Type != "string" || params[1].Type != "" {
				t.Error("wrong parameter types or ordering")
			}
		}
	}
	s.RuntimeStatus = ""
	if s.entry(true).Server.State != "unknown" {
		t.Fatal("assumed cached tools imply a live connection")
	}
	first := s.entry(false).ID
	s.EnvironmentID = "another"
	if s.entry(false).ID == first {
		t.Fatal("merged environments")
	}
}
