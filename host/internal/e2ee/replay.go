package e2ee

import (
	"container/list"
	"strings"
	"sync"
	"time"
)

const (
	// DefaultReplayWindow is the allowed clock skew between client and gateway.
	DefaultReplayWindow = 5 * time.Minute
	// DefaultReplayMaxEntries caps sliding-window LRU memory usage.
	DefaultReplayMaxEntries = 16384

	ErrReplayRequired  = "e2ee_replay_required"
	ErrReplayInvalidID = "e2ee_replay_invalid_id"
	ErrReplayClockSkew = "e2ee_replay_clock_skew"
	ErrReplayDetected  = "e2ee_replay_detected"
)

type replayEntry struct {
	key       string
	deviceID  string
	tsMs      int64
	expiresAt time.Time
}

// ReplayGuard enforces a timestamp window plus bounded LRU deduplication over
// authenticated (deviceID, reqID) pairs to block ciphertext replay attacks.
type ReplayGuard struct {
	window     time.Duration
	ttl        time.Duration
	maxEntries int
	nowFunc    func() time.Time

	mu         sync.Mutex
	order      *list.List
	index      map[string]*list.Element
	evictFloor map[string]int64
}

// NewReplayGuard creates a ReplayGuard with ±5m window, 10m TTL, and 16384 max entries.
func NewReplayGuard() *ReplayGuard {
	return NewReplayGuardWithOptions(DefaultReplayWindow, DefaultReplayMaxEntries, nil)
}

// NewReplayGuardWithOptions creates a ReplayGuard with custom parameters.
func NewReplayGuardWithOptions(window time.Duration, maxEntries int, nowFunc func() time.Time) *ReplayGuard {
	if window <= 0 {
		window = DefaultReplayWindow
	}
	if maxEntries <= 0 {
		maxEntries = DefaultReplayMaxEntries
	}
	if nowFunc == nil {
		nowFunc = time.Now
	}
	return &ReplayGuard{
		window:     window,
		// Cover the inclusive ±window acceptance range plus UnixMilli() truncation
		// so a timestamp accepted at t0+window cannot be replayed at t0+2*window.
		ttl:        window*2 + time.Second,
		maxEntries: maxEntries,
		nowFunc:    nowFunc,
		order:      list.New(),
		index:      make(map[string]*list.Element, 256),
		evictFloor: make(map[string]int64),
	}
}

// Check validates tsMs within ±window and atomically records (deviceID, reqID) if unseen.
func (g *ReplayGuard) Check(deviceID, reqID string, tsMs int64) (string, int64) {
	now := g.nowFunc()
	nowMs := now.UnixMilli()

	reqID = strings.TrimSpace(reqID)
	if len(reqID) < 8 || len(reqID) > 128 {
		return ErrReplayInvalidID, nowMs
	}
	if tsMs <= 0 {
		return ErrReplayClockSkew, nowMs
	}
	diff := nowMs - tsMs
	if diff < 0 {
		diff = -diff
	}
	if diff > g.window.Milliseconds() {
		return ErrReplayClockSkew, nowMs
	}

	deviceID = strings.TrimSpace(deviceID)
	key := deviceID + "\x00" + reqID

	g.mu.Lock()
	defer g.mu.Unlock()

	g.pruneExpiredLocked(now)

	if floor, ok := g.evictFloor[deviceID]; ok && tsMs <= floor {
		return ErrReplayDetected, nowMs
	}
	if elem, exists := g.index[key]; exists {
		ent := elem.Value.(replayEntry)
		if now.Before(ent.expiresAt) {
			return ErrReplayDetected, nowMs
		}
		g.order.Remove(elem)
		delete(g.index, key)
	}
	for g.order.Len() >= g.maxEntries {
		front := g.order.Front()
		if front == nil {
			break
		}
		old := front.Value.(replayEntry)
		g.order.Remove(front)
		delete(g.index, old.key)
		if now.Before(old.expiresAt) && old.tsMs > g.evictFloor[old.deviceID] {
			g.evictFloor[old.deviceID] = old.tsMs
		}
	}
	elem := g.order.PushBack(replayEntry{
		key:       key,
		deviceID:  deviceID,
		tsMs:      tsMs,
		expiresAt: now.Add(g.ttl),
	})
	g.index[key] = elem
	return "", nowMs
}

func (g *ReplayGuard) pruneExpiredLocked(now time.Time) {
	if len(g.evictFloor) > 0 {
		minAccept := now.UnixMilli() - g.window.Milliseconds()
		for dev, floor := range g.evictFloor {
			if floor < minAccept {
				delete(g.evictFloor, dev)
			}
		}
	}
	for {
		front := g.order.Front()
		if front == nil {
			return
		}
		ent := front.Value.(replayEntry)
		if now.Before(ent.expiresAt) {
			return
		}
		g.order.Remove(front)
		delete(g.index, ent.key)
	}
}
