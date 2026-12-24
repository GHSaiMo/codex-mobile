// Package protocolcheck compares the documented method inventory with an
// optional pair of local schema exports. Tests never contact an App Server.
package protocolcheck

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type method struct {
	role string
	name string
}

func TestInventory(t *testing.T) {
	data, err := os.ReadFile(filepath.Join("..", "..", "..", "docs", "APP_SERVER.md"))
	if err != nil {
		t.Fatal(err)
	}
	sections := map[string]string{
		"Client requests": "ClientRequest", "Other client requests": "ClientRequest",
		"Server requests": "ServerRequest", "Server notifications": "ServerNotification",
		"Client notification": "ClientNotification",
	}
	catalog := map[method]bool{} // true for experimental-only
	var role string
	for _, line := range strings.Split(string(data), "\n") {
		if title, ok := strings.CutPrefix(line, "## "); ok {
			role = sections[title]
		}
		if role == "" || !strings.HasPrefix(line, "| ") ||
			strings.HasPrefix(line, "| ---") || strings.HasPrefix(line, "| Surface |") {
			continue
		}
		fields := strings.Split(line, "|")
		if len(fields) != 6 {
			t.Fatalf("expected four columns in %q", line)
		}
		for i, names := range fields[2:4] {
			if strings.TrimSpace(names) == "·" {
				continue
			}
			for _, word := range strings.Fields(names) {
				name := strings.Trim(word, "`")
				if word != "`"+name+"`" || name == "" {
					t.Fatalf("invalid method %q", word)
				}
				m := method{role, name}
				if _, ok := catalog[m]; ok {
					t.Errorf("duplicate %s %s", role, name)
				}
				catalog[m] = i == 1
			}
		}
	}
	root := os.Getenv("MODEX_SCHEMA_DIR")
	for _, export := range []struct {
		dir      string
		expected map[string]int
	}{
		{"default", map[string]int{"ClientRequest": 111, "ServerRequest": 10, "ClientNotification": 1, "ServerNotification": 88}},
		{"experimental", map[string]int{"ClientRequest": 197, "ServerRequest": 10, "ClientNotification": 1, "ServerNotification": 88}},
	} {
		t.Run(export.dir, func(t *testing.T) {
			listed := map[method]bool{}
			counts := map[string]int{}
			for m, experimentalOnly := range catalog {
				if !experimentalOnly || export.dir == "experimental" {
					listed[m] = true
					counts[m.role]++
				}
			}
			for role, count := range export.expected {
				if counts[role] != count {
					t.Errorf("%s count = %d, review the %d-entry baseline", role, counts[role], count)
				}
			}
			if root == "" {
				return
			}
			file := filepath.Join(root, export.dir, "codex_app_server_protocol.schemas.json")
			data, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			var schema struct{ Definitions map[string]json.RawMessage }
			if err := json.Unmarshal(data, &schema); err != nil {
				t.Fatal(err)
			}
			for role := range export.expected {
				var union struct {
					OneOf []struct {
						Properties struct{ Method struct{ Enum []string } }
					}
				}
				if err := json.Unmarshal(schema.Definitions[role], &union); err != nil {
					t.Fatalf("%s: %v", role, err)
				}
				for _, entry := range union.OneOf {
					options := entry.Properties.Method.Enum
					if len(options) != 1 {
						t.Fatalf("unexpected method definition in %s", role)
					}
					m := method{role, options[0]}
					if !listed[m] {
						t.Errorf("new, moved or duplicate %s %s", role, m.name)
					}
					delete(listed, m)
				}
			}
			for m := range listed {
				t.Errorf("missing or moved %s %s", m.role, m.name)
			}
		})
	}
}
