//go:build !windows && !darwin && !linux

package main

import (
	"net"
	"os"
)

func unixPeerCredentials(net.Conn) (int, uint32, bool, error) {
	return 0, 0, false, nil
}

func unixProcessPath(int) (string, error) {
	return "", os.ErrInvalid
}
