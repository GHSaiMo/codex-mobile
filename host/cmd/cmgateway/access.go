package main

import (
	"errors"
	"net/http"
	"strings"
	"time"

	"codex-mobile/host/internal/e2ee"
)

// Pairing grants the standard desktop features. Changing the sandbox of a
// shared conversation additionally requires an explicit local opt-in.
type access struct {
	PermissionModes, FullAccess                           bool
	TurnSpeed                                             bool
	Workspace                                             bool
	PatchApproval                                         bool
	MCPAdmin                                              bool
	MemoryAdmin                                           bool
	Schedules, ScheduleAdmin                              bool
	TerminalCommands, TerminalStop                        bool
	Scope                                                 string
	Review, Changes, Goals, Files, SkillAdmin, MCPDetails bool
	CockpitQuotas                                         bool
	UsageHistory                                          bool
	PluginLifecycle                                       bool
	PluginAdmin                                           bool
	Compact                                               bool
	AccountSwitch                                         bool
	ResetCredit                                           bool
	Account                                               string
	Binding                                               string `json:",omitempty"`
}

func fullAccess(account string) access {
	if account == "" {
		return access{}
	}
	return access{
		Scope:            "*",
		Account:          account,
		Binding:          digest([]byte("grant\x00" + account))[:22],
		Review:           true,
		Changes:          true,
		PatchApproval:    true,
		Goals:            true,
		Files:            true,
		Workspace:        true,
		SkillAdmin:       true,
		MCPAdmin:         true,
		MCPDetails:       true,
		TurnSpeed:        true,
		CockpitQuotas:    true,
		AccountSwitch:    true,
		ResetCredit:      true,
		UsageHistory:     true,
		PluginLifecycle:  true,
		PluginAdmin:      true,
		Compact:          true,
		MemoryAdmin:      true,
		Schedules:        true,
		ScheduleAdmin:    true,
		TerminalCommands: true,
		TerminalStop:     true,
	}
}

// This per-pairing revision is not an identity or an access credential.
// It lets a phone reject stale navigation even if it missed the account
// switch and the next account has exactly the same permission flags.
func (a access) version() string {
	if a.Scope == "" || a.Account == "" {
		return ""
	}
	base := a.Binding
	if base == "" {
		base = "legacy"
	}
	if a.Scope == "*" && (a.AccountSwitch || a.ResetCredit) {
		if a.AccountSwitch {
			base += ":as"
		}
		if a.ResetCredit {
			base += ":rc"
		}
	}
	return base
}

func (a access) permits(thread string) bool {
	return a.Account != "" && (a.Scope == "*" || (thread != "" && a.Scope == thread))
}

// Only kind=document proves its link against a saved assistant message.
// Every other operation can inspect files beyond the conversation.
func (a access) permitsWorkspace(thread, kind string) bool {
	return thread != "" && a.permits(thread) && (kind == "document" || (a.Files && a.Workspace))
}

func (a access) allowsCommandDetails() bool {
	return a.Account != "" && a.Scope != "" && (a.Scope == "*" || a.TerminalCommands)
}

func (a access) allowsRichTools() bool {
	return a.Account != "" && a.Scope == "*"
}

func (g *gateway) peerEntry(id string) (device, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if p.ID == id {
			return p, true
		}
	}
	return device{}, false
}

// accessFor resolves a paired device's full access against a known desktop
// account without triggering overview discovery I/O.
func (g *gateway) accessFor(id, account string) access {
	peer, ok := g.peerEntry(id)
	if !ok {
		return access{}
	}
	a := fullAccess(account)
	if canBindPermissions(account) && peer.PermissionAccount == account && peer.PermissionRevision != "" {
		a.PermissionModes, a.FullAccess = true, peer.FullAccess
		a.Binding = digest([]byte(a.Binding + "\x00" + peer.PermissionRevision))[:22]
	}
	return a
}

// resolveAccess resolves full access for an incoming mobile request.
// Returns errDesktopUnavailable (503) when the desktop is offline/restarting so
// mobile preserves navigation state.
func (g *gateway) resolveAccess(id string) (access, error) {
	if _, ok := g.peerEntry(id); !ok {
		return access{}, errDenied
	}
	ov := g.overview()
	if !ov.desktop || ov.account == "" {
		return access{}, errDesktopUnavailable
	}
	a := g.accessFor(id, ov.account)
	if a.Scope == "" {
		return access{}, errDenied
	}
	return a, nil
}

func (g *gateway) access(id string) access {
	a, _ := g.resolveAccess(id)
	return a
}

// Only the loopback panel can grant these capabilities. Never transfer
// them to a different account or revive an old preview on regrant.
func (g *gateway) setPermissionModes(id, account string, modes, full bool) error {
	g.mu.Lock()
	defer g.mu.Unlock()
	peers := append([]device(nil), g.peers...)
	for i := range peers {
		p := &peers[i]
		if p.ID != id {
			continue
		}
		if !modes {
			p.PermissionAccount, p.PermissionRevision, p.FullAccess = "", "", false
		} else {
			if !canBindPermissions(account) {
				return errDenied
			}
			if p.PermissionAccount == account && p.FullAccess == full && p.PermissionRevision != "" {
				return nil
			}
			p.PermissionAccount, p.PermissionRevision, p.FullAccess = account, random(16), full
		}
		return g.persist(peers)
	}
	return errDenied
}

// authorizeActiveGrant verifies X-Modex-Grant (409 on mismatch), active desktop
// presence (503 when unavailable), non-empty device scope matching the current
// desktop account, and full-scope ("*") authorization when requireFull is true.
func (g *gateway) authorizeActiveGrant(w http.ResponseWriter, r *http.Request, deviceID string, requireFull bool) (access, bool) {
	a, err := g.resolveAccess(deviceID)
	if err != nil {
		fail(w, err)
		return access{}, false
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return access{}, false
	}
	if a.Scope == "" || a.Account == "" {
		fail(w, errDenied)
		return access{}, false
	}
	if requireFull && a.Scope != "*" {
		fail(w, errDenied)
		return access{}, false
	}
	ov := g.overview()
	if !ov.desktop || ov.account == "" {
		fail(w, errDesktopUnavailable)
		return access{}, false
	}
	if ov.account != a.Account {
		fail(w, errDenied)
		return access{}, false
	}
	return a, true
}

// Confirm the requesting device is still paired after a mobile account switch
// and return the updated full-access revision for the new desktop account.
func (g *gateway) rebindDeviceAccount(id string, expected access, newAccount string) (access, error) {
	if id == "" || newAccount == "" || expected.Scope != "*" || !expected.AccountSwitch {
		return access{}, errDenied
	}
	if _, ok := g.peerEntry(id); !ok {
		return access{}, errDenied
	}
	if g.accessFor(id, expected.Account) != expected {
		return access{}, errDenied
	}
	a := g.accessFor(id, newAccount)
	if a.Scope == "" {
		return access{}, errDenied
	}
	return a, nil
}

// Project extended full-scope flags and strip private section metadata for
// limited pairings when building a per-device /v1/state snapshot.
func (ov *Overview) applyExtendedAccess(a access) {
	if ov.desktop && ov.account == a.Account {
		ov.AccountSwitch = a.Scope == "*" && a.AccountSwitch
		ov.ResetCredit = a.Scope == "*" && a.ResetCredit
	}
	if ov.Scope != "*" {
		ov.Sections = nil
	}
}

// Keep the label and the grant key tied to the same account/read snapshot.
// The key format is part of the on-disk grant format.
type desktopAccount struct {
	Type          string
	Email         string
	WorkspaceName string
	ID            string
	UserID        string `json:"-"`
	Authless      bool   `json:"-"`
}

type accountReadReply struct {
	Account            *desktopAccount `json:"account"`
	UserID             string          `json:"userId"`
	RequiresOpenaiAuth *bool           `json:"requiresOpenaiAuth"`
}

func (r accountReadReply) identity() desktopAccount {
	if r.Account != nil {
		acct := *r.Account
		if acct.UserID == "" {
			acct.UserID = strings.TrimSpace(r.UserID)
		}
		if acct.Email != "" || acct.Type != "" || acct.ID != "" || acct.UserID != "" {
			return acct
		}
	}
	if r.RequiresOpenaiAuth != nil && !*r.RequiresOpenaiAuth {
		return desktopAccount{Type: "customProvider", Authless: true}
	}
	return desktopAccount{}
}

// Provider-only sessions still support ordinary pairing. Their account/read
// response cannot distinguish two credentials, even after a desktop restart.
// Keep these keys separate from both stable identities and legacy grants.
const providerOnlyPrefix = "provider-only:"

func canBindPermissions(account string) bool {
	return account != "" && !strings.HasPrefix(account, providerOnlyPrefix)
}

func (a desktopAccount) key() string {
	if a.Authless {
		return providerOnlyPrefix + digest([]byte("provider\x00no-openai-auth"))
	}
	if strings.TrimSpace(a.Email) != "" {
		return digest([]byte(a.Type + "\x00" + a.Email + "\x00" + a.WorkspaceName + "\x00" + a.ID))
	}
	key := digest([]byte("non-email\x00" + a.Type + "\x00" + a.WorkspaceName + "\x00" + a.ID + "\x00" + a.UserID))
	if strings.TrimSpace(a.ID) != "" || strings.TrimSpace(a.UserID) != "" {
		return key
	}
	if strings.TrimSpace(a.Type) != "" {
		return providerOnlyPrefix + key
	}
	return ""
}

func (a desktopAccount) isNonChatGPT() bool {
	if a.Authless {
		return true
	}
	switch strings.ToLower(strings.TrimSpace(a.Type)) {
	case "apikey", "api_key", "amazonbedrock", "gcp", "customprovider":
		return true
	default:
		return false
	}
}

func (c *rpc) identity() desktopAccount {
	var reply accountReadReply
	if c.call("account/read", map[string]bool{"refreshToken": false}, &reply) != nil {
		return desktopAccount{}
	}
	return reply.identity()
}

func (c *rpc) readAccountKey() (string, error) {
	var reply accountReadReply
	if err := c.call("account/read", map[string]bool{"refreshToken": false}, &reply); err != nil {
		return "", err
	}
	return reply.identity().key(), nil
}

func (c *rpc) accountKey() string {
	key, err := c.readAccountKey()
	if err != nil {
		return ""
	}
	return key
}

const recentThreadTTL = 30 * time.Second

type recentThread struct {
	account string
	until   time.Time
}

func (g *gateway) rememberThread(id, account string) {
	if id == "" || account == "" {
		return
	}
	now := time.Now()
	g.recentMu.Lock()
	defer g.recentMu.Unlock()
	if g.recentThreads == nil {
		g.recentThreads = make(map[string]recentThread)
	}
	for k, v := range g.recentThreads {
		if now.After(v.until) {
			delete(g.recentThreads, k)
		}
	}
	g.recentThreads[id] = recentThread{account: account, until: now.Add(recentThreadTTL)}
}

func (g *gateway) forgetThread(id string) {
	if id == "" {
		return
	}
	g.recentMu.Lock()
	delete(g.recentThreads, id)
	g.recentMu.Unlock()
	g.getSyncCache().invalidateThread(id)
}

func (g *gateway) isRecentThread(id, account string) bool {
	if id == "" || account == "" {
		return false
	}
	now := time.Now()
	g.recentMu.Lock()
	defer g.recentMu.Unlock()
	entry, ok := g.recentThreads[id]
	if !ok || now.After(entry.until) {
		delete(g.recentThreads, id)
		return false
	}
	return entry.account == account
}

func (c *rpc) visible(id string) bool {
	return c.checkVisible(id) == nil
}
func (c *rpc) checkVisible(id string) error {
	if id == "" {
		return errDenied
	}
	var result struct{ Data []struct{ ID string } }
	if c.call("thread/list", map[string]any{"limit": 1, "includedThreadIds": []string{id}, "currentAccountOnly": true, "archived": false}, &result) != nil {
		return errDesktopUnavailable
	}
	if len(result.Data) != 1 || result.Data[0].ID != id {
		return errDenied
	}
	return nil
}

func (c *rpc) checkArchivedVisible(id string) error {
	if id == "" {
		return errDenied
	}
	var result struct{ Data []struct{ ID string } }
	if c.call("thread/list", map[string]any{"limit": 1, "includedThreadIds": []string{id}, "currentAccountOnly": true, "archived": true}, &result) != nil {
		return errDesktopUnavailable
	}
	if len(result.Data) != 1 || result.Data[0].ID != id {
		return errDenied
	}
	return nil
}

func (g *gateway) checkArchivedThreadVisible(c *rpc, a access, id string) error {
	if a.Scope != "*" || a.Account == "" || id == "" {
		return errDenied
	}
	if err := c.checkArchivedVisible(id); err != nil {
		return err
	}
	if c.accountKey() != a.Account {
		return errDenied
	}
	return nil
}

// Bridges the brief indexing lag right after thread/start or thread/fork before
// thread/list includes the newly created conversation, while preserving strict
// account and non-archived checks via thread/read + account/read.
func (g *gateway) checkThreadVisible(c *rpc, a access, id string) error {
	err := c.checkVisible(id)
	if err != errDenied || a.Scope != "*" || !g.isRecentThread(id, a.Account) {
		return err
	}
	var detail struct {
		Thread struct {
			ID       string
			Archived bool
		}
	}
	if c.call("thread/read", wire{"threadId": id, "includeTurns": false}, &detail) != nil {
		return errDenied
	}
	if detail.Thread.ID != id || detail.Thread.Archived {
		return errDenied
	}
	if c.accountKey() != a.Account {
		return errDenied
	}
	return nil
}
func (g *gateway) connected(a access, thread string) (*rpc, error) {
	if !a.permits(thread) {
		return nil, errDenied
	}
	ov := g.overview()
	if !ov.desktop || ov.account == "" {
		return nil, errDesktopUnavailable
	}
	if ov.account != a.Account {
		return nil, errDenied
	}
	c, err := dial(ov.endpoint)
	if err != nil {
		g.invalidate()
		return nil, errDesktopUnavailable
	}
	account := c.accountKey()
	if c.pid != ov.pid || account == "" {
		c.ws.Close()
		g.invalidate()
		return nil, errDesktopUnavailable
	}
	if account != a.Account {
		c.ws.Close()
		g.invalidate()
		return nil, errDenied
	}
	c.watchingAccount = true
	if thread != "" {
		if err := g.checkThreadVisible(c, a, thread); err != nil {
			c.ws.Close()
			return nil, err
		}
	}
	return c, nil
}

// Read-only connection helper strictly for GET /v1/history?thread=<id>&archived=1.
// Never used for mutations or live subscriptions.
func (g *gateway) connectedArchived(a access, thread string) (*rpc, error) {
	if a.Scope != "*" || thread == "" || !a.permits(thread) {
		return nil, errDenied
	}
	c, err := g.connected(a, "")
	if err != nil {
		return nil, err
	}
	if err := g.checkArchivedThreadVisible(c, a, thread); err != nil {
		c.ws.Close()
		return nil, err
	}
	return c, nil
}
func (g *gateway) invalidate() {
	g.counter.Lock()
	g.updated = time.Time{}
	g.verifiedAt = time.Time{}
	g.counter.Unlock()
}

// Before committing an operation after a catalog or history lookup, verify
// both the desktop account and the original grant. A local account/read
// does not refresh credentials. It cannot make two RPCs atomic.
func (g *gateway) checkOwner(c *rpc, device string, grant access) error {
	if grant.Account == "" || g.accessFor(device, grant.Account) != grant {
		return errDenied
	}
	account := c.accountKey()
	if account != grant.Account {
		g.invalidate()
		if account == "" {
			return errDesktopUnavailable
		}
		return errDenied
	}
	if c.accountStale {
		g.invalidate()
		return errDesktopUnavailable
	}
	if g.accessFor(device, account) != grant {
		return errDenied
	}
	return nil
}

type lastSync struct {
	time.Time
	Tailscale bool
	Relay     bool
}

func (g *gateway) stamp(id string, r *http.Request) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if e2ee.IsRelayTransport(r.Context()) {
		g.last[id] = lastSync{Time: time.Now(), Relay: true}
		return
	}
	g.last[id] = lastSync{Time: time.Now(), Tailscale: tailIP(sourceIP(r))}
}

var errDesktopUnavailable = errors.New("desktop temporarily unavailable")
var errModelUnavailable = errors.New("unsupported model option")
var errGitUnavailable = errors.New("git unavailable")
var errDenied = errors.New("access denied")
var errChanged = errors.New("state changed")
var errInput = errors.New("invalid input")

func fail(w http.ResponseWriter, err error) {
	code := http.StatusBadGateway
	switch err {
	case errDesktopUnavailable:
		code = http.StatusServiceUnavailable
	case errModelUnavailable:
		code = http.StatusUnprocessableEntity
	case errGitUnavailable:
		code = http.StatusFailedDependency
	case errDenied:
		code = 403
	case errChanged:
		code = 409
	case errInput:
		code = 400
	}
	w.WriteHeader(code)
}
