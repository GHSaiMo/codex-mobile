package main

import (
	"bytes"
	"compress/gzip"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"codex-mobile/host/internal/e2ee"
	"codex-mobile/host/internal/relay"
)

type device struct {
	ID, Name, Digest string
	TailscaleIP      string `json:",omitempty"`
	E2EEKey          string `json:",omitempty"`
	Access           access
	FullAccess       bool `json:",omitempty"`
	Restricted       bool `json:",omitempty"`
	Created          time.Time
}
type grant struct {
	Code  string
	Until time.Time
}
type gateway struct {
	cockpit                   cockpitCache
	scanning                  sync.Mutex
	mu                        sync.Mutex
	dir, hostname, pin, admin string
	peers                     []device
	offer                     grant
	last                      map[string]lastSync
	switching                 bool
	launchID                  uint64
	note                      string
	counter                   sync.Mutex
	actions                   sync.Mutex
	requests                  map[string]time.Time
	cached                    Overview
	updated                   time.Time
	e2eeID                    *e2ee.Identity
	relayMu                   sync.RWMutex
	relayPool                 *relay.PoolProvider
	relayURLOverride          string
	recentMu                  sync.Mutex
	recentThreads             map[string]recentThread
	localPort                 int
	pushMu                    sync.Mutex
	push                      *pushManager
	voiceMu                   sync.Mutex
	voice                     *voiceSTTManager
	realtimeMu                sync.Mutex
	realtime                  *realtimeManager
	syncMu                    sync.Mutex
	sync                      *syncCache
}

func random(size int) string {
	b := make([]byte, size)
	if _, err := rand.Read(b); err != nil {
		panic(err)
	}
	return base64.RawURLEncoding.EncodeToString(b)
}
func digest(b []byte) string { d := sha256.Sum256(b); return hex.EncodeToString(d[:]) }
func matches(a, b string) bool {
	return len(a) > 0 && subtle.ConstantTimeCompare([]byte(a), []byte(b)) == 1
}
func save(path string, b []byte) error {
	f, e := os.CreateTemp(filepath.Dir(path), ".cm-")
	if e != nil {
		return e
	}
	defer os.Remove(f.Name())
	if _, e = f.Write(b); e == nil {
		e = f.Sync()
	}
	if ce := f.Close(); e == nil {
		e = ce
	}
	if e != nil {
		return e
	}
	return os.Rename(f.Name(), path)
}
func cert(dir string) (tls.Certificate, error) {
	path := filepath.Join(dir, "server.pem")
	b, e := os.ReadFile(path)
	if os.IsNotExist(e) {
		key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if err != nil {
			return tls.Certificate{}, err
		}
		serial, err := rand.Int(rand.Reader, new(big.Int).Lsh(big.NewInt(1), 127))
		if err != nil {
			return tls.Certificate{}, err
		}
		now := time.Now()
		t := x509.Certificate{SerialNumber: serial, Subject: pkix.Name{CommonName: "Modex LAN"}, NotBefore: now.Add(-time.Hour), NotAfter: now.AddDate(1, 0, 0), KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth}, BasicConstraintsValid: true, DNSNames: []string{"codex-mobile.local"}}
		for _, s := range addresses() {
			t.IPAddresses = append(t.IPAddresses, net.ParseIP(s))
		}
		der, err := x509.CreateCertificate(rand.Reader, &t, &t, &key.PublicKey, key)
		if err != nil {
			return tls.Certificate{}, err
		}
		priv, err := x509.MarshalECPrivateKey(key)
		if err != nil {
			return tls.Certificate{}, err
		}
		b = append(pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: der}), pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: priv})...)
		if err = save(path, b); err != nil {
			return tls.Certificate{}, err
		}
	} else if e != nil {
		return tls.Certificate{}, e
	}
	return tls.X509KeyPair(b, b)
}
func addresses() []string {
	var ips []string
	for _, lan := range lanNetworks() {
		ips = append(ips, lan.Addr().String())
	}
	return ips
}
func (g *gateway) issue() {
	g.mu.Lock()
	defer g.mu.Unlock()
	g.offer = grant{random(32), time.Now().Add(5 * time.Minute)}
}
func (g *gateway) uri() string {
	ips := strings.Join(addresses(), ",")
	relayURL := g.activeRelayURL()
	if relayURL != "" && g.e2eeID != nil {
		q := url.Values{
			"v":  {"2"},
			"p":  {port},
			"fp": {g.pin},
			"k":  {g.offer.Code},
			"r":  {relayURL},
			"pk": {g.e2eeID.PublicKeyB64()},
		}
		if ips != "" {
			q.Set("h", ips)
		}
		return "codexmobile://pair?" + q.Encode()
	}
	q := url.Values{"v": {"1"}, "h": {ips}, "p": {port}, "fp": {g.pin}, "k": {g.offer.Code}}
	return "codexmobile://pair?" + q.Encode()
}
func (g *gateway) persist(peers []device) error {
	b, e := json.Marshal(peers)
	if e != nil {
		return e
	}
	if e = prepareState(g.dir); e != nil {
		return e
	}
	if e = save(filepath.Join(stateDir(g.dir), "peers.json"), b); e == nil {
		g.peers = peers
	}
	return e
}
func (g *gateway) pair(code, name string) (string, string, error) {
	g.mu.Lock()
	defer g.mu.Unlock()
	if !matches(g.offer.Code, code) || !time.Now().Before(g.offer.Until) || len(g.peers) >= 12 {
		return "", "", errors.New("invalid offer")
	}
	name = strings.TrimSpace(name)
	if name == "" || len([]rune(name)) > 48 || strings.ContainsAny(name, "\x00\r\n") {
		return "", "", errors.New("invalid name")
	}
	tok := random(32)
	peer := device{ID: random(12), Name: name, Digest: digest([]byte(tok)), FullAccess: true, Created: time.Now()}
	if e := g.persist(append(g.peers, peer)); e != nil {
		return "", "", e
	}
	g.offer = grant{}
	return tok, peer.ID, nil
}
func (g *gateway) revoke(id string) error {
	g.mu.Lock()
	var keep []device
	for _, p := range g.peers {
		if p.ID != id {
			keep = append(keep, p)
		}
	}
	err := g.persist(keep)
	g.mu.Unlock()
	if err != nil {
		return err
	}
	g.stopRealtimeForDevice(id, "device_revoked")
	g.deletePushDevice(id)
	return nil
}
func (g *gateway) authorize(r *http.Request) string {
	h := r.Header.Get("Authorization")
	if !strings.HasPrefix(h, "Bearer ") || len(h) != 50 {
		return ""
	}
	hash := digest([]byte(h[7:]))
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if matches(p.Digest, hash) {
			return p.ID
		}
	}
	return ""
}

var gzipWriterPool = sync.Pool{
	New: func() any {
		w, _ := gzip.NewWriterLevel(io.Discard, gzip.BestSpeed)
		return w
	},
}

func acceptsGzip(r *http.Request) bool {
	if r == nil || e2ee.IsE2EEDecrypted(r.Context()) {
		return false
	}
	for _, part := range strings.Split(r.Header.Get("Accept-Encoding"), ",") {
		enc := strings.TrimSpace(strings.Split(part, ";")[0])
		if strings.EqualFold(enc, "gzip") {
			return true
		}
	}
	return false
}

func jsonOut(w http.ResponseWriter, msg any) {
	w.Header().Set("Content-Type", "application/json")
	_ = json.NewEncoder(w).Encode(msg)
}

func jsonOutReq(w http.ResponseWriter, r *http.Request, msg any) {
	if !acceptsGzip(r) {
		jsonOut(w, msg)
		return
	}
	raw, err := json.Marshal(msg)
	if err != nil {
		return
	}
	raw = append(raw, '\n')
	if len(raw) < 1024 {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(raw)
		return
	}
	var buf bytes.Buffer
	buf.Grow(len(raw)/3 + 32)
	gw := gzipWriterPool.Get().(*gzip.Writer)
	gw.Reset(&buf)
	_, wErr := gw.Write(raw)
	cErr := gw.Close()
	gw.Reset(io.Discard)
	gzipWriterPool.Put(gw)
	if wErr != nil || cErr != nil || buf.Len() >= len(raw) {
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write(raw)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Content-Encoding", "gzip")
	w.Header().Set("Vary", "Accept-Encoding")
	_, _ = w.Write(buf.Bytes())
}
func (g *gateway) mobile(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	decDevID := e2ee.DecryptedDeviceID(r.Context())
	src := sourceIP(r)
	if decDevID == "" {
		if r.TLS == nil || r.Header.Get("Origin") != "" || (!localSource(src) && g.tailscalePeer(src) == "") {
			w.WriteHeader(http.StatusForbidden)
			return
		}
	}
	if r.URL.Path == "/v1/pair" && r.Method == "POST" {
		if decDevID != "" || !localSource(src) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		var req struct {
			Code      string `json:"code"`
			Name      string `json:"name"`
			ClientPub string `json:"client_pub"`
		}
		if json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048)).Decode(&req) != nil {
			w.WriteHeader(400)
			return
		}
		if strings.TrimSpace(req.ClientPub) != "" && g.e2eeID != nil {
			token, id, saltB64, err := g.pairWithE2EE(req.Code, req.Name, req.ClientPub)
			if err != nil {
				w.WriteHeader(410)
				return
			}
			reply := map[string]string{
				"token":       token,
				"id":          id,
				"host":        g.hostname,
				"e2ee_salt":   saltB64,
				"gateway_pub": g.e2eeID.PublicKeyB64(),
				"gateway_id":  g.e2eeID.GatewayID(),
			}
			if relayURL := g.activeRelayURL(); relayURL != "" {
				reply["relay_url"] = relayURL
			}
			jsonOut(w, reply)
			return
		}
		token, id, err := g.pair(req.Code, req.Name)
		if err != nil {
			w.WriteHeader(410)
			return
		}
		jsonOut(w, map[string]string{"token": token, "id": id, "host": g.hostname})
		return
	}
	id := g.authorize(r)
	if id == "" || (decDevID != "" && decDevID != id) {
		w.WriteHeader(401)
		return
	}
	if !g.routeAllowsReq(r, id) {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	switch r.Method + " " + r.URL.Path {
	case "POST /v1/e2ee/upgrade":
		g.handleE2EEUpgrade(w, r, id)
	case "GET /v1/state":
		ov := g.overview()
		if g.authorize(r) != id {
			w.WriteHeader(401)
			return
		}
		if !g.routeAllowsReq(r, id) {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		if decDevID == "" {
			if relayURL := g.activeRelayURL(); relayURL != "" {
				w.Header().Set(e2ee.HeaderCloudURL, relayURL)
			}
		}
		peer, ok := g.peerEntry(id)
		if !ok {
			w.WriteHeader(401)
			return
		}
		var a access
		if peer.FullAccess {
			if !ov.desktop || ov.account == "" {
				fail(w, errDesktopUnavailable)
				return
			}
			a = fullAccess(ov.account)
		} else {
			a = peer.Access
			// An empty scope resets the client navigation stack. A restarting
			// desktop cannot confirm a grant yet. Withhold all data until it can.
			if a.Scope != "" && a.Account != "" && (!ov.desktop || ov.account == "") {
				fail(w, errDesktopUnavailable)
				return
			}
			// A grant for account A is not permission to see account B's
			// project names or first lines. Return an empty state so old clients
			// clear protected navigation too. Keep the original grant intact.
			if a.Scope != "" && (a.Account == "" || a.Account != ov.account) {
				jsonOut(w, Overview{Host: ov.Host, Projects: []Project{}, Chats: []Chat{}, AccountChanged: true})
				return
			}
		}
		if ov.desktop && ov.account == a.Account {
			ov.Scope = a.Scope
			ov.GrantVersion = a.version()
			ov.Review = a.Review
			ov.Changes = a.Changes
			ov.PatchApproval = a.canApproveFiles()
			ov.Goals = a.Goals
			ov.Files = a.Files
			ov.Workspace = a.Files && a.Workspace
			ov.Documents = a.Scope != "" && a.Account != ""
			ov.SkillAdmin = a.Scope == "*" && a.SkillAdmin
			ov.MCPAdmin = a.Scope == "*" && a.MCPAdmin
			ov.MCPDetails = a.Scope == "*" && a.MCPDetails
			ov.TurnSpeed = a.Scope == "*" && a.TurnSpeed
			ov.CockpitQuotas = a.Scope == "*" && a.CockpitQuotas
			ov.UsageHistory = a.Scope == "*" && a.UsageHistory
			ov.PluginLifecycle = a.Scope == "*" && a.PluginLifecycle
			ov.PluginAdmin = a.Scope == "*" && a.PluginAdmin
			ov.Compact = a.Compact
			ov.MemoryAdmin = a.Scope == "*" && a.MemoryAdmin
			ov.Schedules = a.Scope == "*" && a.Schedules
			ov.ScheduleAdmin = ov.Schedules && a.ScheduleAdmin
			ov.TerminalCommands = a.TerminalCommands
			ov.TerminalStop = a.TerminalCommands && a.TerminalStop
			if a.Scope != "" {
				ov.Attachments = true
				ov.MaxUploadMB = EffectiveMaxUploadMB()
				ov.RelayMaxUploadMB = defaultRelayMaxUploadMB
			}
		}
		ov.applyExtendedAccess(a)
		if ov.Platform == "" {
			ov.Platform = runtime.GOOS
		}
		if ov.GatewayVersion == "" {
			ov.GatewayVersion = gatewayVersion
		}
		if ov.Scope != "*" {
			ov.Cursor = ""
			ov.ArchivedCount = nil
		}
		if ov.Scope == "" {
			ov.Chats = visibleCards(ov.Chats, access{})
			ov.ActiveTerminals = 0
		} else {
			ov.Chats = visibleCards(ov.Chats, a)
			if ov.Scope != "*" {
				ov.ActiveTerminals = ov.threadTerminals[ov.Scope]
			}
		}
		ov.PendingAttention = countPendingAttention(ov.Chats)
		jsonOutReq(w, r, ov)
		g.stamp(id, r)
	case "POST /v1/attachments":
		g.handleAttachmentUpload(w, r, id)
	case "GET /v1/outline", "GET /v1/workspace", "GET /v1/files", "GET /v1/changes", "GET /v1/history", "GET /v1/items", "GET /v1/item", "GET /v1/events", "POST /v1/action", "GET /v1/library", "GET /v1/threads", "GET /v1/image", "GET /v1/queue", "GET /v1/details":
		g.conversations(w, r, id)
	case "POST /v1/push/register", "DELETE /v1/push/register":
		g.handlePushRegister(w, r, id)
	case "GET /v1/push/settings", "PUT /v1/push/settings", "POST /v1/push/settings":
		g.handlePushSettings(w, r, id)
	case "POST /v1/push/test":
		g.handlePushTest(w, r, id)
	case "GET /v1/voice/settings", "PUT /v1/voice/settings", "POST /v1/voice/settings":
		g.handleVoiceSettings(w, r, id)
	case "POST /v1/audio/dictate":
		g.handleAudioDictate(w, r, id)
	case "GET /v1/realtime/voices":
		g.handleRealtimeVoices(w, r, id)
	case "PUT /v1/realtime/voice", "POST /v1/realtime/voice":
		g.handleRealtimeVoiceUpdate(w, r, id)
	case "POST /v1/realtime/start":
		g.handleRealtimeStart(w, r, id)
	case "GET /v1/realtime/events":
		g.handleRealtimeEvents(w, r, id)
	case "POST /v1/realtime/audio":
		g.handleRealtimeAudio(w, r, id)
	case "POST /v1/realtime/text":
		g.handleRealtimeText(w, r, id)
	case "POST /v1/realtime/stop":
		g.handleRealtimeStop(w, r, id)
	case "DELETE /v1/device":
		if err := g.revoke(id); err != nil {
			w.WriteHeader(500)
			return
		}
		w.WriteHeader(204)
	default:
		if strings.HasPrefix(r.URL.Path, "/v1/attachments/") {
			g.handleAttachmentRoute(w, r, id)
			return
		}
		if r.URL.Path == "/v1/push/channels" || strings.HasPrefix(r.URL.Path, "/v1/push/channels/") {
			g.handlePushChannels(w, r, id)
			return
		}
		http.NotFound(w, r)
	}
}
func load(dir string) (*gateway, tls.Certificate, error) {
	if err := prepareState(dir); err != nil {
		return nil, tls.Certificate{}, err
	}
	h, _ := os.Hostname()
	h = strings.TrimSuffix(h, ".local")
	g := &gateway{dir: dir, hostname: h, admin: random(32), last: make(map[string]lastSync)}
	pair, e := cert(stateDir(dir))
	if e != nil {
		return nil, pair, e
	}
	g.pin = digest(pair.Certificate[0])
	e2eeID, e := e2ee.LoadOrCreateIdentity(stateDir(dir))
	if e != nil {
		return nil, pair, fmt.Errorf("e2ee identity: %w", e)
	}
	g.e2eeID = e2eeID
	data, e := os.ReadFile(filepath.Join(stateDir(dir), "peers.json"))
	if e == nil {
		e = json.Unmarshal(data, &g.peers)
	} else if os.IsNotExist(e) {
		e = nil
	}
	if e != nil {
		return nil, pair, fmt.Errorf("device store: %w", e)
	}
	for i := range g.peers {
		if !g.peers[i].Restricted {
			g.peers[i].FullAccess = true
		}
	}
	return g, pair, nil
}
