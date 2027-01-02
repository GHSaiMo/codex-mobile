//go:build !darwin

package main

import (
	"context"
	"net"
)

func (*rpc) predictionSocket(context.Context, string) net.Conn { return nil }
