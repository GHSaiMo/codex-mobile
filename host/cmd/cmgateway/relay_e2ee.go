package main

import (
	"context"
	"crypto/cipher"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"time"

	"codex-mobile/host/internal/e2ee"
	"codex-mobile/host/internal/relay"
)

func (g *gateway) activeRelayURL() string {
	g.relayMu.RLock()
	override := g.relayURLOverride
	pool := g.relayPool
	g.relayMu.RUnlock()
	if override != "" {
		return override
	}
	if pool != nil && pool.Connected() {
		return strings.TrimRight(strings.TrimSpace(pool.PublicURL()), "/")
	}
	return ""
}

type cachedPeerAEAD struct {
	rawKey string
	aead   cipher.AEAD
}

func (g *gateway) syncE2EECacheLocked(peers []device) {
	next := make(map[string]cachedPeerAEAD, len(peers))
	g.e2eeCacheMu.RLock()
	prev := g.e2eeCache
	g.e2eeCacheMu.RUnlock()
	for _, p := range peers {
		if p.ID == "" || p.E2EEKey == "" {
			continue
		}
		if prev != nil {
			if ent, ok := prev[p.ID]; ok && ent.rawKey == p.E2EEKey && ent.aead != nil {
				next[p.ID] = ent
				continue
			}
		}
		raw, err := e2ee.DecodeBase64Flexible(p.E2EEKey)
		if err != nil || len(raw) != e2ee.KeySize {
			continue
		}
		gcm, err := e2ee.NewAEAD(raw)
		if err != nil {
			continue
		}
		next[p.ID] = cachedPeerAEAD{rawKey: p.E2EEKey, aead: gcm}
	}
	g.e2eeCacheMu.Lock()
	g.e2eeCache = next
	g.e2eeCacheMu.Unlock()
}

func (g *gateway) e2eeAEADByDevice(deviceID string) (cipher.AEAD, bool) {
	var rawKey string
	g.mu.Lock()
	for _, p := range g.peers {
		if p.ID == deviceID {
			rawKey = p.E2EEKey
			break
		}
	}
	g.mu.Unlock()
	if rawKey == "" {
		g.e2eeCacheMu.RLock()
		_, stale := g.e2eeCache[deviceID]
		g.e2eeCacheMu.RUnlock()
		if stale {
			g.e2eeCacheMu.Lock()
			delete(g.e2eeCache, deviceID)
			g.e2eeCacheMu.Unlock()
		}
		return nil, false
	}
	g.e2eeCacheMu.RLock()
	if ent, ok := g.e2eeCache[deviceID]; ok && ent.rawKey == rawKey && ent.aead != nil {
		g.e2eeCacheMu.RUnlock()
		return ent.aead, true
	}
	g.e2eeCacheMu.RUnlock()

	raw, err := e2ee.DecodeBase64Flexible(rawKey)
	if err != nil || len(raw) != e2ee.KeySize {
		return nil, false
	}
	gcm, err := e2ee.NewAEAD(raw)
	if err != nil {
		return nil, false
	}
	g.e2eeCacheMu.Lock()
	if g.e2eeCache == nil {
		g.e2eeCache = make(map[string]cachedPeerAEAD, 4)
	}
	g.e2eeCache[deviceID] = cachedPeerAEAD{rawKey: rawKey, aead: gcm}
	g.e2eeCacheMu.Unlock()
	return gcm, true
}

func (g *gateway) e2eeKeyByDevice(deviceID string) ([]byte, bool) {
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if p.ID == deviceID && p.E2EEKey != "" {
			raw, err := e2ee.DecodeBase64Flexible(p.E2EEKey)
			if err == nil && len(raw) == e2ee.KeySize {
				return raw, true
			}
			return nil, false
		}
	}
	return nil, false
}

func (g *gateway) validateBearerToken(rawToken string) (string, bool) {
	if len(rawToken) != 43 {
		return "", false
	}
	hash := digest([]byte(rawToken))
	g.mu.Lock()
	defer g.mu.Unlock()
	for _, p := range g.peers {
		if matches(p.Digest, hash) {
			return p.ID, true
		}
	}
	return "", false
}

func (g *gateway) pairWithE2EE(code, name, clientPub string) (tok, id, saltB64 string, err error) {
	clientPub = strings.TrimSpace(clientPub)
	if clientPub == "" {
		tok, id, err = g.pair(code, name)
		return tok, id, "", err
	}
	if g.e2eeID == nil {
		return "", "", "", errors.New("e2ee unavailable")
	}
	name = strings.TrimSpace(name)
	if name == "" || len([]rune(name)) > 48 || strings.ContainsAny(name, "\x00\r\n") {
		return "", "", "", errors.New("invalid name")
	}
	// Pre-check offer validity before running P-256 ECDH so unauthenticated
	// callers cannot burn host CPU when no valid pairing offer is active.
	g.mu.Lock()
	offerValid := matches(g.offer.Code, code) && time.Now().Before(g.offer.Until) && len(g.peers) < 12
	g.mu.Unlock()
	if !offerValid {
		return "", "", "", errors.New("invalid offer")
	}

	shared, err := g.e2eeID.ECDH(clientPub)
	if err != nil {
		return "", "", "", err
	}
	salt, err := e2ee.RandomBytes(16)
	if err != nil {
		return "", "", "", err
	}

	g.mu.Lock()
	defer g.mu.Unlock()
	if !matches(g.offer.Code, code) || !time.Now().Before(g.offer.Until) || len(g.peers) >= 12 {
		return "", "", "", errors.New("invalid offer")
	}
	tok = random(32)
	id = random(12)
	devKey := e2ee.DeriveDeviceKey(shared, salt, id)
	peer := device{
		ID:      id,
		Name:    name,
		Digest:  digest([]byte(tok)),
		E2EEKey: base64.RawURLEncoding.EncodeToString(devKey),
		Created: time.Now(),
	}
	next := append(append([]device(nil), g.peers...), peer)
	if err = g.persist(next); err != nil {
		return "", "", "", err
	}
	g.offer = grant{}
	return tok, id, base64.RawURLEncoding.EncodeToString(salt), nil
}

func (g *gateway) upgradeDeviceE2EE(id, clientPub string) (string, error) {
	if g.e2eeID == nil {
		return "", errors.New("e2ee unavailable")
	}
	shared, err := g.e2eeID.ECDH(strings.TrimSpace(clientPub))
	if err != nil {
		return "", err
	}
	salt, err := e2ee.RandomBytes(16)
	if err != nil {
		return "", err
	}
	devKey := e2ee.DeriveDeviceKey(shared, salt, id)

	g.mu.Lock()
	defer g.mu.Unlock()
	idx := -1
	for i, p := range g.peers {
		if p.ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return "", errors.New("unknown device")
	}
	next := append([]device(nil), g.peers...)
	next[idx].E2EEKey = base64.RawURLEncoding.EncodeToString(devKey)
	if err := g.persist(next); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(salt), nil
}

func (g *gateway) handleE2EEUpgrade(w http.ResponseWriter, r *http.Request, id string) {
	if e2ee.IsRelayTransport(r.Context()) || e2ee.IsE2EEDecrypted(r.Context()) {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	if g.e2eeID == nil {
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	var req struct {
		ClientPub string `json:"client_pub"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 2048)).Decode(&req) != nil || strings.TrimSpace(req.ClientPub) == "" {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	saltB64, err := g.upgradeDeviceE2EE(id, req.ClientPub)
	if err != nil {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	resp := map[string]string{
		"device_id":   id,
		"gateway_pub": g.e2eeID.PublicKeyB64(),
		"gateway_id":  g.e2eeID.GatewayID(),
		"e2ee_salt":   saltB64,
	}
	if relayURL := g.activeRelayURL(); relayURL != "" {
		resp["relay_url"] = relayURL
	}
	jsonOut(w, resp)
}

func (g *gateway) newE2EEHandler() *e2ee.Handler {
	relayMaxBytes := EffectiveRelayMaxUploadMB() << 20
	return &e2ee.Handler{
		Identity:         g.e2eeID,
		LookupKey:        g.e2eeKeyByDevice,
		LookupAEAD:       g.e2eeAEADByDevice,
		ValidateToken:    g.validateBearerToken,
		InnerHandler:     http.HandlerFunc(g.mobile),
		CloudURL:         g.activeRelayURL,
		LANAddresses:     g.activeLANAddressesHeader,
		StrictReplay:     true,
		MaxPayloadBytes:  relayMaxBytes,
		MaxResponseBytes: relayMaxBytes,
		IsOfficialHost:   isOfficialModexRelayHost,
		PairDispatcher: func(rawPairBody []byte, clientPubB64 string, _ *http.Request) ([]byte, string, int, error) {
			var req struct {
				Code string `json:"code"`
				Name string `json:"name"`
			}
			if err := json.Unmarshal(rawPairBody, &req); err != nil {
				return []byte(`{"error":"invalid_request"}`), "", http.StatusBadRequest, nil
			}
			tok, id, saltB64, err := g.pairWithE2EE(req.Code, req.Name, clientPubB64)
			if err != nil {
				return []byte(`{"error":"invalid_offer"}`), "", http.StatusGone, nil
			}
			reply := map[string]string{
				"token":     tok,
				"id":        id,
				"host":      g.hostname,
				"e2ee_salt": saltB64,
			}
			if g.e2eeID != nil {
				reply["gateway_id"] = g.e2eeID.GatewayID()
			}
			if relayURL := g.activeRelayURL(); relayURL != "" {
				reply["relay_url"] = relayURL
			}
			out, err := json.Marshal(reply)
			return out, id, http.StatusOK, err
		},
	}
}

func (g *gateway) newRelayHTTPServer() *http.Server {
	return &http.Server{
		Handler:           e2ee.RelayGuardMiddleware(g.newE2EEHandler()),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       0,
		WriteTimeout:      0,
		IdleTimeout:       60 * time.Second,
		MaxHeaderBytes:    8192,
		ConnContext: func(ctx context.Context, _ net.Conn) context.Context {
			return e2ee.WithRelayTransport(ctx)
		},
	}
}

func (g *gateway) startRelay(ctx context.Context) {
	if strings.EqualFold(strings.TrimSpace(os.Getenv("MODEX_RELAY_DISABLE")), "1") ||
		strings.EqualFold(strings.TrimSpace(os.Getenv("MODEX_RELAY_DISABLE")), "true") {
		return
	}
	if g.e2eeID == nil {
		return
	}
	dispatcher := strings.TrimSpace(os.Getenv("MODEX_RELAY_DISPATCHER"))
	if dispatcher == "" {
		dispatcher = relay.DefaultDispatcherURL
	}
	if rawCustomMB := rawCustomRelayMaxUploadMB(); rawCustomMB > 0 {
		if isSelfHostedRelayConfigured() {
			log.Printf("relay: custom self-hosted relay max payload enabled (%d MiB, ceiling %d MiB)", EffectiveRelayMaxUploadMB(), maxCustomRelayMaxUploadMB)
		} else if rawCustomMB > defaultRelayMaxUploadMB {
			log.Printf("relay: ignoring MODEX_CUSTOM_RELAY_MAX_MB=%d on official shared relay; enforcing %d MiB cap", rawCustomMB, defaultRelayMaxUploadMB)
		}
	}
	machineID, err := relay.LoadOrCreateMachineID(stateDir(g.dir))
	if err != nil {
		log.Printf("relay: machine id unavailable: %v", err)
		return
	}

	backoff := 3 * time.Second
	for {
		if ctx.Err() != nil {
			return
		}
		regCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
		nodes, err := relay.RegisterNodes(regCtx, dispatcher, machineID, nil)
		cancel()
		if err != nil {
			log.Printf("relay: register failed (retrying in %s): %v", backoff, err)
			timer := time.NewTimer(backoff)
			select {
			case <-ctx.Done():
				timer.Stop()
				return
			case <-timer.C:
			}
			if backoff < time.Minute {
				backoff *= 2
				if backoff > time.Minute {
					backoff = time.Minute
				}
			}
			continue
		}

		listener := relay.NewStreamListener()
		pool, err := relay.NewPoolProvider(relay.PoolConfig{
			Nodes:    nodes,
			Listener: listener,
			RefreshFunc: func(rctx context.Context) ([]relay.NodeConfig, error) {
				return relay.RegisterNodes(rctx, dispatcher, machineID, nil)
			},
			OnConnected: func(node relay.NodeConfig) {
				log.Printf("relay: connected (%s) %s", node.ID, node.URL)
			},
			OnEndpointChanged: func(node relay.NodeConfig) {
				log.Printf("relay: active node -> %s (%s)", node.ID, node.URL)
			},
		})
		if err != nil {
			_ = listener.Close()
			log.Printf("relay: init pool failed: %v", err)
			return
		}

		srv := g.newRelayHTTPServer()
		cleanup := func() {
			_ = srv.Close()
			_ = listener.Close()
		}
		stopWatch := context.AfterFunc(ctx, cleanup)
		// Report the launch synchronously so it is observable when startRelay returns.
		if g.onRelayHTTPStarting != nil {
			g.onRelayHTTPStarting()
		}
		onStopped := g.onRelayHTTPStopped
		go func() {
			if onStopped != nil {
				defer onStopped()
			}
			if err := srv.Serve(listener); err != nil && !errors.Is(err, http.ErrServerClosed) && !errors.Is(err, net.ErrClosed) {
				log.Printf("relay http server stopped: %v", err)
			}
		}()

		g.relayMu.Lock()
		g.relayPool = pool
		g.relayMu.Unlock()
		if err := pool.Start(ctx); err != nil {
			log.Printf("relay: start pool failed: %v", err)
			g.relayMu.Lock()
			if g.relayPool == pool {
				g.relayPool = nil
			}
			g.relayMu.Unlock()
			stopWatch()
			cleanup()
		}
		return
	}
}
