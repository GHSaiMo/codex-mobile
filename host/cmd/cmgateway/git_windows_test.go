package main

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

func TestInstalledGitUsesFixedExecutable(t *testing.T) {
	root := filepath.Join(t.TempDir(), "Git With Spaces")
	dir := filepath.Join(root, "cmd")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	exe := filepath.Join(dir, "git.exe")
	if got := installedGit(root); got != "" {
		t.Fatal(got)
	}
	if err := os.WriteFile(exe, []byte("test-only"), 0600); err != nil {
		t.Fatal(err)
	}
	if got := installedGit(root); got != exe {
		t.Fatalf("did not find git.exe, %q", got)
	}
	for _, bad := range []string{"", ".", `C:Git`, `\Git`, `\\test.invalid\share\Git`, `\\?\C:\Git`, root + `\..\Git With Spaces`} {
		if installedGit(bad) != "" {
			t.Errorf("accepted %q", bad)
		}
	}
}

func TestWindowsGitWithoutLoginPath(t *testing.T) {
	if os.Getenv("MODEX_WINDOWS_INTEGRATION") != "1" {
		t.Skip("requires installed Git for Windows")
	}
	dir := t.TempDir()
	exe, err := exec.LookPath("git.exe")
	if err != nil {
		t.Fatal(err)
	}
	if err := exec.Command(exe, "init", "--quiet", dir).Run(); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "readme.md"), []byte("ok"), 0600); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", os.Getenv("SystemRoot")+`\System32`)
	if _, err := exec.LookPath("git.exe"); err == nil {
		t.Skip("system directory contains a separate Git installation")
	}
	files, err := indexedFiles(context.Background(), dir, documentPath)
	if err != nil || len(files) != 1 || files[0] != "readme.md" {
		t.Fatalf("login agent could not index Markdown: %v, %v", files, err)
	}
}
