package main

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestLoadDotEnvParsesAndRespectsPrecedence(t *testing.T) {
	dir := t.TempDir()
	envFile := filepath.Join(dir, ".env")
	content := "\uFEFF# Modex gateway config\n" +
		"MODEX_RELAY_DISPATCHER=https://relay.example.test # inline comment\n" +
		"export MODEX_RELAY_DISABLE=\"1\"\n" +
		"MODEX_INBOX_DIR='/tmp/modex inbox'\n" +
		"MODEX_STT_MODEL=whisper-1\n" +
		"PATH=/tmp/evil\n" +
		"CODEX_CLI_PATH=/tmp/evil-codex\n" +
		"DYLD_INSERT_LIBRARIES=/tmp/evil.dylib\n" +
		"INVALID-KEY=1\n"
	if err := os.WriteFile(envFile, []byte(content), 0644); err != nil {
		t.Fatal(err)
	}

	t.Setenv("MODEX_ENV", "")
	t.Setenv("MODEX_RELAY_DISPATCHER", "")
	t.Setenv("MODEX_RELAY_DISABLE", "")
	t.Setenv("MODEX_INBOX_DIR", "")
	t.Setenv("MODEX_STT_MODEL", "existing-model")
	t.Setenv("CODEX_CLI_PATH", "")
	t.Setenv("DYLD_INSERT_LIBRARIES", "")
	origPath := os.Getenv("PATH")

	loaded := loadDotEnv(dir)
	if len(loaded) != 3 {
		t.Fatalf("expected 3 loaded keys, got %v", loaded)
	}
	if got := os.Getenv("MODEX_RELAY_DISPATCHER"); got != "https://relay.example.test" {
		t.Fatalf("MODEX_RELAY_DISPATCHER = %q", got)
	}
	if got := os.Getenv("MODEX_RELAY_DISABLE"); got != "1" {
		t.Fatalf("MODEX_RELAY_DISABLE = %q", got)
	}
	if got := os.Getenv("MODEX_INBOX_DIR"); got != "/tmp/modex inbox" {
		t.Fatalf("MODEX_INBOX_DIR = %q", got)
	}
	if got := os.Getenv("MODEX_STT_MODEL"); got != "existing-model" {
		t.Fatalf("existing process env must win, got %q", got)
	}
	if got := os.Getenv("PATH"); got != origPath {
		t.Fatalf("PATH must never be overwritten by .env")
	}
	if got := os.Getenv("CODEX_CLI_PATH"); got != "" {
		t.Fatalf("CODEX_CLI_PATH must be blocked, got %q", got)
	}
	if got := os.Getenv("DYLD_INSERT_LIBRARIES"); got != "" {
		t.Fatalf("DYLD_* must be blocked, got %q", got)
	}
	if runtime.GOOS != "windows" {
		fi, err := os.Stat(envFile)
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != 0600 {
			t.Fatalf("expected .env chmod 0600, got %o", fi.Mode().Perm())
		}
	}
}

func TestLoadDotEnvCustomOverrideAndSymlinkRejection(t *testing.T) {
	dir := t.TempDir()
	baseEnv := filepath.Join(dir, ".env")
	customEnv := filepath.Join(dir, "custom.env")
	if err := os.WriteFile(baseEnv, []byte("MODEX_RELAY_DISPATCHER=https://base.example.test\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(customEnv, []byte("MODEX_RELAY_DISPATCHER=https://custom.example.test\n"), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("MODEX_ENV", customEnv)
	t.Setenv("MODEX_RELAY_DISPATCHER", "")

	loadDotEnv(dir)
	if got := os.Getenv("MODEX_RELAY_DISPATCHER"); got != "https://custom.example.test" {
		t.Fatalf("MODEX_ENV must take precedence over dir/.env, got %q", got)
	}

	if runtime.GOOS != "windows" {
		symDir := t.TempDir()
		target := filepath.Join(dir, "real.env")
		if err := os.WriteFile(target, []byte("MODEX_RELAY_DISABLE=true\n"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.Symlink(target, filepath.Join(symDir, ".env")); err != nil {
			t.Fatal(err)
		}
		t.Setenv("MODEX_ENV", "")
		t.Setenv("MODEX_RELAY_DISABLE", "")
		loadDotEnv(symDir)
		if got := os.Getenv("MODEX_RELAY_DISABLE"); got != "" {
			t.Fatalf("symlink .env must be ignored, got %q", got)
		}
	}
}
