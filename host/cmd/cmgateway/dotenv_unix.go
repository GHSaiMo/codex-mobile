//go:build !windows

package main

import (
	"os"
	"syscall"
)

func verifyAndRestrictDotEnvFile(path string, fi os.FileInfo) bool {
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok || st.Uid != uint32(os.Getuid()) {
		return false
	}
	if fi.Mode().Perm()&0077 != 0 {
		_ = os.Chmod(path, 0600)
	}
	return true
}
