package main

import (
	"os"
	"path/filepath"
	"testing"

	"codex-mobile/host/internal/winlaunch"
	"golang.org/x/sys/windows/registry"
)

// Never broadcast environment changes or touch the actual login environment.
func TestWindowsLaunchPreference(t *testing.T) {
	base, err := os.MkdirTemp("", "mx")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(base)
	dir := filepath.Join(base, "app")
	if !winlaunch.SocketFits(dir) {
		t.Skip("temporary path exceeds Windows socket limit")
	}
	if err := prepareGateway(dir); err != nil {
		t.Fatal(err)
	}
	if err := windowsCommand(dir, "prepare"); err != nil {
		t.Fatal(err)
	}
	adapter := winlaunch.Adapter(dir)
	if err := os.WriteFile(adapter, []byte("fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	root := registry.CURRENT_USER
	id := "Software\\Modex-test-" + random(12)
	notifications := 0
	env := windowsEnvironment{user: root, machine: root, userPath: id + "-user", machinePath: id + "-system", notify: func() bool { notifications++; return true }}
	open := func(path string) registry.Key {
		k, exists, e := registry.CreateKey(root, path, registry.QUERY_VALUE|registry.SET_VALUE)
		if e != nil || exists {
			t.Fatal("create isolated test key", e)
		}
		t.Cleanup(func() {
			k.Close()
			if e := registry.DeleteKey(root, path); e != nil {
				t.Error(e)
			}
		})
		return k
	}
	user, system := open(env.userPath), open(env.machinePath)
	g := gateway{dir: dir}
	run := func(action string) launchReport { return g.windowsProfile(action, env) }
	expect := func(want string) {
		t.Helper()
		value, exists, e := lookupValue(root, env.userPath, cliVariable)
		if e != nil || exists != (want != "") || value != want {
			t.Fatal("unexpected CLI setting", value, exists, e)
		}
	}
	if run("status").Enabled || run("restore").Active {
		t.Fatal("activated without opt-in")
	}
	for _, c := range []struct {
		k    registry.Key
		name string
	}{{user, cliVariable}, {system, cliVariable}, {user, "CODEX_APP_SERVER_WS_URL"}, {user, "CODEX_APP_RUNTIME_CLI_PATH"}, {system, "CODEX_APP_SERVER_USE_LOCAL_DAEMON"}} {
		if err := c.k.SetStringValue(c.name, "mine"); err != nil {
			t.Fatal(err)
		}
		if run("enable").Ready || winlaunch.Requested(dir) {
			t.Fatalf("overrode %s", c.name)
		}
		if v, _, e := c.k.GetStringValue(c.name); e != nil || v != "mine" {
			t.Fatal("replaced custom value")
		}
		if err := c.k.DeleteValue(c.name); err != nil {
			t.Fatal(err)
		}
	}
	if !run("enable").Active || !winlaunch.Requested(dir) || !run("status").Active || !run("restore").Ready || notifications != 1 {
		t.Fatal("enable or restore is not idempotent")
	}
	expect(adapter)
	if err := user.DeleteValue(cliVariable); err != nil {
		t.Fatal(err)
	}
	if run("status").Active || !run("restore").Active {
		t.Fatal("restore missing variable")
	}
	expect(adapter)
	if !run("disable").Ready || winlaunch.Requested(dir) || run("restore").Active {
		t.Fatal("lost opt-out")
	}
	expect("")
	if !run("enable").Active {
		t.Fatal("cannot reapply")
	}
	if err := user.SetStringValue(cliVariable, "new custom"); err != nil {
		t.Fatal(err)
	}
	if run("restore").Ready || !run("disable").Ready {
		t.Fatal("changed CLI must not be replaced or removed")
	}
	expect("new custom")
}
