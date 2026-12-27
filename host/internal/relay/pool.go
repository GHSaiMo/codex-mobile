package relay

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/tls"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/gorilla/websocket"
	"github.com/hashicorp/yamux"
)

const (
	// DefaultDispatcherURL is the Modex relay dispatcher control plane.
	DefaultDispatcherURL = "https://dispatcher.modex.page"

	defaultConnsPerNode          = 3
	maxConnsPerNode              = 4
	defaultRefreshInterval       = 6 * time.Hour
	defaultAuthRefreshCooldown   = 2 * time.Minute
	defaultReprobeInterval       = 20 * time.Minute
	defaultHealthPingInterval    = 1 * time.Minute
	defaultDegradedPingThreshold = 450 * time.Millisecond
	defaultDegradedCooldown      = 10 * time.Minute
	defaultDegradedBusyCooldown  = 2 * time.Minute
	severeCongestionMinRTT       = 600 * time.Millisecond
	severeCongestionMinDelta     = 150 * time.Millisecond
	probeSamplesPerNode          = 3
	probeAttemptTimeout          = 2000 * time.Millisecond
	probeSingleLossPenalty       = 100 * time.Millisecond
	probeSevereLossPenalty       = 1000 * time.Millisecond
	probeColdSpikeCutoff         = 900 * time.Millisecond
	probeColdSpikeMaxPenalty     = 200 * time.Millisecond
	fallbackPriorityThreshold    = 900
)

func isFallbackNode(n NodeConfig) bool {
	return n.Priority >= fallbackPriorityThreshold
}

// NodeConfig represents a single Modex relay node returned by dispatcher.modex.page.
type NodeConfig struct {
	ID        string `json:"id"`
	Region    string `json:"region"`
	Priority  int    `json:"priority"`
	Endpoint  string `json:"endpoint"`
	HealthURL string `json:"health_url"`
	Subdomain string `json:"subdomain"`
	URL       string `json:"url"`
	Token     string `json:"token"`
}

// LoadOrCreateMachineID loads or persists a stable 32-byte hex machine ID under stateDir
// so this host keeps a deterministic r-{sid}.<node>.modex.page subdomain across restarts.
func LoadOrCreateMachineID(stateDir string) (string, error) {
	path := filepath.Join(stateDir, "relay_machine_id")
	if b, err := os.ReadFile(path); err == nil {
		s := strings.TrimSpace(string(b))
		if len(s) >= 16 && len(s) <= 256 {
			_ = os.Chmod(path, 0600)
			return s, nil
		}
	}
	raw := make([]byte, 24)
	if _, err := rand.Read(raw); err != nil {
		return "", err
	}
	id := "modex-" + hex.EncodeToString(raw)
	f, err := os.CreateTemp(stateDir, ".relay-mid-")
	if err != nil {
		return "", err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	if err := f.Chmod(0600); err != nil {
		_ = f.Close()
		return "", err
	}
	if _, err := f.WriteString(id + "\n"); err != nil {
		_ = f.Close()
		return "", err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return "", err
	}
	if err := f.Close(); err != nil {
		return "", err
	}
	if err := os.Rename(tmp, path); err != nil {
		return "", err
	}
	return id, nil
}

// RegisterNodes calls POST <dispatcherURL>/api/tunnel/register to obtain signed mdxr1.* tokens
// for all healthy Modex relay nodes sorted by the caller's geographic region.
func RegisterNodes(ctx context.Context, dispatcherURL, machineID string, client *http.Client) ([]NodeConfig, error) {
	base := strings.TrimRight(strings.TrimSpace(dispatcherURL), "/")
	if base == "" {
		base = DefaultDispatcherURL
	}
	if len(strings.TrimSpace(machineID)) < 16 {
		return nil, errors.New("machine_id must be at least 16 characters")
	}
	if client == nil {
		client = &http.Client{Timeout: 12 * time.Second}
	}
	payload, _ := json.Marshal(map[string]string{"machine_id": strings.TrimSpace(machineID)})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, base+"/api/tunnel/register", bytes.NewReader(payload))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", "Modex-Gateway/1.0")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 256<<10))
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("dispatcher register HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(raw)))
	}
	var parsed struct {
		RelayNodes []NodeConfig `json:"relay_nodes"`
	}
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return nil, err
	}
	if len(parsed.RelayNodes) == 0 {
		return nil, errors.New("dispatcher returned empty relay_nodes")
	}
	return parsed.RelayNodes, nil
}

// PoolConfig configures a multi-VPS Modex reverse-tunnel pool client.
type PoolConfig struct {
	Nodes                 []NodeConfig
	Listener              *StreamListener
	ConnsPerNode          int
	RefreshInterval       time.Duration
	AuthRefreshCooldown   time.Duration
	ReprobeInterval       time.Duration
	HealthPingInterval    time.Duration
	DegradedPingThreshold time.Duration
	RefreshFunc           func(ctx context.Context) ([]NodeConfig, error)
	OnEndpointChanged     func(node NodeConfig)
	OnConnected           func(node NodeConfig)
	ProbeClient           *http.Client
	Logger                *slog.Logger
}

// PoolProvider maintains concurrent multiplexed WSS+yamux tunnels to the optimal Modex relay node.
type PoolProvider struct {
	cfg                   PoolConfig
	logger                *slog.Logger
	connsPerNode          int
	authRefreshCooldown   time.Duration
	reprobeInterval       time.Duration
	healthPingInterval    time.Duration
	degradedPingThreshold time.Duration

	mu           sync.RWMutex
	nodes        []NodeConfig
	nodesVersion uint64
	activeNode   NodeConfig
	activeRTT    time.Duration
	connected    bool
	running      bool
	runID        uint64
	cancel       context.CancelFunc
	epochID      uint64
	epochCancel  context.CancelFunc
	done         chan struct{}
	degradeCh    chan struct{}
	sessions     map[*yamux.Session]struct{}

	authRefreshMu   sync.Mutex
	lastAuthRefresh time.Time
}

type dialHTTPError struct {
	StatusCode int
	Err        error
}

func (e *dialHTTPError) Error() string { return e.Err.Error() }
func (e *dialHTTPError) Unwrap() error { return e.Err }

func isAuthRejectedErr(err error) bool {
	var he *dialHTTPError
	return errors.As(err, &he) && he.StatusCode == http.StatusUnauthorized
}

// NewPoolProvider initializes a multi-node relay pool provider.
func NewPoolProvider(cfg PoolConfig) (*PoolProvider, error) {
	if cfg.Listener == nil {
		return nil, errors.New("relay pool requires non-nil StreamListener")
	}
	var valid []NodeConfig
	for _, n := range cfg.Nodes {
		if strings.TrimSpace(n.Endpoint) != "" && strings.TrimSpace(n.Token) != "" && strings.TrimSpace(n.URL) != "" {
			valid = append(valid, n)
		}
	}
	if len(valid) == 0 {
		return nil, errors.New("relay pool has no valid nodes")
	}
	if cfg.RefreshInterval <= 0 {
		cfg.RefreshInterval = defaultRefreshInterval
	}
	if cfg.AuthRefreshCooldown <= 0 {
		cfg.AuthRefreshCooldown = defaultAuthRefreshCooldown
	}
	if cfg.ReprobeInterval <= 0 {
		cfg.ReprobeInterval = defaultReprobeInterval
	}
	if cfg.HealthPingInterval <= 0 {
		cfg.HealthPingInterval = defaultHealthPingInterval
	}
	if cfg.DegradedPingThreshold <= 0 {
		cfg.DegradedPingThreshold = defaultDegradedPingThreshold
	}
	connsPerNode := cfg.ConnsPerNode
	if connsPerNode <= 0 {
		connsPerNode = defaultConnsPerNode
	}
	if connsPerNode > maxConnsPerNode {
		connsPerNode = maxConnsPerNode
	}
	logger := cfg.Logger
	if logger == nil {
		logger = slog.Default()
	}
	initial := valid[0]
	for _, n := range valid {
		if !isFallbackNode(n) {
			initial = n
			break
		}
	}
	return &PoolProvider{
		cfg:                   cfg,
		logger:                logger,
		connsPerNode:          connsPerNode,
		authRefreshCooldown:   cfg.AuthRefreshCooldown,
		reprobeInterval:       cfg.ReprobeInterval,
		healthPingInterval:    cfg.HealthPingInterval,
		degradedPingThreshold: cfg.DegradedPingThreshold,
		nodes:                 valid,
		activeNode:            initial,
		degradeCh:             make(chan struct{}, 1),
		sessions:              make(map[*yamux.Session]struct{}),
	}, nil
}

// PublicURL returns the active HTTPS relay base URL (e.g. "https://r-a1b2c3d4.hk1.modex.page").
func (p *PoolProvider) PublicURL() string {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.activeNode.URL
}

// Connected reports whether at least one yamux relay session is live right now.
func (p *PoolProvider) Connected() bool {
	p.mu.RLock()
	defer p.mu.RUnlock()
	for s := range p.sessions {
		if !s.IsClosed() {
			return true
		}
	}
	return false
}

// ActiveNode returns the currently selected relay node snapshot.
func (p *PoolProvider) ActiveNode() NodeConfig {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return p.activeNode
}

// Start runs initial RTT probing and launches the supervised pool loops.
func (p *PoolProvider) Start(ctx context.Context) error {
	if ctx == nil {
		ctx = context.Background()
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	p.mu.Lock()
	if p.running {
		p.mu.Unlock()
		return nil
	}
	runCtx, cancel := context.WithCancel(ctx)
	done := make(chan struct{})
	p.runID++
	runID := p.runID
	p.cancel = cancel
	p.done = done
	p.running = true
	nodesSnap := append([]NodeConfig(nil), p.nodes...)
	p.mu.Unlock()

	bestNode, bestRTT := p.selectFastestNode(runCtx, nodesSnap)

	p.mu.Lock()
	if !p.running || p.done != done || p.runID != runID || runCtx.Err() != nil {
		if p.done == done {
			p.running = false
			p.cancel = nil
			p.done = nil
		}
		p.mu.Unlock()
		cancel()
		close(done)
		return runCtx.Err()
	}
	changed := p.activeNode.URL != bestNode.URL || p.activeNode.Endpoint != bestNode.Endpoint
	p.activeNode = bestNode
	if bestRTT > 0 {
		p.activeRTT = bestRTT
	}
	p.mu.Unlock()
	if changed && p.cfg.OnEndpointChanged != nil {
		p.cfg.OnEndpointChanged(bestNode)
	}

	go p.supervise(runCtx, done, runID)
	if p.cfg.RefreshFunc != nil {
		go p.refreshLoop(runCtx)
	}
	go p.reprobeLoop(runCtx)
	go p.healthWatchdogLoop(runCtx)
	return nil
}

// Stop closes all active tunnel sessions and stops background goroutines.
func (p *PoolProvider) Stop() {
	p.mu.Lock()
	if !p.running {
		p.mu.Unlock()
		return
	}
	cancel := p.cancel
	epochCancel := p.epochCancel
	done := p.done
	p.running = false
	p.cancel = nil
	p.epochCancel = nil
	p.epochID++
	p.done = nil
	p.mu.Unlock()

	if epochCancel != nil {
		epochCancel()
	}
	if cancel != nil {
		cancel()
	}
	p.closeAllSessions()
	if done != nil {
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}
}

func (p *PoolProvider) addSession(s *yamux.Session) {
	p.mu.Lock()
	p.sessions[s] = struct{}{}
	p.connected = true
	p.mu.Unlock()
}

func (p *PoolProvider) removeSession(s *yamux.Session) {
	p.mu.Lock()
	delete(p.sessions, s)
	p.connected = len(p.sessions) > 0
	p.mu.Unlock()
}

func (p *PoolProvider) activeSessionCount() int {
	p.mu.RLock()
	defer p.mu.RUnlock()
	n := 0
	for s := range p.sessions {
		if !s.IsClosed() {
			n++
		}
	}
	return n
}

func (p *PoolProvider) totalNumStreams() int {
	p.mu.RLock()
	defer p.mu.RUnlock()
	total := 0
	for s := range p.sessions {
		if !s.IsClosed() {
			total += s.NumStreams()
		}
	}
	return total
}

func (p *PoolProvider) closeAllSessions() {
	p.mu.Lock()
	list := make([]*yamux.Session, 0, len(p.sessions))
	for s := range p.sessions {
		list = append(list, s)
	}
	epochCancel := p.epochCancel
	p.mu.Unlock()

	if epochCancel != nil {
		epochCancel()
	}
	for _, s := range list {
		_ = s.Close()
	}
}

// Take the version before issuing a dispatcher request or probing alternatives.
// The node list is replaced as a whole and never modified in place.
type nodeSnapshot struct {
	nodes   []NodeConfig
	active  NodeConfig
	version uint64
}

func (p *PoolProvider) nodeSnapshot() nodeSnapshot {
	p.mu.RLock()
	defer p.mu.RUnlock()
	return nodeSnapshot{nodes: p.nodes, active: p.activeNode, version: p.nodesVersion}
}

type nodeProbeResult struct {
	node      NodeConfig
	rtt       time.Duration
	medianRTT time.Duration
	successes int
	attempts  int
	ok        bool
	idx       int
}

func (r nodeProbeResult) hadLoss() bool    { return r.attempts > 0 && r.successes < r.attempts }
func (r nodeProbeResult) severeLoss() bool { return r.attempts >= 2 && r.successes <= 1 }

type indexedNode struct {
	idx  int
	node NodeConfig
}

func sortProbeResults(results []nodeProbeResult) {
	sort.Slice(results, func(i, j int) bool {
		if results[i].ok != results[j].ok {
			return results[i].ok
		}
		if results[i].ok && results[j].ok {
			if results[i].severeLoss() != results[j].severeLoss() {
				return !results[i].severeLoss()
			}
			if isFallbackNode(results[i].node) != isFallbackNode(results[j].node) {
				return !isFallbackNode(results[i].node)
			}
			if results[i].rtt != results[j].rtt {
				return results[i].rtt < results[j].rtt
			}
		} else {
			if isFallbackNode(results[i].node) != isFallbackNode(results[j].node) {
				return !isFallbackNode(results[i].node)
			}
		}
		return results[i].idx < results[j].idx
	})

	if len(results) <= 1 || !results[0].ok {
		return
	}
	bestRTT := results[0].rtt
	bestSevere := results[0].severeLoss()
	bestFallback := isFallbackNode(results[0].node)
	winnerPos := 0
	for i := 1; i < len(results); i++ {
		if !results[i].ok ||
			results[i].severeLoss() != bestSevere ||
			isFallbackNode(results[i].node) != bestFallback ||
			results[i].rtt-bestRTT > 15*time.Millisecond {
			break
		}
		if results[i].idx < results[winnerPos].idx {
			winnerPos = i
		}
	}
	if winnerPos > 0 {
		winner := results[winnerPos]
		copy(results[1:winnerPos+1], results[0:winnerPos])
		results[0] = winner
	}
}

func (p *PoolProvider) selectFastestNode(ctx context.Context, nodes []NodeConfig) (NodeConfig, time.Duration) {
	results := p.probeAllNodes(ctx, nodes)
	if len(results) == 0 {
		return nodes[0], 0
	}
	best := results[0]
	if best.ok {
		p.logger.Info("[ModexRelay] selected relay node",
			"node", best.node.ID, "region", best.node.Region,
			"rtt_ms", best.rtt.Milliseconds(),
			"ok", fmt.Sprintf("%d/%d", best.successes, best.attempts))
		return best.node, best.rtt
	}
	return best.node, 0
}

func (p *PoolProvider) probeNodeGroup(ctx context.Context, group []indexedNode) []nodeProbeResult {
	if len(group) == 0 {
		return nil
	}
	probeCtx, cancel := context.WithTimeout(ctx, 5500*time.Millisecond)
	defer cancel()
	if len(group) == 1 {
		return []nodeProbeResult{p.probeNode(probeCtx, group[0].node, group[0].idx)}
	}
	ch := make(chan nodeProbeResult, len(group))
	for _, it := range group {
		go func(item indexedNode) {
			ch <- p.probeNode(probeCtx, item.node, item.idx)
		}(it)
	}
	results := make([]nodeProbeResult, 0, len(group))
	for range group {
		results = append(results, <-ch)
	}
	sortProbeResults(results)
	return results
}

func (p *PoolProvider) probeAllNodes(ctx context.Context, nodes []NodeConfig) []nodeProbeResult {
	if len(nodes) == 0 {
		return nil
	}
	if len(nodes) == 1 {
		return []nodeProbeResult{p.probeNode(ctx, nodes[0], 0)}
	}
	var primary, fallback []indexedNode
	for i, n := range nodes {
		item := indexedNode{idx: i, node: n}
		if isFallbackNode(n) {
			fallback = append(fallback, item)
		} else {
			primary = append(primary, item)
		}
	}
	primaryResults := p.probeNodeGroup(ctx, primary)
	if len(primaryResults) > 0 && primaryResults[0].ok && !primaryResults[0].severeLoss() {
		return primaryResults
	}
	if len(fallback) == 0 {
		return primaryResults
	}
	fallbackResults := p.probeNodeGroup(ctx, fallback)
	combined := make([]nodeProbeResult, 0, len(primaryResults)+len(fallbackResults))
	combined = append(combined, primaryResults...)
	combined = append(combined, fallbackResults...)
	sortProbeResults(combined)
	return combined
}

func (p *PoolProvider) probeNode(ctx context.Context, node NodeConfig, idx int) nodeProbeResult {
	res := nodeProbeResult{node: node, idx: idx}
	healthURL := strings.TrimSpace(node.HealthURL)
	if healthURL == "" {
		return res
	}
	directRes := p.probeSeries(ctx, healthURL, false)
	directRes.node = node
	directRes.idx = idx
	if directRes.ok || p.cfg.ProbeClient != nil || ctx.Err() != nil {
		return directRes
	}
	if hasEnvProxyForURL(healthURL) {
		proxyRes := p.probeSeries(ctx, healthURL, true)
		proxyRes.node = node
		proxyRes.idx = idx
		if proxyRes.ok {
			return proxyRes
		}
	}
	return directRes
}

func (p *PoolProvider) probeSeries(ctx context.Context, healthURL string, useProxy bool) nodeProbeResult {
	client := p.cfg.ProbeClient
	if client == nil {
		tr := http.DefaultTransport.(*http.Transport).Clone()
		tr.DisableKeepAlives = false
		tr.MaxIdleConnsPerHost = 2
		if useProxy {
			tr.Proxy = http.ProxyFromEnvironment
		} else {
			tr.Proxy = nil
		}
		if tr.TLSClientConfig == nil {
			tr.TLSClientConfig = &tls.Config{MinVersion: tls.VersionTLS12}
		}
		client = &http.Client{
			Transport:     tr,
			CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
		}
		defer tr.CloseIdleConnections()
	}

	var (
		rtts             []time.Duration
		coldRTT          time.Duration
		attempts         int
		consecutiveFails int
	)
	for i := 0; i < probeSamplesPerNode; i++ {
		if ctx.Err() != nil {
			break
		}
		attempts++
		aCtx, cancel := context.WithTimeout(ctx, probeAttemptTimeout)
		rtt, ok := p.probeOnce(aCtx, client, healthURL)
		cancel()
		if ok {
			consecutiveFails = 0
			if len(rtts) == 0 {
				coldRTT = rtt
			}
			rtts = append(rtts, rtt)
		} else {
			consecutiveFails++
			if consecutiveFails >= 2 && rtt >= 1500*time.Millisecond {
				break
			}
		}
	}
	res := nodeProbeResult{attempts: attempts, successes: len(rtts), ok: len(rtts) > 0}
	if !res.ok {
		return res
	}
	res.medianRTT = medianDuration(rtts)
	res.rtt = scoreProbeSamples(rtts, coldRTT, attempts)
	return res
}

func scoreProbeSamples(rtts []time.Duration, coldRTT time.Duration, attempts int) time.Duration {
	if len(rtts) == 0 {
		return 0
	}
	var score time.Duration
	if len(rtts) >= 3 {
		warmMin, warmMax := rtts[1], rtts[1]
		for _, d := range rtts[2:] {
			if d < warmMin {
				warmMin = d
			}
			if d > warmMax {
				warmMax = d
			}
		}
		score = (warmMin + 3*warmMax) / 4
		if coldRTT > probeColdSpikeCutoff {
			extra := (coldRTT - probeColdSpikeCutoff) / 4
			if extra > probeColdSpikeMaxPenalty {
				extra = probeColdSpikeMaxPenalty
			}
			score += extra
		}
	} else if len(rtts) == 2 {
		if rtts[1] > rtts[0] {
			score = (rtts[0] + 3*rtts[1]) / 4
		} else {
			score = rtts[1]
		}
		if rtts[0] > probeColdSpikeCutoff {
			extra := (rtts[0] - probeColdSpikeCutoff) / 4
			if extra > probeColdSpikeMaxPenalty {
				extra = probeColdSpikeMaxPenalty
			}
			score += extra
		}
	} else {
		score = rtts[0]
	}

	failures := attempts - len(rtts)
	if failures >= 2 || (attempts >= 2 && len(rtts) == 1) {
		score += probeSevereLossPenalty
	} else if failures == 1 {
		score += probeSingleLossPenalty
	}
	if score <= 0 {
		score = time.Millisecond
	}
	return score
}

func medianDuration(vals []time.Duration) time.Duration {
	cp := append([]time.Duration(nil), vals...)
	sort.Slice(cp, func(i, j int) bool { return cp[i] < cp[j] })
	mid := len(cp) / 2
	if len(cp)%2 == 1 {
		return cp[mid]
	}
	return (cp[mid-1] + cp[mid]) / 2
}

func (p *PoolProvider) probeOnce(ctx context.Context, client *http.Client, healthURL string) (time.Duration, bool) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, healthURL, nil)
	if err != nil {
		return 0, false
	}
	start := time.Now()
	resp, err := client.Do(req)
	elapsed := time.Since(start)
	if err != nil {
		return elapsed, false
	}
	_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 4096))
	resp.Body.Close()
	return elapsed, resp.StatusCode == http.StatusOK
}

func hasEnvProxyForURL(rawURL string) bool {
	u, err := url.Parse(rawURL)
	if err != nil {
		return false
	}
	switch strings.ToLower(u.Scheme) {
	case "wss":
		u.Scheme = "https"
	case "ws":
		u.Scheme = "http"
	}
	proxyURL, err := http.ProxyFromEnvironment(&http.Request{URL: u})
	return err == nil && proxyURL != nil
}

func nextClientBackoff(failures int) time.Duration {
	if failures < 0 {
		failures = 0
	}
	if failures > 6 {
		failures = 6
	}
	base := 500 * time.Millisecond << failures
	if base > 30*time.Second {
		base = 30 * time.Second
	}
	var jb [1]byte
	if _, err := rand.Read(jb[:]); err == nil {
		delta := (int64(jb[0]) - 128) * int64(base) / 640
		base = time.Duration(int64(base) + delta)
	}
	if base < 300*time.Millisecond {
		base = 300 * time.Millisecond
	}
	return base
}

func (p *PoolProvider) supervise(ctx context.Context, done chan struct{}, runID uint64) {
	defer func() {
		p.mu.Lock()
		if p.done == done {
			p.running = false
			p.cancel = nil
			p.done = nil
		}
		p.mu.Unlock()
		close(done)
	}()

	consecutiveOnNode := 0
	backoffStep := 0
	failedNodes := make(map[string]struct{})

	for {
		if ctx.Err() != nil {
			return
		}
		node := p.ActiveNode()
		startedAt := time.Now()
		allDownOutage, err := p.runNodeEpochForRun(ctx, node, runID)
		if ctx.Err() != nil {
			return
		}

		if cur := p.ActiveNode(); cur.ID != node.ID || cur.Endpoint != node.Endpoint || cur.Token != node.Token {
			consecutiveOnNode = 0
			backoffStep = 0
			clear(failedNodes)
			continue
		}

		if isAuthRejectedErr(err) && p.cfg.RefreshFunc != nil {
			if p.refreshOnAuthRejected(ctx, node) {
				consecutiveOnNode = 0
				backoffStep = 0
				clear(failedNodes)
				continue
			}
		}

		if allDownOutage {
			consecutiveOnNode = 3
			backoffStep++
		} else if time.Since(startedAt) >= 30*time.Second || err == nil {
			consecutiveOnNode = 0
			backoffStep = 0
			clear(failedNodes)
		} else {
			consecutiveOnNode++
			backoffStep++
		}

		if consecutiveOnNode >= 3 {
			failedNodes[node.Endpoint] = struct{}{}
			snap := p.nodeSnapshot()
			if snap.active != node {
				consecutiveOnNode = 0
				backoffStep = 0
				clear(failedNodes)
				continue
			}
			if len(snap.nodes) > 1 {
				var unfailed, alternatives []NodeConfig
				for _, cand := range snap.nodes {
					if cand.ID != node.ID || cand.Endpoint != node.Endpoint {
						alternatives = append(alternatives, cand)
						if _, failed := failedNodes[cand.Endpoint]; !failed {
							unfailed = append(unfailed, cand)
						}
					}
				}
				candidates := unfailed
				if len(candidates) == 0 {
					clear(failedNodes)
					failedNodes[node.Endpoint] = struct{}{}
					candidates = alternatives
				}
				nextNode, nextRTT := p.selectFastestNode(ctx, candidates)
				if nextRTT > 0 && p.switchAfterProbe(ctx, snap, nextNode, nextRTT, nil) {
					p.logger.Warn("[ModexRelay] failing over to healthier node",
						"from", node.ID, "to", nextNode.ID, "rtt_ms", nextRTT.Milliseconds())
					consecutiveOnNode = 0
					backoffStep = 0
					continue
				}
			}
		}

		delay := nextClientBackoff(backoffStep)
		p.logger.Warn("[ModexRelay] relay disconnected, retrying", "node", node.ID, "err", err, "retry_in", delay.Round(100*time.Millisecond))
		timer := time.NewTimer(delay)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
	}
}

func shouldMigrateIdle(cur, best nodeProbeResult, degraded bool) bool {
	if !best.ok || best.node.ID == cur.node.ID {
		return false
	}
	if !isFallbackNode(cur.node) && isFallbackNode(best.node) && cur.ok && !cur.severeLoss() {
		return false
	}
	if isFallbackNode(cur.node) && !isFallbackNode(best.node) && best.ok && !best.severeLoss() {
		return true
	}
	if !cur.ok || (cur.severeLoss() && !best.severeLoss()) {
		return true
	}
	if cur.hadLoss() && !best.hadLoss() && best.rtt < cur.rtt {
		return true
	}
	if degraded {
		return cur.rtt-best.rtt >= 30*time.Millisecond && float64(best.rtt) < float64(cur.rtt)*0.75
	}
	return cur.rtt-best.rtt >= 50*time.Millisecond && float64(best.rtt) < float64(cur.rtt)*0.6
}

func shouldMigrateUnderSevereCongestion(cur, best nodeProbeResult) bool {
	if !best.ok || best.node.ID == cur.node.ID {
		return false
	}
	if !isFallbackNode(cur.node) && isFallbackNode(best.node) && cur.ok && !cur.severeLoss() {
		return false
	}
	if isFallbackNode(cur.node) && !isFallbackNode(best.node) && best.ok && !best.hadLoss() {
		return true
	}
	if !cur.ok || (cur.severeLoss() && !best.severeLoss()) {
		return true
	}
	return !best.hadLoss() &&
		cur.rtt >= severeCongestionMinRTT &&
		cur.rtt-best.rtt >= severeCongestionMinDelta &&
		float64(best.rtt) < float64(cur.rtt)*0.55
}

func (p *PoolProvider) evaluateAndMigrateIdle(ctx context.Context, snap nodeSnapshot, reason string, degraded bool) bool {
	nodes, curNode := snap.nodes, snap.active
	if len(nodes) <= 1 {
		return false
	}
	if p.totalNumStreams() != 0 && !degraded {
		return false
	}
	results := p.probeAllNodes(ctx, nodes)
	if len(results) == 0 || !results[0].ok || results[0].node.ID == curNode.ID {
		return false
	}
	best := results[0]
	var curRes nodeProbeResult
	foundCur := false
	for _, r := range results {
		if r.node.ID == curNode.ID && r.node.Endpoint == curNode.Endpoint {
			curRes = r
			foundCur = true
			break
		}
	}
	if !foundCur {
		if isFallbackNode(curNode) && !isFallbackNode(best.node) && best.ok && !best.severeLoss() {
			curRes = nodeProbeResult{node: curNode, ok: true}
		} else {
			curRes = p.probeNode(ctx, curNode, len(results))
		}
	}
	busyNow := p.totalNumStreams() != 0
	var migrate bool
	if busyNow {
		migrate = degraded && shouldMigrateUnderSevereCongestion(curRes, best)
	} else {
		migrate = shouldMigrateIdle(curRes, best, degraded)
	}
	if migrate && p.switchAfterProbe(ctx, snap, best.node, best.rtt, nil) {
		p.logger.Info("[ModexRelay] migrating to faster node",
			"reason", reason, "from", curNode.ID, "to", best.node.ID, "to_ms", best.rtt.Milliseconds())
		return true
	}
	return false
}

// A refresh can commit without changing the endpoint or token. Discarded
// responses must not consume the 401 cooldown. A replacement list stays
// private until we have selected its active node.
func (p *PoolProvider) applyRefreshedNodes(ctx context.Context, snap nodeSnapshot, fresh []NodeConfig, allowIdleMigrate bool) (changed, committed bool) {
	p.mu.Lock()
	if ctx.Err() != nil || p.nodesVersion != snap.version || p.activeNode != snap.active || len(fresh) == 0 {
		p.mu.Unlock()
		return false, false
	}
	cur := p.activeNode
	for _, n := range fresh {
		if n.ID != cur.ID || n.Endpoint != cur.Endpoint {
			continue
		}
		p.nodes = fresh
		p.nodesVersion++
		p.activeNode = n
		updated := nodeSnapshot{nodes: fresh, active: n, version: p.nodesVersion}
		p.mu.Unlock()

		if n.URL != cur.URL && p.cfg.OnEndpointChanged != nil {
			p.cfg.OnEndpointChanged(n)
		}
		if allowIdleMigrate && p.evaluateAndMigrateIdle(ctx, updated, "pool_refresh", false) {
			return true, true
		}
		return n.Token != cur.Token || n.URL != cur.URL, true
	}
	p.mu.Unlock()

	bestNode, bestRTT := p.selectFastestNode(ctx, fresh)
	ok := p.switchAfterProbe(ctx, snap, bestNode, bestRTT, fresh)
	return ok, ok
}

// Failover and idle probes use the current list (fresh == nil). A dispatcher
// replacement publishes both the list and the selected node under one lock.
// Capture only the old epoch's sessions before allowing another dial.
func (p *PoolProvider) switchAfterProbe(ctx context.Context, snap nodeSnapshot, bestNode NodeConfig, bestRTT time.Duration, fresh []NodeConfig) bool {
	p.mu.Lock()
	if ctx.Err() != nil || p.nodesVersion != snap.version || p.activeNode != snap.active {
		p.mu.Unlock()
		return false
	}
	if fresh != nil {
		p.nodes = fresh
		p.nodesVersion++
	}
	changed := p.activeNode.URL != bestNode.URL || p.activeNode.Endpoint != bestNode.Endpoint
	p.activeNode = bestNode
	if bestRTT > 0 {
		p.activeRTT = bestRTT
	}
	epochCancel := p.epochCancel
	sessions := make([]*yamux.Session, 0, len(p.sessions))
	for s := range p.sessions {
		sessions = append(sessions, s)
	}
	p.mu.Unlock()
	if changed && p.cfg.OnEndpointChanged != nil {
		p.cfg.OnEndpointChanged(bestNode)
	}
	if epochCancel != nil {
		epochCancel()
	}
	for _, s := range sessions {
		_ = s.Close()
	}
	return true
}

func (p *PoolProvider) refreshOnAuthRejected(ctx context.Context, rejectedNode NodeConfig) bool {
	if p.cfg.RefreshFunc == nil || ctx.Err() != nil {
		return false
	}
	p.authRefreshMu.Lock()
	defer p.authRefreshMu.Unlock()
	if ctx.Err() != nil {
		return false
	}
	snap := p.nodeSnapshot()
	cur := snap.active
	if cur.ID != rejectedNode.ID || cur.Endpoint != rejectedNode.Endpoint || cur.Token != rejectedNode.Token {
		return true
	}
	if !p.lastAuthRefresh.IsZero() && time.Since(p.lastAuthRefresh) < p.authRefreshCooldown {
		return false
	}
	rCtx, cancel := context.WithTimeout(ctx, 10*time.Second)
	defer cancel()
	fresh, err := p.cfg.RefreshFunc(rCtx)
	if ctx.Err() != nil {
		return false
	}
	if err != nil || len(fresh) == 0 {
		if now := p.nodeSnapshot(); now.version == snap.version && now.active == cur && ctx.Err() == nil {
			p.lastAuthRefresh = time.Now()
		}
		return false
	}
	changed, committed := p.applyRefreshedNodes(ctx, snap, fresh, false)
	if committed && ctx.Err() == nil {
		p.lastAuthRefresh = time.Now()
	}
	return changed
}

func (p *PoolProvider) refreshPool(ctx context.Context) {
	snap := p.nodeSnapshot()
	fresh, err := p.cfg.RefreshFunc(ctx)
	if err == nil {
		p.applyRefreshedNodes(ctx, snap, fresh, true)
	}
}

func (p *PoolProvider) refreshLoop(ctx context.Context) {
	ticker := time.NewTicker(p.cfg.RefreshInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			p.refreshPool(ctx)
		}
	}
}

func (p *PoolProvider) reprobeLoop(ctx context.Context) {
	ticker := time.NewTicker(p.reprobeInterval)
	defer ticker.Stop()
	var lastDegradedProbe time.Time
	degradedCooldown := defaultDegradedCooldown
	for {
		degraded := false
		reason := "periodic_reprobe"
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
		case <-p.degradeCh:
			if !lastDegradedProbe.IsZero() && time.Since(lastDegradedProbe) < degradedCooldown {
				continue
			}
			lastDegradedProbe = time.Now()
			degraded = true
			reason = "runtime_degraded"
		}
		migrated := p.evaluateAndMigrateIdle(ctx, p.nodeSnapshot(), reason, degraded)
		if degraded {
			if migrated || p.totalNumStreams() == 0 {
				degradedCooldown = defaultDegradedCooldown
			} else {
				degradedCooldown = defaultDegradedBusyCooldown
			}
		}
	}
}

func (p *PoolProvider) pickLiveSession() *yamux.Session {
	p.mu.RLock()
	defer p.mu.RUnlock()
	for s := range p.sessions {
		if !s.IsClosed() {
			return s
		}
	}
	return nil
}

func (p *PoolProvider) healthWatchdogLoop(ctx context.Context) {
	ticker := time.NewTicker(p.healthPingInterval)
	defer ticker.Stop()
	consecutiveBad := 0
	var lastNodeID string
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			p.mu.RLock()
			nodeCount := len(p.nodes)
			curID := p.activeNode.ID
			p.mu.RUnlock()
			if nodeCount <= 1 {
				consecutiveBad = 0
				continue
			}
			if curID != lastNodeID {
				lastNodeID = curID
				consecutiveBad = 0
			}
			sess := p.pickLiveSession()
			if sess == nil {
				continue
			}
			rtt, err := sess.Ping()
			if ctx.Err() != nil {
				return
			}
			if err != nil || rtt >= p.degradedPingThreshold {
				consecutiveBad++
				if consecutiveBad >= 3 {
					consecutiveBad = 0
					select {
					case p.degradeCh <- struct{}{}:
					default:
					}
				}
			} else {
				consecutiveBad = 0
			}
		}
	}
}

func generateEpochGen() string {
	var b [4]byte
	if _, err := rand.Read(b[:]); err == nil {
		return hex.EncodeToString(b[:])
	}
	return fmt.Sprintf("%x", time.Now().UnixNano()&0xffffffff)
}

func appendTunnelSlotQuery(endpoint, gen string, slot int) string {
	u, err := url.Parse(endpoint)
	if err != nil {
		return endpoint
	}
	q := u.Query()
	q.Set("gen", gen)
	q.Set("conn", strconv.Itoa(slot))
	u.RawQuery = q.Encode()
	return u.String()
}

func parsePoolMaxConns(resp *http.Response) int {
	if resp == nil {
		return 1
	}
	raw := strings.TrimSpace(resp.Header.Get(HeaderPoolMaxConns))
	if raw == "" {
		return 1
	}
	n, err := strconv.Atoi(raw)
	if err != nil || n < 1 {
		return 1
	}
	if n > maxConnsPerNode {
		return maxConnsPerNode
	}
	return n
}

func (p *PoolProvider) dialSlot(ctx context.Context, node NodeConfig, gen string, slot int) (*wsNetConn, *yamux.Session, int, error) {
	hdr := http.Header{}
	hdr.Set("Authorization", "Bearer "+node.Token)
	hdr.Set("User-Agent", "Modex-RelayPool/1.0")
	targetEndpoint := appendTunnelSlotQuery(node.Endpoint, gen, slot)

	directDialer := websocket.Dialer{
		Proxy:             nil,
		TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
		HandshakeTimeout:  10 * time.Second,
		ReadBufferSize:    64 << 10,
		WriteBufferSize:   64 << 10,
		WriteBufferPool:   relayClientWSWriteBufferPool,
		EnableCompression: false,
	}
	ws, resp, err := directDialer.DialContext(ctx, targetEndpoint, hdr)
	if err != nil && ctx.Err() == nil && hasEnvProxyForURL(node.Endpoint) {
		if resp != nil {
			_ = resp.Body.Close()
		}
		proxyDialer := websocket.Dialer{
			Proxy:             http.ProxyFromEnvironment,
			TLSClientConfig:   &tls.Config{MinVersion: tls.VersionTLS12},
			HandshakeTimeout:  15 * time.Second,
			ReadBufferSize:    64 << 10,
			WriteBufferSize:   64 << 10,
			WriteBufferPool:   relayClientWSWriteBufferPool,
			EnableCompression: false,
		}
		ws, resp, err = proxyDialer.DialContext(ctx, targetEndpoint, hdr)
	}
	if err != nil {
		if resp != nil {
			defer resp.Body.Close()
			body, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
			return nil, nil, 1, &dialHTTPError{
				StatusCode: resp.StatusCode,
				Err:        fmt.Errorf("dial %s:slot%d (HTTP %d): %w (%s)", node.ID, slot, resp.StatusCode, err, strings.TrimSpace(string(body))),
			}
		}
		return nil, nil, 1, fmt.Errorf("dial %s:slot%d: %w", node.ID, slot, err)
	}
	serverMax := parsePoolMaxConns(resp)
	if resp != nil && resp.Body != nil {
		_ = resp.Body.Close()
	}

	wsc := newWSNetConnWithOptions(ws, wsConnOptions{
		enableWakeDetect: true,
		onWake: func(gap time.Duration) {
			p.logger.Info("[ModexRelay] wake detected, probing tunnel", "node", node.ID, "slot", slot, "gap", gap.Round(time.Second))
		},
	})
	sess, err := yamux.Client(wsc, defaultYamuxConfig())
	if err != nil {
		_ = wsc.Close()
		return nil, nil, serverMax, fmt.Errorf("yamux init: %w", err)
	}
	return wsc, sess, serverMax, nil
}

func (p *PoolProvider) serveSession(ctx context.Context, wsc *wsNetConn, sess *yamux.Session) error {
	p.addSession(sess)
	doneCh := make(chan struct{})
	defer func() {
		close(doneCh)
		_ = sess.Close()
		_ = wsc.Close()
		p.removeSession(sess)
	}()

	go func() {
		select {
		case <-ctx.Done():
			_ = sess.Close()
		case <-doneCh:
		}
	}()

	for {
		stream, err := sess.AcceptStream()
		if err != nil {
			return err
		}
		p.cfg.Listener.EnqueueContext(ctx, newChunkedWriteConn(stream, yamuxMaxWriteChunkBytes))
	}
}

func (p *PoolProvider) runNodeEpoch(parentCtx context.Context, node NodeConfig) (bool, error) {
	return p.runNodeEpochForRun(parentCtx, node, 0)
}

func (p *PoolProvider) runNodeEpochForRun(parentCtx context.Context, node NodeConfig, runID uint64) (bool, error) {
	if parentCtx.Err() != nil {
		return false, parentCtx.Err()
	}
	epochCtx, epochCancel := context.WithCancel(parentCtx)
	p.mu.Lock()
	if parentCtx.Err() != nil ||
		(runID != 0 && (!p.running || p.runID != runID)) ||
		p.activeNode.ID != node.ID || p.activeNode.Endpoint != node.Endpoint ||
		p.activeNode.Token != node.Token || p.activeNode.URL != node.URL {
		p.mu.Unlock()
		epochCancel()
		return false, nil
	}
	p.epochID++
	myEpochID := p.epochID
	p.epochCancel = epochCancel
	p.mu.Unlock()
	defer func() {
		epochCancel()
		p.mu.Lock()
		if p.epochID == myEpochID {
			p.epochCancel = nil
		}
		p.mu.Unlock()
	}()

	gen := generateEpochGen()
	wsc0, sess0, serverMax, err := p.dialSlot(epochCtx, node, gen, 0)
	if err != nil {
		return false, err
	}
	targetConns := p.connsPerNode
	if serverMax < targetConns {
		targetConns = serverMax
	}
	if targetConns < 1 {
		targetConns = 1
	}

	p.logger.Info("[ModexRelay] E2EE relay pool ready", "node", node.ID, "conns", targetConns, "url", node.URL)
	if p.cfg.OnConnected != nil {
		go p.cfg.OnConnected(node)
	}
	if targetConns == 1 {
		return false, p.serveSession(epochCtx, wsc0, sess0)
	}

	var (
		allDownFailures atomic.Int32
		outageTriggered atomic.Bool
		lastErrMu       sync.Mutex
		lastErr         error
		wg              sync.WaitGroup
	)
	recordErr := func(e error) {
		if e == nil {
			return
		}
		lastErrMu.Lock()
		lastErr = e
		lastErrMu.Unlock()
	}

	runSlot := func(slot int, initWSC *wsNetConn, initSess *yamux.Session) {
		wsc := initWSC
		sess := initSess
		defer func() {
			if sess != nil {
				_ = sess.Close()
			}
			if wsc != nil {
				_ = wsc.Close()
			}
			wg.Done()
		}()
		if slot > 0 {
			stagger := time.NewTimer(time.Duration(slot) * 80 * time.Millisecond)
			select {
			case <-epochCtx.Done():
				stagger.Stop()
				return
			case <-stagger.C:
			}
		}

		backoff := 0

		for {
			if epochCtx.Err() != nil {
				return
			}
			if sess == nil {
				dialNode := node
				if cur := p.ActiveNode(); cur.ID != "" && cur.ID == node.ID && cur.Endpoint == node.Endpoint {
					dialNode = cur
				}
				var dialErr error
				wsc, sess, _, dialErr = p.dialSlot(epochCtx, dialNode, gen, slot)
				if dialErr != nil {
					if epochCtx.Err() != nil {
						return
					}
					recordErr(dialErr)
					if isAuthRejectedErr(dialErr) && p.cfg.RefreshFunc != nil {
						go p.refreshOnAuthRejected(parentCtx, dialNode)
					}
					backoff++
					if p.activeSessionCount() == 0 && allDownFailures.Add(1) >= 3 {
						outageTriggered.Store(true)
						epochCancel()
						return
					}
					delay := nextClientBackoff(backoff)
					timer := time.NewTimer(delay)
					select {
					case <-epochCtx.Done():
						timer.Stop()
						return
					case <-timer.C:
					}
					continue
				}
			}

			connectedAt := time.Now()
			stableTimer := time.AfterFunc(30*time.Second, func() {
				if epochCtx.Err() == nil {
					allDownFailures.Store(0)
				}
			})
			serveErr := p.serveSession(epochCtx, wsc, sess)
			stableTimer.Stop()
			wsc = nil
			sess = nil
			if epochCtx.Err() != nil {
				return
			}
			recordErr(serveErr)
			if time.Since(connectedAt) >= 30*time.Second {
				allDownFailures.Store(0)
				backoff = 0
			} else {
				backoff++
				if serveErr != nil && p.activeSessionCount() == 0 && allDownFailures.Add(1) >= 3 {
					outageTriggered.Store(true)
					epochCancel()
					return
				}
			}
			delay := nextClientBackoff(backoff)
			if delay > 5*time.Second {
				delay = 5 * time.Second
			}
			timer := time.NewTimer(delay)
			select {
			case <-epochCtx.Done():
				timer.Stop()
				return
			case <-timer.C:
			}
		}
	}

	wg.Add(targetConns)
	go runSlot(0, wsc0, sess0)
	for slot := 1; slot < targetConns; slot++ {
		go runSlot(slot, nil, nil)
	}
	wg.Wait()

	lastErrMu.Lock()
	retErr := lastErr
	lastErrMu.Unlock()
	return outageTriggered.Load(), retErr
}
