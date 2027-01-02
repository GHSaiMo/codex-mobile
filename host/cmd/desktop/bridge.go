//go:build darwin || linux || windows

package main

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"net"
	"strings"
	"syscall"
	"time"

	"github.com/gorilla/websocket"
)

const maxMessage = 100 << 20

// Match ordinary local app-server invocations only. Startup, login, maintenance,
// explicit transports, and any unrecognized modes stay with the original CLI.
func isDefaultServer(argv []string) bool {
	found := false
	for i := 0; i < len(argv); i++ {
		arg := argv[i]
		switch {
		case arg == "app-server" && !found:
			found = true
		case arg == "--mcp-launch-cwd" || arg == "--plugin-mcp-launch-cwd":
			i += 3
			if i >= len(argv) {
				return false
			}
		case arg == "-c" || arg == "--config" || arg == "--enable" || arg == "--disable" || arg == "--log-dir" || arg == "--forced-login-method":
			i++
			if i >= len(argv) {
				return false
			}
		case strings.HasPrefix(arg, "--config=") || strings.HasPrefix(arg, "--enable=") || strings.HasPrefix(arg, "--disable="):
		case arg == "--analytics-default-enabled" || arg == "--strict-config":
		default:
			return false
		}
	}
	return found
}

func bridgeInput(ws *websocket.Conn, in io.Reader, observe func([]byte)) error {
	sc := bufio.NewScanner(in)
	sc.Buffer(make([]byte, 64<<10), maxMessage+2)
	for sc.Scan() {
		line := sc.Bytes()
		if len(bytes.TrimSpace(line)) == 0 {
			continue
		}
		if len(line) > maxMessage {
			return errors.New("oversize stdio frame")
		}
		if observe != nil {
			observe(line)
		}
		if err := ws.WriteMessage(websocket.TextMessage, line); err != nil {
			return err
		}
	}
	return sc.Err()
}

func bridgeOutput(ws *websocket.Conn, out io.Writer, observe func([]byte)) error {
	ws.SetReadLimit(maxMessage)
	for {
		kind, p, err := ws.ReadMessage()
		if err != nil {
			return err
		}
		if kind != websocket.TextMessage || bytes.ContainsAny(p, "\r\n") {
			return errors.New("unexpected frame for JSONL")
		}
		if observe != nil {
			observe(p)
		}
		if _, err := out.Write(append(p, '\n')); err != nil {
			return err
		}
	}
}

func connect(ctx context.Context, path string) (*websocket.Conn, error) {
	d := websocket.Dialer{HandshakeTimeout: 2 * time.Second, NetDialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", path)
	}}
	for {
		ws, _, err := d.DialContext(ctx, "ws://localhost/rpc", nil)
		if err == nil {
			return ws, nil
		}
		if !errors.Is(err, syscall.ENOENT) && !errors.Is(err, syscall.ECONNREFUSED) {
			return nil, err
		}
		select {
		case <-ctx.Done():
			return nil, ctx.Err()
		case <-time.After(25 * time.Millisecond):
		}
	}
}
