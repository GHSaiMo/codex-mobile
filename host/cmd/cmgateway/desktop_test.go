package main

import (
	"encoding/json"
	"os"
	"strings"
	"testing"
)

func TestDesktopLaunchEnvironment(t *testing.T) {
	t.Setenv("CODEX_APP_SERVER_USE_LOCAL_DAEMON", "0")
	t.Setenv("CODEX_APP_SERVER_WS_URL", "ws://localhost:1")
	t.Setenv("CODEX_CLI_PATH", "old")
	cmd := desktopCommand("/tmp/test-home/.codex-mobile")
	if cmd.Path != gui || cmd.Dir != "/tmp/test-home" {
		t.Fatal("incorrect desktop path")
	}
	if os.Getenv("CODEX_APP_SERVER_USE_LOCAL_DAEMON") != "0" {
		t.Fatal("modified parent environment")
	}
	env := "\n" + strings.Join(cmd.Env, "\n") + "\n"
	for _, value := range []string{"CODEX_APP_SERVER_USE_LOCAL_DAEMON=1", "CODEX_CLI_PATH=/tmp/test-home/.codex-mobile/bin/cm-desktop", "CM_REAL_CODEX=" + cli, "CM_RUNTIME_DIR=/tmp/test-home/.codex-mobile/run"} {
		if !strings.Contains(env, "\n"+value+"\n") {
			t.Fatal(value)
		}
	}
	if strings.Contains(env, "\nCODEX_APP_SERVER_WS_URL=") || strings.Count(env, "\nCODEX_CLI_PATH=") != 1 {
		t.Fatal("ambiguous backend selection")
	}
}

func TestLocalDiagnostics(t *testing.T) {
	o := Overview{Connected: true, pid: 572100, endpoint: "private-path"}
	if !strings.Contains(o.describe(), "尚未确认") {
		t.Fatal("a daemon alone does not verify a GUI connection")
	}
	data, err := json.Marshal(o)
	if err != nil || strings.Contains(string(data), "572100") || strings.Contains(string(data), "private-path") {
		t.Fatal("diagnostic detail leaked")
	}
}
