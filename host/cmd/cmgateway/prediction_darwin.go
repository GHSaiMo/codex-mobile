package main

import (
	"context"
	"net"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/sys/unix"
)

// Only use a sibling of the verified App Server endpoint in this gateway's
// private launch directory. The CLI can redirect rpc.sock to a temporary
// location, so use the original path and verify the adapter's actual parent.
func (c *rpc) predictionSocket(ctx context.Context, dir string) net.Conn {
	run := filepath.Dir(c.endpoint)
	root := filepath.Join(dir, "run")
	if c.pid <= 1 || !filepath.IsAbs(root) || filepath.Dir(run) != root ||
		!strings.HasPrefix(filepath.Base(run), "run-") || c.endpoint != filepath.Join(run, "rpc.sock") {
		return nil
	}
	path := filepath.Join(run, "pred.sock")
	for _, p := range []string{path, run, root} {
		kind := os.ModeDir
		if p == path {
			kind = os.ModeSocket
		}
		if info, err := os.Lstat(p); err != nil || info.Mode().Type() != kind || !private(p, kind) {
			return nil
		}
	}
	conn, err := (&net.Dialer{Timeout: 150 * time.Millisecond}).DialContext(ctx, "unix", path)
	if err != nil {
		return nil
	}
	if !predictionPeer(conn.(*net.UnixConn), c.pid) {
		conn.Close()
		return nil
	}
	return conn
}

// The shared desktop runs cm-desktop --cm-transport as a child of the
// specific signed App Server already authenticated by dial.
func predictionPeer(conn *net.UnixConn, serverPID int) bool {
	raw, err := conn.SyscallConn()
	if err != nil {
		return false
	}
	var peer int
	err = raw.Control(func(fd uintptr) {
		cred, e := unix.GetsockoptXucred(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERCRED)
		if e == nil && cred.Uid == uint32(os.Geteuid()) {
			peer, _ = unix.GetsockoptInt(int(fd), unix.SOL_LOCAL, unix.LOCAL_PEERPID)
		}
	})
	if err != nil || peer <= 1 {
		return false
	}
	info, err := unix.SysctlKinfoProc("kern.proc.pid", peer)
	return err == nil && int(info.Proc.P_pid) == peer && int(info.Eproc.Ppid) == serverPID
}
