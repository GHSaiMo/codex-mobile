//go:build !windows

package e2ee

import (
	"fmt"
	"io"
	"os"
	"syscall"
)

// readPrivateFileNoFollow opens path without following symlinks, verifies it is
// a regular file owned by the current UID, restricts permissions to 0600 on the
// open descriptor, and reads up to maxBytes.
func readPrivateFileNoFollow(path string, maxBytes int64) ([]byte, error) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	fi, err := f.Stat()
	if err != nil {
		return nil, err
	}
	if !fi.Mode().IsRegular() {
		return nil, fmt.Errorf("not a regular file: %s", path)
	}
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok || st.Uid != uint32(os.Getuid()) {
		return nil, fmt.Errorf("file not owned by current user: %s", path)
	}
	if fi.Mode().Perm()&0077 != 0 {
		_ = f.Chmod(0600)
	}
	data, err := io.ReadAll(io.LimitReader(f, maxBytes+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > maxBytes {
		return nil, fmt.Errorf("file exceeds maximum size: %s", path)
	}
	return data, nil
}
