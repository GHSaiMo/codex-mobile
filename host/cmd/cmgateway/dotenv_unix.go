//go:build !windows

package main

import (
	"os"
	"syscall"
)

func openVerifiedDotEnvFile(path string) (*os.File, bool) {
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	if err != nil {
		return nil, false
	}
	fi, err := f.Stat()
	if err != nil || !fi.Mode().IsRegular() {
		_ = f.Close()
		return nil, false
	}
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok || st.Uid != uint32(os.Getuid()) {
		_ = f.Close()
		return nil, false
	}
	if fi.Mode().Perm()&0077 != 0 {
		_ = f.Chmod(0600)
	}
	return f, true
}
