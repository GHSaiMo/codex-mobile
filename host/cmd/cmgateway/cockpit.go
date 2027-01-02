package main

import (
	"context"
	"math"
	"regexp"
	"strings"
	"sync"
	"time"
	"unicode"
)

const (
	maxCockpitAccounts     = 32
	cockpitRefreshCooldown = 30 * time.Second
	switchHandleTTL        = 30 * time.Minute
	maxSwitchHandles       = 256
)

type cockpitAccount struct{ ID, Email, Plan string }
type cockpitWindow struct {
	RemainingPercent *int
	ResetAt          int64
	WindowMinutes    int
}
type cockpitQuota struct {
	Status    string
	UpdatedAt int64
	Data      struct {
		Hourly, Weekly        *cockpitWindow
		ResetCreditsAvailable *int
	}
}
type cockpitReader interface {
	accounts(context.Context) ([]cockpitAccount, error)
	quota(context.Context, string) (cockpitQuota, error)
}
type cockpitRefreshReader interface {
	cockpitReader
	quotaRefresh(context.Context, string) (cockpitQuota, error)
}
type cockpitSwitcher interface {
	switchAccount(context.Context, string) error
}
type backupAccount struct {
	Number       int    `json:"number"`
	Label        string `json:"label,omitempty"`
	Status       string `json:"status"`
	SwitchHandle string `json:"switchHandle,omitempty"`
	quotaSummary
}
type cockpitReport struct {
	Status       string          `json:"status"`
	CurrentLabel string          `json:"currentLabel,omitempty"`
	Backups      []backupAccount `json:"backups"`
	Partial      bool            `json:"partial,omitempty"`
	RefreshAfter int             `json:"refreshAfter,omitempty"`
}

var cockpitID = regexp.MustCompile(`^[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}$`)

func validCockpitID(id string) bool { return cockpitID.MatchString(id) }
func cleanEmail(email string) string {
	trimmed := strings.TrimSpace(email)
	if len(trimmed) == 0 || len(trimmed) > 254 {
		return ""
	}
	for _, r := range trimmed {
		if unicode.IsSpace(r) || unicode.IsControl(r) {
			return ""
		}
	}
	name, host, ok := strings.Cut(trimmed, "@")
	if !ok || len(name) == 0 || len(host) == 0 || strings.Contains(host, "@") {
		return ""
	}
	return trimmed
}
func (w *cockpitWindow) summary() *window {
	if w == nil || w.RemainingPercent == nil || *w.RemainingPercent < 0 || *w.RemainingPercent > 100 {
		return nil
	}
	// Cockpit uses "hourly" as a slot name even for week- and month-long plans.
	return quotaWindow(100-*w.RemainingPercent, w.WindowMinutes, w.ResetAt)
}

func savedQuota(q cockpitQuota, plan string) (quotaSummary, string) {
	value := quotaSummary{Plan: planName(plan)}
	switch q.Status {
	case "available", "stale":
		value.Primary = q.Data.Hourly.summary()
		value.Secondary = q.Data.Weekly.summary()
		value.Resets = validResetCount(q.Data.ResetCreditsAvailable)
		if q.UpdatedAt > 0 && q.UpdatedAt <= 253402300799 {
			value.Updated = q.UpdatedAt
		}
		if value.Primary == nil && value.Secondary == nil && value.Resets == nil {
			return value, "unavailable"
		}
		return value, q.Status
	case "failed":
		return value, "failed"
	default:
		return value, "unavailable"
	}
}

func readCockpit(ctx context.Context, reader cockpitReader, email string) (cockpitReport, error) {
	report, _, err := readCockpitWithIDs(ctx, reader, email, false)
	return report, err
}

func readCockpitWithIDs(ctx context.Context, reader cockpitReader, email string, refresh bool) (cockpitReport, []string, error) {
	out := cockpitReport{Status: "unavailable", Backups: []backupAccount{}}
	rows, err := reader.accounts(ctx)
	if err != nil {
		return out, nil, err
	}
	out.Status = "available"
	email = strings.TrimSpace(email)
	out.CurrentLabel = cleanEmail(email)
	var ids []string
	seen := make(map[string]bool)
	for _, row := range rows {
		if strings.EqualFold(strings.TrimSpace(row.Email), email) && email != "" {
			// Account IDs from the two applications are unrelated. When a
			// mailbox has several workspaces don't mislabel one as a backup.
			continue
		}
		if !validCockpitID(row.ID) || seen[row.ID] {
			out.Partial = true
			continue
		}
		if len(ids) >= maxCockpitAccounts {
			out.Partial = true
			break
		}
		seen[row.ID] = true
		ids = append(ids, row.ID)
		out.Backups = append(out.Backups, backupAccount{Number: len(ids), Label: cleanEmail(row.Email), Status: "unavailable", quotaSummary: quotaSummary{Plan: planName(row.Plan)}})
	}
	refresher, canRefresh := reader.(cockpitRefreshReader)
	// Two local readers at most. No background polling.
	var wg sync.WaitGroup
	var partial [2]bool
	for worker := 0; worker < 2; worker++ {
		wg.Add(1)
		go func(worker int) {
			defer wg.Done()
			for i := worker; i < len(ids); i += 2 {
				if ctx.Err() != nil {
					partial[worker] = true
					break
				}
				var q cockpitQuota
				var err error
				if refresh && canRefresh {
					q, err = refresher.quotaRefresh(ctx, ids[i])
				} else {
					q, err = reader.quota(ctx, ids[i])
				}
				if err != nil {
					out.Backups[i].Status = "failed"
					partial[worker] = true
					continue
				}
				item := &out.Backups[i]
				item.quotaSummary, item.Status = savedQuota(q, item.Plan)
			}
		}(worker)
	}
	wg.Wait()
	out.Partial = out.Partial || partial[0] || partial[1]
	return out, ids, nil
}

type switchTarget struct {
	account   string
	engine    string // "native" or "cockpit"
	sessionID string
	accountID string
	cockpitID string
	expires   time.Time
}

// The cache stores only the filtered report, never CLI output or raw account IDs.
// Ephemeral opaque switch handles live in a separate memory-only table bound to
// the owning desktop account key and are cleared whenever accounts switch.
type cockpitCache struct {
	mu              sync.Mutex
	account         string
	report          cockpitReport
	expires         time.Time
	pending         chan struct{}
	lastRefresh     map[string]time.Time
	handlesMu       sync.Mutex
	handles         map[string]switchTarget
	readerFactory   func() cockpitReader
	switcherFactory func() cockpitSwitcher
	pollOverview    func() Overview
	pollInterval    time.Duration
	pollTimeout     time.Duration
	refreshCooldown time.Duration
}

func (cache *cockpitCache) registerSwitchHandle(account string, target switchTarget) string {
	if account == "" {
		return ""
	}
	now := time.Now()
	target.account = account
	target.expires = now.Add(switchHandleTTL)
	cache.handlesMu.Lock()
	defer cache.handlesMu.Unlock()
	if cache.handles == nil {
		cache.handles = make(map[string]switchTarget)
	}
	var oldestKey string
	var oldestExp time.Time
	for k, existing := range cache.handles {
		if now.After(existing.expires) {
			delete(cache.handles, k)
			continue
		}
		if existing.account == target.account &&
			existing.engine == target.engine &&
			existing.sessionID == target.sessionID &&
			existing.accountID == target.accountID &&
			existing.cockpitID == target.cockpitID {
			cache.handles[k] = target
			return k
		}
		if oldestKey == "" || existing.expires.Before(oldestExp) {
			oldestKey, oldestExp = k, existing.expires
		}
	}
	if len(cache.handles) >= maxSwitchHandles && oldestKey != "" {
		delete(cache.handles, oldestKey)
	}
	handle := random(24)
	cache.handles[handle] = target
	return handle
}

func (cache *cockpitCache) lookupSwitchHandle(account, handle string) (switchTarget, bool) {
	if account == "" || !validSwitchHandle(handle) {
		return switchTarget{}, false
	}
	now := time.Now()
	cache.handlesMu.Lock()
	defer cache.handlesMu.Unlock()
	target, ok := cache.handles[handle]
	if !ok {
		return switchTarget{}, false
	}
	if now.After(target.expires) {
		delete(cache.handles, handle)
		return switchTarget{}, false
	}
	if target.account != account {
		return switchTarget{}, false
	}
	return target, true
}

func (cache *cockpitCache) clearHandles() {
	cache.handlesMu.Lock()
	cache.handles = nil
	cache.handlesMu.Unlock()
}

func (cache *cockpitCache) clearReport() {
	cache.mu.Lock()
	cache.account = ""
	cache.expires = time.Time{}
	cache.report = cockpitReport{}
	cache.mu.Unlock()
}

func (cache *cockpitCache) reader() cockpitReader {
	if cache.readerFactory != nil {
		return cache.readerFactory()
	}
	bin := cockpitExecutable()
	if bin == "" {
		return nil
	}
	return cockpitCLI(bin)
}

func (cache *cockpitCache) switcher() cockpitSwitcher {
	if cache.switcherFactory != nil {
		return cache.switcherFactory()
	}
	bin := cockpitExecutable()
	if bin == "" {
		return nil
	}
	return cockpitCLI(bin)
}

func (cache *cockpitCache) cooldown() time.Duration {
	if cache.refreshCooldown > 0 {
		return cache.refreshCooldown
	}
	return cockpitRefreshCooldown
}

func (cache *cockpitCache) get(ctx context.Context, key string, load func() cockpitReport) (cockpitReport, error) {
	rep, _, err := cache.getOrRefresh(ctx, key, false, func(bool) cockpitReport {
		return load()
	})
	return rep, err
}

func (cache *cockpitCache) getOrRefresh(ctx context.Context, key string, wantRefresh bool, load func(doRefresh bool) cockpitReport) (cockpitReport, int, error) {
	cooldown := cache.cooldown()
	for {
		cache.mu.Lock()
		if ready := cache.pending; ready != nil {
			cache.mu.Unlock()
			select {
			case <-ready:
				continue
			case <-ctx.Done():
				return cockpitReport{}, 0, ctx.Err()
			}
		}
		now := time.Now()
		waitSec := 0
		doRefresh := false
		if wantRefresh {
			if cache.lastRefresh == nil {
				cache.lastRefresh = make(map[string]time.Time)
			}
			if last, ok := cache.lastRefresh[key]; ok && now.Sub(last) < cooldown {
				rem := cooldown - now.Sub(last)
				waitSec = int(math.Ceil(rem.Seconds()))
				if waitSec < 1 {
					waitSec = 1
				}
			} else {
				cache.lastRefresh[key] = now
				cache.expires = time.Time{}
				doRefresh = true
			}
		}
		if !doRefresh && cache.account == key && now.Before(cache.expires) {
			value := cache.report
			cache.mu.Unlock()
			return value, waitSec, nil
		}
		pending := make(chan struct{})
		cache.pending = pending
		cache.mu.Unlock()

		var value cockpitReport
		func() {
			completed := false
			defer func() {
				if !completed {
					cache.mu.Lock()
					if cache.pending == pending {
						cache.pending = nil
					}
					close(pending)
					cache.mu.Unlock()
				}
			}()
			value = load(doRefresh)
			cache.mu.Lock()
			if ctx.Err() == nil {
				ttl := 60 * time.Second
				if value.Status != "available" || value.Partial {
					ttl = 10 * time.Second
				}
				cache.account, cache.report, cache.expires = key, value, time.Now().Add(ttl)
			}
			if cache.pending == pending {
				cache.pending = nil
			}
			close(pending)
			completed = true
			cache.mu.Unlock()
		}()
		return value, waitSec, ctx.Err()
	}
}

func filterCockpitHandles(rep cockpitReport, allowSwitch bool) cockpitReport {
	if len(rep.Backups) == 0 {
		return rep
	}
	backups := make([]backupAccount, len(rep.Backups))
	copy(backups, rep.Backups)
	if !allowSwitch {
		for i := range backups {
			backups[i].SwitchHandle = ""
		}
	}
	rep.Backups = backups
	return rep
}

func (g *gateway) cockpitQuotas(ctx context.Context, c *rpc, a access) (cockpitReport, error) {
	return g.cockpitQuotasWithRefresh(ctx, c, a, false)
}

func (g *gateway) cockpitQuotasWithRefresh(ctx context.Context, c *rpc, a access, refresh bool) (cockpitReport, error) {
	if a.Scope != "*" || a.Account == "" || !a.CockpitQuotas {
		return cockpitReport{}, errDenied
	}
	rep, waitSec, err := g.cockpit.getOrRefresh(ctx, a.Account, refresh, func(doRefresh bool) cockpitReport {
		out := cockpitReport{Status: "missing", Backups: []backupAccount{}}
		reader := g.cockpit.reader()
		if reader == nil {
			return out
		}
		auth := c.identity()
		if auth.key() != a.Account {
			out.Status = "unavailable"
			return out
		}
		timeout := 6 * time.Second
		if doRefresh {
			timeout = 18 * time.Second
		}
		readCtx, cancel := context.WithTimeout(ctx, timeout)
		defer cancel()
		report, ids, _ := readCockpitWithIDs(readCtx, reader, auth.Email, doRefresh)
		for i := range report.Backups {
			if i < len(ids) && validCockpitID(ids[i]) {
				report.Backups[i].SwitchHandle = g.cockpit.registerSwitchHandle(a.Account, switchTarget{
					engine:    "cockpit",
					cockpitID: ids[i],
				})
			}
		}
		return report
	})
	if err != nil {
		return cockpitReport{}, err
	}
	rep = filterCockpitHandles(rep, a.AccountSwitch)
	if waitSec > 0 {
		rep.RefreshAfter = waitSec
	}
	return rep, nil
}

// Fail closed: confirm no thread is actively running before allowing any
// account switch so in-flight Codex Desktop work is never interrupted.
func (c *rpc) hasActiveThreads() (bool, error) {
	params := wire{"limit": 100, "currentAccountOnly": true, "archived": false, "sortKey": "updated_at"}
	cursors := map[string]bool{}
	for range 4 {
		var page struct {
			Data       []threadSummary `json:"data"`
			NextCursor string          `json:"nextCursor"`
		}
		if err := c.call("thread/list", params, &page); err != nil {
			return false, err
		}
		for _, t := range page.Data {
			if t.Status.Type == "active" {
				return true, nil
			}
		}
		if page.NextCursor == "" || len(page.NextCursor) > 4096 || cursors[page.NextCursor] {
			break
		}
		cursors[page.NextCursor] = true
		params["cursor"] = page.NextCursor
	}
	return false, nil
}

func (g *gateway) switchAccountWithRPC(c *rpc, device string, grant access, a action) (response, error) {
	var r response
	if grant.Scope != "*" || !grant.AccountSwitch {
		return r, errDenied
	}
	target, ok := g.cockpit.lookupSwitchHandle(grant.Account, a.Entry)
	if !ok {
		return r, errChanged
	}
	active, err := c.hasActiveThreads()
	if err != nil {
		return r, err
	}
	if active || g.hasActiveRealtime() {
		return r, errChanged
	}
	if err := g.checkOwner(c, device, grant); err != nil {
		return r, err
	}

	pollInterval := g.cockpit.pollInterval
	if pollInterval <= 0 {
		pollInterval = 400 * time.Millisecond
	}
	pollTimeout := g.cockpit.pollTimeout
	if pollTimeout <= 0 {
		pollTimeout = 15 * time.Second
	}

	var newKey string
	switch target.engine {
	case "native":
		// accountSession/switch emits account/updated upon success; allow
		// reading back the switched account on this same connection.
		c.watchingAccount = false
		var swResp struct {
			AuthURLSnake string `json:"auth_url"`
			LoginIDSnake string `json:"login_id"`
			AuthURLCamel string `json:"authUrl"`
			LoginIDCamel string `json:"loginId"`
		}
		err := c.call("accountSession/switch", wire{
			"sessionId":         target.sessionID,
			"accountId":         target.accountID,
			"allowBrowserLogin": false,
		}, &swResp)
		if err != nil {
			g.invalidate()
			return r, err
		}
		if swResp.AuthURLSnake != "" || swResp.AuthURLCamel != "" || swResp.LoginIDSnake != "" || swResp.LoginIDCamel != "" {
			// Strictly silent mode: never launch browser login on desktop.
			return r, errChanged
		}
		c.accountStale = false
		nativeDeadline := time.Now().Add(min(pollTimeout, 5*time.Second))
		for {
			if k := c.accountKey(); k != "" && k != grant.Account {
				newKey = k
				break
			}
			if time.Now().After(nativeDeadline) {
				break
			}
			time.Sleep(min(pollInterval, 150*time.Millisecond))
		}
		if newKey == "" {
			g.invalidate()
			return r, errDesktopUnavailable
		}
	case "cockpit":
		if !validCockpitID(target.cockpitID) {
			return r, errChanged
		}
		switcher := g.cockpit.switcher()
		if switcher == nil {
			return r, errDesktopUnavailable
		}
		// Close old App Server socket before Cockpit relaunches Codex Desktop.
		if c != nil && c.ws != nil {
			_ = c.ws.Close()
		}
		if err := switcher.switchAccount(context.Background(), target.cockpitID); err != nil {
			g.invalidate()
			return r, errDesktopUnavailable
		}
		g.invalidate()
		g.cockpit.clearReport()
		g.cockpit.clearHandles()
		pollFn := g.cockpit.pollOverview
		if pollFn == nil {
			pollFn = func() Overview {
				g.invalidate()
				return g.overview()
			}
		}
		deadline := time.Now().Add(pollTimeout)
		for {
			ov := pollFn()
			if ov.desktop && ov.account != "" && ov.account != grant.Account {
				newKey = ov.account
				break
			}
			if time.Now().After(deadline) {
				break
			}
			time.Sleep(pollInterval)
		}
		if newKey == "" {
			g.invalidate()
			return r, errDesktopUnavailable
		}
	default:
		return r, errChanged
	}

	updated, err := g.rebindDeviceAccount(device, grant, newKey)
	if err != nil {
		g.invalidate()
		return r, err
	}
	g.invalidate()
	g.cockpit.clearReport()
	g.cockpit.clearHandles()
	r.GrantVersion = updated.version()
	r.Outcome = "switched"
	return r, nil
}
