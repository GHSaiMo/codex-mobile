// Package relay implements the Modex zero-knowledge reverse-tunnel pool client
// (relay_v1 over WSS + yamux) feeding an isolated in-process net.Listener.
package relay

import (
	"context"
	"errors"
	"io"
	"net"
	"sync"
	"time"
)

const (
	// HeaderPoolMaxConns is returned by modex-relay on HTTP 101 to advertise multi-conn pool capacity.
	HeaderPoolMaxConns = "X-Modex-Relay-Pool-Max"

	defaultStreamEnqueueTimeout = 2 * time.Second
	yamuxMaxWriteChunkBytes     = 64 << 10
)

type chunkedWriteConn struct {
	net.Conn
	maxChunk int
}

func newChunkedWriteConn(conn net.Conn, maxChunk int) net.Conn {
	if conn == nil || maxChunk <= 0 {
		return conn
	}
	return &chunkedWriteConn{Conn: conn, maxChunk: maxChunk}
}

func (c *chunkedWriteConn) Write(p []byte) (int, error) {
	if len(p) <= c.maxChunk {
		return c.Conn.Write(p)
	}
	written := 0
	for written < len(p) {
		end := written + c.maxChunk
		if end > len(p) {
			end = len(p)
		}
		n, err := c.Conn.Write(p[written:end])
		written += n
		if err != nil {
			return written, err
		}
		if n == 0 {
			return written, io.ErrShortWrite
		}
	}
	return written, nil
}

type relayAddr string

func (a relayAddr) Network() string { return "modex-relay" }
func (a relayAddr) String() string  { return string(a) }

// StreamListener is an in-process net.Listener fed strictly by multiplexed yamux streams
// from the reverse relay pool, creating an unspoofable boundary for RelayGuardMiddleware.
type StreamListener struct {
	mu             sync.RWMutex
	isClosed       bool
	ch             chan net.Conn
	closeOnce      sync.Once
	closed         chan struct{}
	enqueueTimeout time.Duration
}

// NewStreamListener returns a ready-to-serve listener for relay streams.
func NewStreamListener() *StreamListener {
	return &StreamListener{
		ch:     make(chan net.Conn, 128),
		closed: make(chan struct{}),
	}
}

// Enqueue hands an accepted yamux stream to the listening http.Server.
func (l *StreamListener) Enqueue(conn net.Conn) bool {
	return l.EnqueueContext(context.Background(), conn)
}

// EnqueueContext enqueues conn with a bounded timeout and cancellation check.
func (l *StreamListener) EnqueueContext(ctx context.Context, conn net.Conn) bool {
	if ctx == nil {
		ctx = context.Background()
	}
	l.mu.RLock()
	if l.isClosed {
		l.mu.RUnlock()
		_ = conn.Close()
		return false
	}
	select {
	case <-l.closed:
		l.mu.RUnlock()
		_ = conn.Close()
		return false
	case l.ch <- conn:
		l.mu.RUnlock()
		return true
	default:
	}

	timeout := l.enqueueTimeout
	if timeout <= 0 {
		timeout = defaultStreamEnqueueTimeout
	}
	timer := time.NewTimer(timeout)
	defer timer.Stop()

	select {
	case <-l.closed:
		l.mu.RUnlock()
		_ = conn.Close()
		return false
	case <-ctx.Done():
		l.mu.RUnlock()
		_ = conn.Close()
		return false
	case l.ch <- conn:
		l.mu.RUnlock()
		return true
	case <-timer.C:
		l.mu.RUnlock()
		_ = conn.Close()
		return false
	}
}

func (l *StreamListener) Accept() (net.Conn, error) {
	select {
	case <-l.closed:
		return nil, net.ErrClosed
	case c := <-l.ch:
		return c, nil
	}
}

func (l *StreamListener) Close() error {
	l.closeOnce.Do(func() {
		close(l.closed)
		l.mu.Lock()
		l.isClosed = true
		l.mu.Unlock()
		for {
			select {
			case c := <-l.ch:
				_ = c.Close()
			default:
				return
			}
		}
	})
	return nil
}

func (l *StreamListener) Addr() net.Addr {
	return relayAddr("modex-relay://in-process")
}

// ErrPoolExhausted indicates all relay pool nodes are currently unreachable.
var ErrPoolExhausted = errors.New("all relay pool nodes unreachable")
