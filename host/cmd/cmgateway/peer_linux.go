//go:build linux

package main

import (
	"fmt"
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
	var cred *unix.Ucred
	var sockErr error
	if err := rc.Control(func(fd uintptr) {
		cred, sockErr = unix.GetsockoptUcred(int(fd), unix.SOL_SOCKET, unix.SO_PEERCRED)
	}); err != nil {
		return 0, 0, true, err
	}
	if sockErr != nil {
		return 0, 0, true, sockErr
	}
	if cred == nil {
		return 0, 0, true, os.ErrInvalid
	}
	return int(cred.Pid), cred.Uid, true, nil
}

func unixProcessPath(pid int) (string, error) {
	return os.Readlink(fmt.Sprintf("/proc/%d/exe", pid))
}
