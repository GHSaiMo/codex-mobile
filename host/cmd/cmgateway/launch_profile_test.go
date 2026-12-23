package main

import (
	"errors"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"testing"

	"codex-mobile/host/internal/maclaunch"
)

type testLogin struct {
	env    map[string]string
	writes int
	fail   bool
}

func (l *testLogin) command(args ...string) (string, error) {
	switch args[0] {
	case "managername":
		return "Aqua", nil
	case "manageruid":
		return strconv.Itoa(os.Getuid()), nil
	case "getenv":
		return l.env[args[1]], nil
	case "setenv":
		if l.fail {
			return "", errors.New("rejected by login service")
		}
		l.writes++
		l.env[args[1]] = args[2]
	case "unsetenv":
		l.writes++
		delete(l.env, args[1])
	}
	return "", nil
}
func launchTestDir(t *testing.T) string {
	t.Helper()
	d, err := os.MkdirTemp("/tmp", "cm-p-")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.RemoveAll(d) })
	for _, sub := range []string{"run", "bin"} {
		if err := os.Mkdir(filepath.Join(d, sub), 0700); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.WriteFile(maclaunch.Adapter(d), nil, 0700); err != nil {
		t.Fatal(err)
	}
	return d
}
func TestLoginRestoreAndOptOut(t *testing.T) {
	d := launchTestDir(t)
	l := testLogin{env: map[string]string{}}
	run := func(op string) launchReport { return applyProfile(d, op, l.command) }
	if run("status").Active || l.writes != 0 {
		t.Fatal("status mutated environment")
	}
	if !run("enable").Active || l.env[cliVariable] != maclaunch.Adapter(d) || len(l.env) != 1 {
		t.Fatal("unexpected GUI environment")
	}
	if !run("restore").Active || l.writes != 1 {
		t.Fatal("unnecessary rewrite")
	}
	l.env = map[string]string{}
	if run("status").Active || l.writes != 1 {
		t.Fatal("unverified activation")
	}
	if !run("restore").Active || l.writes != 2 {
		t.Fatal("new session did not restore")
	}
	if !run("disable").Ready || len(l.env) != 0 || maclaunch.Requested(d) {
		t.Fatal("disable failed")
	}
	if run("restore").Active || l.writes != 3 {
		t.Fatal("opt-out not respected")
	}
	l.fail = true
	if run("enable").Active || !maclaunch.Requested(d) {
		t.Fatal("claimed success despite failure or lost preference")
	}
	l.fail = false
	if !run("restore").Active {
		t.Fatal("failed to recover")
	}
	l.env[cliVariable] = "/custom/path"
	if run("restore").Active || !run("disable").Ready || l.env[cliVariable] != "/custom/path" {
		t.Fatal("overwrote external setting")
	}
}
func TestLoginConflicts(t *testing.T) {
	d := launchTestDir(t)
	for _, k := range []string{cliVariable, "CODEX_APP_SERVER_WS_URL"} {
		l := testLogin{env: map[string]string{k: "external"}}
		if applyProfile(d, "enable", l.command).Active || l.writes != 0 || maclaunch.Requested(d) {
			t.Fatal("replaced custom config")
		}
	}
	l := testLogin{env: map[string]string{}}
	if err := os.Remove(maclaunch.Adapter(d)); err != nil {
		t.Fatal(err)
	}
	if applyProfile(d, "enable", l.command).Active || l.writes != 0 {
		t.Fatal("missing adapter installed")
	}
}
func TestSocketReplacement(t *testing.T) {
	d := launchTestDir(t)
	socket := func(n string) net.Listener {
		sub := filepath.Join(d, "run", "run-"+n)
		if err := os.Mkdir(sub, 0700); err != nil {
			t.Fatal(err)
		}
		s, err := net.Listen("unix", filepath.Join(sub, "rpc.sock"))
		if err != nil {
			t.Fatal(err)
		}
		return s
	}
	a := socket("a")
	before := socketSet(d)
	a.Close()
	if before == "" || socketSet(d) != "" {
		t.Fatal("missing exit transition")
	}
	b := socket("b")
	defer b.Close()
	if after := socketSet(d); after == before || after == "" {
		t.Fatal("missed replacement")
	}
}
