package winlaunch

import (
	"net"
	"os"
	"path/filepath"
	"testing"
)

func TestPruneRuns(t *testing.T) {
	root, err := os.MkdirTemp("", "mx")
	if err != nil {
		t.Fatal(err)
	}
	defer os.RemoveAll(root)
	root = filepath.Join(root, "run")
	if err := CreatePrivate(root, false); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(root, "run-ABCDEFGHIJ")
	if err := CreatePrivate(dir, false); err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(dir, "rpc.sock")
	if len(path) > 102 {
		t.Skip("long temporary path")
	}
	release, err := ClaimRun(dir)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte("regular file"), 0600); err != nil {
		t.Fatal(err)
	}
	PruneRuns(root)
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	sock, err := net.ListenUnix("unix", &net.UnixAddr{Name: path, Net: "unix"})
	if err != nil {
		t.Fatal(err)
	}
	sock.SetUnlinkOnClose(false)
	sock.Close()
	PruneRuns(root)
	if !Private(path, os.ModeSocket) {
		t.Fatal("removed socket while adapter still owned the run")
	}
	release()
	other := filepath.Join(dir, "unexpected")
	if err := os.WriteFile(other, nil, 0600); err != nil {
		t.Fatal(err)
	}
	PruneRuns(root)
	if !Private(path, os.ModeSocket) {
		t.Fatal("modified an unexpected directory")
	}
	if err := os.Remove(other); err != nil {
		t.Fatal(err)
	}
	PruneRuns(root)
	if _, err := os.Lstat(dir); !os.IsNotExist(err) {
		t.Fatal("abandoned run remained", err)
	}
}
