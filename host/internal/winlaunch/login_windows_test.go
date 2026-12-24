package winlaunch

import (
	"crypto/rand"
	"golang.org/x/sys/windows/registry"
	"os"
	"path/filepath"
	"testing"
)

func TestAgentLoginOwnership(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "Test Gateway")
	if e := CreateContainer(dir); e != nil {
		t.Fatal(e)
	}
	for _, sub := range []string{"state", "bin"} {
		if e := CreatePrivate(filepath.Join(dir, sub), false); e != nil {
			t.Fatal(e)
		}
	}
	l, e := Lock(dir, "agent.lock")
	if e != nil {
		t.Fatal(e)
	}
	if other, e := Lock(dir, "agent.lock"); e == nil {
		other.Close()
		t.Fatal("second supervisor acquired lock")
	}
	l.Close()
	if l, e = Lock(dir, "agent.lock"); e != nil {
		t.Fatal(e)
	}
	l.Close()
	for _, file := range []string{Agent(dir), filepath.Join(dir, "bin", "cmgateway.exe")} {
		if err := os.WriteFile(file, []byte("test"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	path := "Software\\Modex-test-" + rand.Text()
	k, exists, err := registry.CreateKey(registry.CURRENT_USER, path, registry.QUERY_VALUE|registry.SET_VALUE)
	if err != nil || exists {
		t.Fatal("create isolated registry key", err)
	}
	defer func() {
		k.Close()
		if e := registry.DeleteKey(registry.CURRENT_USER, path); e != nil {
			t.Error(e)
		}
	}()
	for _, enable := range []bool{true, true, false, false} {
		if err := setLogin(dir, path, enable); err != nil {
			t.Fatal(err)
		}
		if ok, e := loginEnabled(dir, path); e != nil || ok != enable {
			t.Fatal("unexpected login state", e)
		}
		if enable {
			if v, _, e := k.GetStringValue(RunName); e != nil || v != "\""+Agent(dir)+"\"" {
				t.Fatal("expected exact quoted path")
			}
		}
	}
	if err := k.SetStringValue(RunName, RunCommand(dir)+" other"); err != nil {
		t.Fatal(err)
	}
	if setLogin(dir, path, true) == nil || setLogin(dir, path, false) == nil {
		t.Fatal("accepted name collision")
	}
	if v, _, e := k.GetStringValue(RunName); e != nil || v != RunCommand(dir)+" other" {
		t.Fatal("modified foreign value")
	}
}
