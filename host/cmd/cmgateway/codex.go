package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/gorilla/websocket"
)

const pinnedSectionID = "01984de2-8f74-7c91-a3b2-5c5e937cf318"

type ThreadSection struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Color string `json:"color,omitempty"`
	Icon  string `json:"icon,omitempty"`
}

type Overview struct {
	MemoryAdmin      bool            `json:"memoryAdmin"`
	Schedules        bool            `json:"schedules"`
	ScheduleAdmin    bool            `json:"scheduleAdmin"`
	TerminalCommands bool            `json:"terminalCommands"`
	TerminalStop     bool            `json:"terminalStop"`
	Host             string          `json:"host"`
	Platform         string          `json:"platform,omitempty"`
	GatewayVersion   string          `json:"gatewayVersion,omitempty"`
	Connected        bool            `json:"connected"`
	Projects         []Project       `json:"projects"`
	ProjectsPartial  bool            `json:"projectsPartial,omitempty"`
	Sections         []ThreadSection `json:"sections,omitempty"`
	AccountChanged   bool            `json:"accountChanged,omitempty"`
	GrantVersion     string          `json:"grantVersion,omitempty"`
	Chats            []Chat          `json:"chats"`
	ArchivedCount    *int            `json:"archivedCount,omitempty"`
	ActiveTerminals  int             `json:"activeTerminals,omitempty"`
	PendingAttention int             `json:"pendingAttention,omitempty"`
	// Local diagnostics only. Diagnostic fields are excluded from mobile responses.
	pid               int
	endpoint          string
	desktop           bool
	account           string
	unavailableReason string
	threadTerminals   map[string]int
	SkillAdmin      bool   `json:"skillAdmin"`
	MCPAdmin        bool   `json:"mcpAdmin"`
	MCPDetails      bool   `json:"mcpDetails"`
	TurnSpeed       bool   `json:"turnSpeed"`
	PermissionModes bool   `json:"permissionModes"`
	FullAccess      bool   `json:"fullAccess"`
	CockpitQuotas   bool   `json:"cockpitQuotas"`
	AccountSwitch   bool   `json:"accountSwitch"`
	ResetCredit     bool   `json:"resetCredit"`
	PushReady       bool   `json:"pushReady"`
	VoiceReady      bool   `json:"voiceReady"`
	UsageHistory    bool   `json:"usageHistory"`
	PluginLifecycle bool   `json:"pluginLifecycle"`
	PluginAdmin     bool   `json:"pluginAdmin"`
	Compact         bool   `json:"compact"`
	Scope           string `json:"scope"`
	Workspace       bool   `json:"workspace"`
	Documents       bool   `json:"documents"`
	Files           bool   `json:"files"`
	Goals           bool   `json:"goals"`
	PatchApproval    bool   `json:"patchApproval"`
	Changes          bool   `json:"changes"`
	Review           bool   `json:"review"`
	Attachments      bool   `json:"attachments,omitempty"`
	MaxUploadMB      int    `json:"maxUploadMB,omitempty"`
	RelayMaxUploadMB int    `json:"relayMaxUploadMB,omitempty"`
	Cursor           string `json:"cursor,omitempty"`
	roots           []projectRecord
}
type Project struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Unavailable bool   `json:"unavailable,omitempty"`
}
type Chat struct {
	ID              string `json:"id"`
	Title           string `json:"title"`
	Project         string `json:"project"`
	Active          bool   `json:"active"`
	Created         int64  `json:"created,omitempty"`
	Updated         int64  `json:"updated"`
	Model           string `json:"model"`
	State           string `json:"state,omitempty"`
	Unread          bool   `json:"unread,omitempty"`
	Branch          string `json:"branch,omitempty"`
	Fork            bool   `json:"fork,omitempty"`
	QueuedCount     int    `json:"queuedCount,omitempty"`
	RunningCommand  bool   `json:"runningCommand,omitempty"`
	IsArchived      bool   `json:"isArchived,omitempty"`
	Pinned          bool   `json:"pinned,omitempty"`
	SectionID       string `json:"sectionId,omitempty"`
	SectionPosition *int   `json:"sectionPosition,omitempty"`

	PendingQuestionIDs []string `json:"pendingQuestionIDs,omitempty"`
}
type rpc struct {
	observe          func(notification)
	ws               *websocket.Conn
	n                int
	pid              int
	defaultReadLimit int64
	endpoint         string // Original desktop path, even when rpc.sock is a symlink.
	// A notice during a final thread/turns/list or other prerequisite
	// invalidates the request even if the same mailbox signs back in.
	watchingAccount bool
	accountStale    bool
}

// The peer returned a complete RPC error envelope. The connection is
// still usable, unlike a socket timeout or a malformed transport frame.
var errRPC = errors.New("RPC failed")
var errRetryableRename = errors.New("retryable rename")

const (
	overviewCacheTTL         = 4 * time.Second
	overviewNegativeCacheTTL = 500 * time.Millisecond
	overviewStaleGrace       = 12 * time.Second
	overviewStaleRetryTTL    = 1 * time.Second
	overviewEnrichTimeout    = 2 * time.Second
	overviewArchivedCacheTTL = 60 * time.Second
	overviewSectionsCacheTTL = 30 * time.Second
	overviewSlowProbeLogMin  = 500 * time.Millisecond

	unavailableNoDesktop         = "no_desktop"
	unavailableUnverifiedDesktop = "unverified_desktop"
	unavailableEmptyAccount      = "empty_account"
	unavailableProbeFailed       = "probe_failed"
)

type archivedCountCacheEntry struct {
	pid     int
	account string
	count   int
	at      time.Time
}

type sectionsCacheEntry struct {
	pid      int
	account  string
	sections []ThreadSection
	at       time.Time
}

func (g *gateway) cachedArchivedCount(pid int, account string, now time.Time) (*int, bool) {
	if pid <= 0 || account == "" {
		return nil, false
	}
	g.auxMu.Lock()
	defer g.auxMu.Unlock()
	e := g.archivedCache
	if e.at.IsZero() || e.pid != pid || e.account != account || now.Sub(e.at) >= overviewArchivedCacheTTL {
		return nil, false
	}
	v := e.count
	return &v, true
}

func (g *gateway) storeArchivedCount(pid int, account string, count *int, now time.Time) {
	if pid <= 0 || account == "" || count == nil {
		return
	}
	g.auxMu.Lock()
	g.archivedCache = archivedCountCacheEntry{pid: pid, account: account, count: *count, at: now}
	g.auxMu.Unlock()
}

func (g *gateway) invalidateArchivedCache() {
	g.auxMu.Lock()
	g.archivedCache = archivedCountCacheEntry{}
	g.auxMu.Unlock()
}

func (g *gateway) cachedSections(pid int, account string, now time.Time) ([]ThreadSection, bool) {
	if pid <= 0 || account == "" {
		return nil, false
	}
	g.auxMu.Lock()
	defer g.auxMu.Unlock()
	e := g.sectionsCache
	if e.at.IsZero() || e.pid != pid || e.account != account || now.Sub(e.at) >= overviewSectionsCacheTTL {
		return nil, false
	}
	return append([]ThreadSection(nil), e.sections...), true
}

func (g *gateway) storeSections(pid int, account string, sections []ThreadSection, now time.Time) {
	if pid <= 0 || account == "" {
		return
	}
	g.auxMu.Lock()
	g.sectionsCache = sectionsCacheEntry{
		pid:      pid,
		account:  account,
		sections: append([]ThreadSection(nil), sections...),
		at:       now,
	}
	g.auxMu.Unlock()
}

func (g *gateway) invalidateSectionsCache() {
	g.auxMu.Lock()
	g.sectionsCache = sectionsCacheEntry{}
	g.auxMu.Unlock()
}

func (g *gateway) invalidateOverviewAux() {
	g.auxMu.Lock()
	g.archivedCache = archivedCountCacheEntry{}
	g.sectionsCache = sectionsCacheEntry{}
	g.auxMu.Unlock()
}

func (ov Overview) unavailableCode() string {
	if ov.desktop && ov.account != "" {
		return ""
	}
	if ov.unavailableReason != "" {
		return ov.unavailableReason
	}
	switch {
	case !ov.Connected:
		return unavailableNoDesktop
	case !ov.desktop:
		return unavailableUnverifiedDesktop
	case ov.account == "":
		return unavailableEmptyAccount
	default:
		return unavailableProbeFailed
	}
}

func (c *rpc) call(method string, params, result any) error {
	return c.callWithTimeout(method, params, result, 0)
}

func (c *rpc) callWithTimeout(method string, params, result any, timeout time.Duration) error {
	if c.accountStale {
		return errDesktopUnavailable
	}
	c.n++
	baseReadLimit := c.defaultReadLimit
	if baseReadLimit <= 0 {
		baseReadLimit = 32 << 20
	}
	readLimit := baseReadLimit
	deadline := time.Now().Add(8 * time.Second)
	if method == "account/usage/read" || method == "accountSession/list" || method == "accountSession/switch" || method == "account/rateLimitResetCredit/consume" {
		deadline = time.Now().Add(15 * time.Second)
	}
	if method == "plugin/installed" || method == "plugin/list" {
		readLimit = 100 << 20
		deadline = time.Now().Add(18 * time.Second)
	}
	if method == "thread/turns/list" || method == "thread/items/list" || method == "thread/items/read" {
		readLimit = 128 << 20
		deadline = time.Now().Add(15 * time.Second)
	}
	if method == "fs/readFile" {
		readLimit = 128 << 20
		deadline = time.Now().Add(25 * time.Second)
	}
	c.ws.SetReadLimit(readLimit)
	if readLimit != baseReadLimit {
		defer c.ws.SetReadLimit(baseReadLimit)
	}
	if timeout > 0 {
		deadline = time.Now().Add(timeout)
	}
	c.ws.SetWriteDeadline(deadline)
	c.ws.SetReadDeadline(deadline)
	if err := c.ws.WriteJSON(map[string]any{"id": c.n, "method": method, "params": params}); err != nil {
		return err
	}
	for {
		var env struct {
			ID     json.RawMessage
			Method string
			Params json.RawMessage
			Error  json.RawMessage
			Result json.RawMessage
		}
		_, raw, err := c.ws.ReadMessage()
		if err != nil {
			return err
		}
		if err := json.Unmarshal(raw, &env); err != nil {
			return err
		}
		if env.Method != "" {
			if c.watchingAccount && env.Method == "account/updated" {
				// Finish reading the current receipt. Never issue a follow-up
				// RPC (especially a mutation) on this connection.
				c.accountStale = true
			}
			if c.observe != nil {
				var n notification
				n.Method = env.Method
				n.ID = env.ID
				if json.Unmarshal(env.Params, &n.Params) == nil {
					c.observe(n)
				}
			}
			continue
		}
		if string(env.ID) != strconv.Itoa(c.n) {
			continue
		}
		if len(env.Error) > 0 && !bytes.Equal(bytes.TrimSpace(env.Error), []byte("null")) {
			if method == "config/value/write" {
				var detail struct {
					Data struct {
						Code string `json:"config_write_error_code"`
					}
				}
				if json.Unmarshal(env.Error, &detail) == nil && detail.Data.Code == "configVersionConflict" {
					return errChanged
				}
			}
			if method == "thread/name/set" {
				var detail struct {
					Message string `json:"message"`
				}
				if json.Unmarshal(env.Error, &detail) == nil {
					msg := strings.ToLower(detail.Message)
					if (strings.Contains(msg, "rollout") && strings.Contains(msg, "is empty")) ||
						strings.Contains(msg, "automatic title") {
						return errRetryableRename
					}
				}
			}
			return errRPC
		}
		if result != nil {
			return json.Unmarshal(env.Result, result)
		}
		return nil
	}
}

// Some CLI builds publish rpc.sock as a symlink into a user-private
// temporary directory. Discovery and dialing must agree on eligible sockets.
func privateSocket(path string) (string, error) {
	real, e := filepath.EvalSymlinks(path)
	if e != nil || !private(real, os.ModeSocket) || !private(filepath.Dir(real), os.ModeDir) || !private(filepath.Dir(path), os.ModeDir) {
		return "", errors.New("not a private endpoint")
	}
	return real, nil
}
func dial(path string) (*rpc, error) {
	real, e := privateSocket(path)
	if e != nil {
		return nil, e
	}
	d := websocket.Dialer{HandshakeTimeout: 4 * time.Second, NetDialContext: func(ctx context.Context, network, address string) (net.Conn, error) {
		return (&net.Dialer{}).DialContext(ctx, "unix", real)
	}}
	ws, _, e := d.Dial("ws://localhost/rpc", nil)
	if e != nil {
		return nil, e
	}
	ws.SetReadLimit(32 << 20)
	c := &rpc{ws: ws}
	e = c.call("initialize", map[string]any{"clientInfo": map[string]string{"name": "codex_mobile", "version": "0.2.0"}, "capabilities": map[string]bool{"experimentalApi": true}}, nil)
	if e == nil {
		e = ws.WriteJSON(map[string]string{"method": "initialized"})
	}
	var diag struct{ Process struct{ ID int } }
	if e == nil {
		e = c.call("server/diagnostics", map[string]any{}, &diag)
	}
	if e == nil {
		e = checkPeer(diag.Process.ID, real, ws.UnderlyingConn())
		c.pid = diag.Process.ID
	}
	if e != nil {
		ws.Close()
		return nil, e
	}
	c.endpoint = path
	return c, nil
}

type overviewProbeResult struct {
	ov             Overview
	ready          bool
	transientErr   bool
	hardDesktopOff bool
}

func isTimeoutErr(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, context.DeadlineExceeded) || errors.Is(err, os.ErrDeadlineExceeded) {
		return true
	}
	var ne net.Error
	return errors.As(err, &ne) && ne.Timeout()
}

func (g *gateway) now() time.Time {
	if g.nowFunc != nil {
		return g.nowFunc()
	}
	return time.Now()
}

func (g *gateway) isSocketPrivate(path string) bool {
	if g.checkSocketPrivate != nil {
		return g.checkSocketPrivate(path)
	}
	return private(path, os.ModeSocket)
}

func (g *gateway) logOverviewDegraded(code, endpoint string, now time.Time) {
	if code == "" {
		return
	}
	if g.lastDegradedCode == code && !g.lastDegradedLog.IsZero() && now.Sub(g.lastDegradedLog) < 30*time.Second {
		return
	}
	g.lastDegradedCode = code
	g.lastDegradedLog = now
	log.Printf("overview: desktop status degraded (%s, endpoint=%s)", code, filepath.Base(filepath.Dir(endpoint)))
}

func (g *gateway) probeOverviewPath(path string, isControl bool) overviewProbeResult {
	if g.probeSocket != nil {
		return g.probeSocket(path, isControl)
	}
	maxAttempts := 1
	if !isControl {
		maxAttempts = 2
	}
	for attempt := 0; attempt < maxAttempts; attempt++ {
		dialStart := time.Now()
		c, err := dial(path)
		dialDur := time.Since(dialStart)
		if err != nil {
			if !isControl && isTimeoutErr(err) {
				return overviewProbeResult{transientErr: true}
			}
			return overviewProbeResult{}
		}
		res, retry := g.probeOverviewRPCWithDial(c, path, isControl, dialDur)
		_ = c.ws.Close()
		if !retry || attempt+1 >= maxAttempts {
			return res
		}
	}
	return overviewProbeResult{}
}

func (g *gateway) probeOverviewRPC(c *rpc, path string, isControl bool) (overviewProbeResult, bool) {
	return g.probeOverviewRPCWithDial(c, path, isControl, 0)
}

func (g *gateway) probeOverviewRPCWithDial(c *rpc, path string, isControl bool, dialDur time.Duration) (overviewProbeResult, bool) {
	probeStart := time.Now()
	account, accErr := c.readAccountKey()
	if accErr != nil {
		return overviewProbeResult{transientErr: !isControl}, false
	}
	c.watchingAccount = true
	projStart := time.Now()
	projects, partial, err := overviewProjects(c.call)
	projDur := time.Since(projStart)
	if err != nil {
		if c.accountStale {
			return overviewProbeResult{}, !isControl
		}
		return overviewProbeResult{transientErr: !isControl}, false
	}
	normalizeRoots(projects)
	threadsStart := time.Now()
	threads, err := c.browse("", "", false, projects)
	threadsDur := time.Since(threadsStart)
	if err != nil {
		if c.accountStale {
			return overviewProbeResult{}, !isControl
		}
		return overviewProbeResult{transientErr: !isControl}, false
	}
	confirmedCore, accErr := c.readAccountKey()
	if c.accountStale {
		return overviewProbeResult{}, !isControl
	}
	if accErr != nil {
		return overviewProbeResult{transientErr: !isControl}, false
	}
	if confirmedCore != account {
		return overviewProbeResult{}, !isControl
	}

	desktop := false
	if !isControl {
		var peerErr error
		desktop, peerErr = verifyDesktopPeer(c.pid, g.dir)
		if peerErr != nil {
			return overviewProbeResult{transientErr: true}, false
		}
	}

	chats := threads.Chats
	var sections []ThreadSection
	var archivedCount *int
	activeTerminals := 0
	var perThread map[string]int
	var enrichDur time.Duration
	secCacheHit := false
	archCacheHit := false

	if account != "" {
		enrichStart := time.Now()
		now := g.now()
		enrichedChats := append([]Chat(nil), threads.Chats...)
		var secs []ThreadSection
		var secsErr error
		if cached, ok := g.cachedSections(c.pid, account, now); ok {
			secs = cached
			secCacheHit = true
		} else {
			secs, secsErr = c.listSections()
		}
		if !c.accountStale && secsErr == nil {
			c.applySectionOrder(&enrichedChats, secs, projects)
		}
		var arch *int
		var terms int
		var threadTerms map[string]int
		if !c.accountStale {
			if cached, ok := g.cachedArchivedCount(c.pid, account, now); ok {
				arch = cached
				archCacheHit = true
			} else {
				arch = c.archivedCount()
			}
			terms, threadTerms = c.enrichOverview(enrichedChats)
		}
		confirmedAfter, afterErr := c.readAccountKey()
		enrichDur = time.Since(enrichStart)
		if c.accountStale || (afterErr == nil && confirmedAfter != account) {
			g.invalidateOverviewAux()
			return overviewProbeResult{}, !isControl
		}
		if afterErr == nil {
			chats = enrichedChats
			if secsErr == nil {
				sections = secs
				if !secCacheHit {
					g.storeSections(c.pid, account, secs, now)
				}
			}
			archivedCount = arch
			if !archCacheHit && arch != nil {
				g.storeArchivedCount(c.pid, account, arch, now)
			}
			activeTerminals = terms
			perThread = threadTerms
		}
		// If optional enrichment failed with a transport error/timeout without
		// account/updated, discard only the unverified enrichment data and keep
		// the already-verified core snapshot.
	}

	totalDur := dialDur + time.Since(probeStart)
	if totalDur >= overviewSlowProbeLogMin {
		now := g.now()
		g.auxMu.Lock()
		shouldLog := g.lastSlowProbeLog.IsZero() || now.Sub(g.lastSlowProbeLog) >= 30*time.Second || totalDur >= 1500*time.Millisecond
		if shouldLog {
			g.lastSlowProbeLog = now
		}
		g.auxMu.Unlock()
		if shouldLog {
			log.Printf("overview: slow probe total=%dms dial=%dms projects=%dms threads=%dms enrich=%dms archCache=%t secCache=%t chats=%d",
				totalDur.Milliseconds(), dialDur.Milliseconds(), projDur.Milliseconds(), threadsDur.Milliseconds(), enrichDur.Milliseconds(), archCacheHit, secCacheHit, len(chats))
		}
	}

	ov := Overview{
		Host:             g.hostname,
		Platform:         runtime.GOOS,
		GatewayVersion:   gatewayVersion,
		Projects:         make([]Project, 0, len(projects)),
		Sections:         sections,
		Chats:            chats,
		roots:            projects,
		ProjectsPartial:  partial,
		Cursor:           threads.Cursor,
		account:          account,
		Connected:        true,
		PushReady:        true,
		VoiceReady:       true,
		ArchivedCount:    archivedCount,
		ActiveTerminals:  activeTerminals,
		threadTerminals:  perThread,
		PendingAttention: countPendingAttention(chats),
		pid:              c.pid,
		endpoint:         path,
		desktop:          desktop,
	}
	for _, p := range projects {
		project := p.Project
		project.Unavailable = partial || !p.canStart()
		ov.Projects = append(ov.Projects, project)
	}
	if !ov.desktop {
		ov.unavailableReason = unavailableUnverifiedDesktop
	} else if ov.account == "" {
		ov.unavailableReason = unavailableEmptyAccount
	}
	ready := ov.desktop && ov.account != ""
	return overviewProbeResult{ov: ov, ready: ready, hardDesktopOff: !ready}, false
}

func sortPathsByModTimeDesc(paths []string) {
	if len(paths) < 2 {
		return
	}
	type stampedPath struct {
		path    string
		ok      bool
		modTime time.Time
	}
	items := make([]stampedPath, len(paths))
	for i, p := range paths {
		if fi, err := os.Stat(p); err == nil {
			items[i] = stampedPath{path: p, ok: true, modTime: fi.ModTime()}
		} else {
			items[i] = stampedPath{path: p}
		}
	}
	sort.SliceStable(items, func(i, j int) bool {
		return items[i].ok && (!items[j].ok || items[i].modTime.After(items[j].modTime))
	})
	for i, it := range items {
		paths[i] = it.path
	}
}

func (g *gateway) overview() Overview {
	g.counter.Lock()
	defer g.counter.Unlock()
	now := g.now()
	prev := g.cached
	prevHealthy := prev.desktop && prev.account != ""
	ttl := overviewNegativeCacheTTL
	if prevHealthy {
		ttl = overviewCacheTTL
	}
	if !g.updated.IsZero() && now.Sub(g.updated) < ttl {
		// Do not advertise a desktop which exited inside the cache window.
		if g.cached.endpoint == "" || g.isSocketPrivate(g.cached.endpoint) {
			return g.cached
		}
	}
	result := Overview{Host: g.hostname, Platform: runtime.GOOS, GatewayVersion: gatewayVersion, Projects: []Project{}, Chats: []Chat{}}
	paths, _ := filepath.Glob(filepath.Join(g.dir, "run", "run-*", "rpc.sock"))
	sortPathsByModTimeDesc(paths)
	control := filepath.Join(filepath.Dir(g.dir), ".codex", "app-server-control", "app-server-control.sock")
	paths = append(paths, control)

	var fallback *Overview
	sawTransientOnPrev := false
	sawTransientAny := false
	prevHardRejected := false

	for _, path := range paths {
		probe := g.probeOverviewPath(path, path == control)
		if probe.ready {
			g.cached = probe.ov
			g.updated = g.now()
			g.verifiedAt = g.updated
			g.lastDegradedCode = ""
			return probe.ov
		}
		if probe.ov.Connected && fallback == nil {
			cp := probe.ov
			fallback = &cp
		}
		if probe.transientErr {
			sawTransientAny = true
			if prevHealthy && path == prev.endpoint {
				sawTransientOnPrev = true
			}
		} else if probe.hardDesktopOff && prevHealthy && path == prev.endpoint {
			prevHardRejected = true
		}
	}

	now = g.now()
	if prevHealthy &&
		!prevHardRejected &&
		sawTransientOnPrev &&
		!g.verifiedAt.IsZero() &&
		now.Sub(g.verifiedAt) < overviewStaleGrace &&
		prev.endpoint != "" &&
		g.isSocketPrivate(prev.endpoint) {
		g.cached = prev
		g.updated = now.Add(-(overviewCacheTTL - overviewStaleRetryTTL))
		g.logOverviewDegraded("transient_grace", prev.endpoint, now)
		return prev
	}

	if fallback != nil {
		result = *fallback
	} else if sawTransientAny {
		result.unavailableReason = unavailableProbeFailed
	} else {
		result.unavailableReason = unavailableNoDesktop
	}
	g.cached = result
	g.updated = now
	g.verifiedAt = time.Time{}
	if prevHealthy {
		g.logOverviewDegraded(result.unavailableCode(), prev.endpoint, now)
	}
	return result
}

// Only run on a local panel visit. Keep this diagnostic call separate from the permission-filtered mobile catalog.
func (ov Overview) describe() string {
	if !ov.Connected {
		return "未连接共享服务"
	}
	if !ov.desktop {
		return unconfirmedBackend
	}
	label := fmt.Sprintf("共享桌面 · App Server PID %d", ov.pid)
	c, err := dial(ov.endpoint)
	if err != nil {
		return label + " · 暂时无法核对工具"
	}
	defer c.ws.Close()
	if c.pid != ov.pid {
		return "服务已变化，请刷新"
	}
	var info struct {
		Data []struct {
			Name       string
			Tools      map[string]json.RawMessage
			ToolsError string
		}
	}
	if c.call("mcpServerStatus/list", map[string]any{"limit": 60, "detail": "toolsAndAuthOnly"}, &info) != nil {
		return label + " · 未能读取工具列表"
	}
	for _, row := range info.Data {
		if row.Name == "codex_app" || row.Name == "cua_repl" {
			label += fmt.Sprintf(" · %s %d", row.Name, len(row.Tools))
			if strings.Contains(row.ToolsError, "pipe closed") {
				label += "（管道关闭）"
			}
		}
	}
	return label
}
