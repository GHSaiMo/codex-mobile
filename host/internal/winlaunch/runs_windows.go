package winlaunch

import (
	"os"
	"path/filepath"
	"regexp"
)

const runLock = "owner.lock"

var runName = regexp.MustCompile("^run-[A-Z2-7]{10}$")

// The packaged desktop can terminate its adapter without running defers.
// The kernel still releases this lock. Acquire it before binding rpc.sock.
func ClaimRun(dir string) (func(), error) {
	if !Private(dir, os.ModeDir) {
		return nil, os.ErrPermission
	}
	p := filepath.Join(dir, runLock)
	f, err := lockFile(p, os.O_CREATE|os.O_EXCL)
	if err != nil {
		return nil, err
	}
	return func() {
		f.Close()
		// Keep the marker if Windows has not finished releasing the socket.
		if _, err := os.Lstat(filepath.Join(dir, "rpc.sock")); os.IsNotExist(err) {
			_ = os.Remove(p)
		}
	}, nil
}

// PruneRuns requires both the adapter's ownership marker and a socket.
// This skips older installations, incomplete startups, and all live adapters.
// A failed connection or a time limit alone never authorizes deletion.
func PruneRuns(root string) {
	if !Private(root, os.ModeDir) {
		return
	}
	entries, err := os.ReadDir(root)
	if err != nil {
		return
	}
	for _, e := range entries {
		if !e.IsDir() || !runName.MatchString(e.Name()) {
			continue
		}
		dir := filepath.Join(root, e.Name())
		if !Private(dir, os.ModeDir) {
			continue
		}
		socket := filepath.Join(dir, "rpc.sock")
		marker := filepath.Join(dir, runLock)
		if !Private(socket, os.ModeSocket) || !Private(marker, 0) {
			continue
		}
		f, err := lockFile(marker, 0)
		if err != nil {
			continue
		}
		entries, err := os.ReadDir(dir)
		removed := err == nil && len(entries) == 2 && Private(socket, os.ModeSocket) && os.Remove(socket) == nil
		f.Close()
		if removed {
			_ = os.Remove(marker)
			_ = os.Remove(dir)
		}
	}
}
