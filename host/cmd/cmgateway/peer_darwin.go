//go:build darwin

package main

import (
	"bytes"
	"errors"
	"net"
	"os"

	"golang.org/x/sys/unix"
)

func unixPeerCredentials(conn net.Conn) (pid int, uid uint32, supported bool, err error) {
	uc, ok := conn.(*net.UnixConn)
	if !ok || uc == nil {
		return 0, 0, false, nil
	}
	rc, err := uc.SyscallConn()
	if err != nil {
		return 0, 0, true, err
	}
	var peerPID int
	var cred *unix.Xucred
	var sockErr error
	if err := rc.Control(func(fd uintptr) {
		peerPID, sockErr = unix.GetsockoptInt(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERPID)
		if sockErr != nil {
			return
		}
		cred, sockErr = unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
	}); err != nil {
		return 0, 0, true, err
	}
	if sockErr != nil {
		return 0, 0, true, sockErr
	}
	if cred == nil {
		return 0, 0, true, errors.New("missing peer credentials")
	}
	return peerPID, cred.Uid, true, nil
}

// unixProcessPath reads the executable path directly from the Darwin kernel
// via kern.procargs2 without spawning /bin/ps. Callers fall back to /bin/ps
// only if sysctl fails (e.g. hardened runtime restrictions).
func unixProcessPath(pid int) (string, error) {
	raw, err := unix.SysctlRaw("kern.procargs2", pid)
	if err != nil || len(raw) <= 4 {
		if err == nil {
			err = os.ErrInvalid
		}
		return "", err
	}
	rest := raw[4:]
	nul := bytes.IndexByte(rest, 0)
	if nul <= 0 {
		return "", os.ErrInvalid
	}
	return string(rest[:nul]), nil
}
