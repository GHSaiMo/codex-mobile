//go:build darwin || linux

package main

import (
	"os"
	"path/filepath"
	"testing"
)

func TestRuntimeDir(t *testing.T) {
	d := t.TempDir()
	if err := os.Chmod(d, 0700); err != nil {
		t.Fatal(err)
	}
	if err := privateDir(d); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(d, "link")
	if err := os.Symlink(d, link); err != nil {
		t.Fatal(err)
	}
	if privateDir(link) == nil || privateDir(".") == nil {
		t.Fatal("invalid path accepted")
	}
	if err := os.Chmod(d, 0755); err != nil {
		t.Fatal(err)
	}
	if privateDir(d) == nil {
		t.Fatal("accepted non-private directory")
	}
}
