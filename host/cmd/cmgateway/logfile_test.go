package main

import (
	"bytes"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

func TestRotatingLogWriterRotatesAndTailReadsCleanly(t *testing.T) {
	dir := t.TempDir()
	if err := prepareState(dir); err != nil {
		t.Fatal(err)
	}
	logPath := gatewayLogPath(dir)
	rw, err := openRotatingLog(logPath, 128)
	if err != nil {
		t.Fatal(err)
	}
	for i := 1; i <= 12; i++ {
		if _, err := fmt.Fprintf(rw, "line-%02d: slow probe total=700ms\n", i); err != nil {
			t.Fatal(err)
		}
	}
	if err := rw.Close(); err != nil {
		t.Fatal(err)
	}

	if runtime.GOOS != "windows" {
		fi, err := os.Stat(logPath)
		if err != nil {
			t.Fatal(err)
		}
		if fi.Mode().Perm() != 0600 {
			t.Fatalf("expected 0600 log permissions, got %o", fi.Mode().Perm())
		}
	}
	if _, err := os.Stat(logPath + ".1"); err != nil {
		t.Fatalf("expected rotated backup file %s.1: %v", logPath, err)
	}

	tail, err := readGatewayLogTail(dir, 2)
	if err != nil {
		t.Fatal(err)
	}
	lines := strings.Split(strings.TrimRight(tail, "\n"), "\n")
	if len(lines) != 2 || !strings.Contains(lines[1], "line-12") {
		t.Fatalf("unexpected tail lines: %q", tail)
	}

	var out bytes.Buffer
	if err := runModexLogs(dir, []string{"-n", "1"}, &out); err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(out.String(), "line-12") {
		t.Fatalf("expected line-12 in modex logs output, got %q", out.String())
	}

	out.Reset()
	if err := runModexLogs(dir, []string{"--path"}, &out); err != nil {
		t.Fatal(err)
	}
	if strings.TrimSpace(out.String()) != logPath {
		t.Fatalf("expected --path %q, got %q", logPath, out.String())
	}
}

func TestRotatingLogRejectsSymlink(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("symlink check is Unix-specific")
	}
	dir := t.TempDir()
	target := filepath.Join(dir, "target.txt")
	if err := os.WriteFile(target, []byte("x"), 0600); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(dir, "gateway.log")
	if err := os.Symlink(target, link); err != nil {
		t.Fatal(err)
	}
	if _, err := openRotatingLog(link, 1024); err == nil {
		t.Fatal("expected symlink log path to be rejected")
	}
}
