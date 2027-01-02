package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"codex-mobile/host/internal/e2ee"
	"codex-mobile/host/internal/relay"
)

func TestGatewayRelayE2EEFullFlow(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatalf("load gateway: %v", err)
	}
	g.updated = time.Now()
	g.cached = Overview{Host: "TestMac", Connected: true, desktop: true, account: desktopAccount{Type: "apiKey"}.key(), Projects: []Project{}, Chats: []Chat{}}
	g.lanAddressesFunc = func() []string { return []string{"10.10.20.50", "192.168.50.88"} }

	// 1. Without relay URL, uri() emits v=1 (strict v0.3.0 compatibility)
	g.issue()
	v1URI := g.uri()
	u1, err := url.Parse(v1URI)
	if err != nil || u1.Query().Get("v") != "1" || u1.Query().Get("r") != "" || u1.Query().Get("pk") != "" {
		t.Fatalf("expected strict v=1 URI when relay inactive, got %q", v1URI)
	}

	// 2. With active relay URL, uri() emits v=2 with &r= and &pk=
	const fakeRelayURL = "https://r-deadbeef.hk1.modex.page"
	g.relayMu.Lock()
	g.relayURLOverride = fakeRelayURL
	g.relayMu.Unlock()

	v2URI := g.uri()
	u2, err := url.Parse(v2URI)
	if err != nil || u2.Query().Get("v") != "2" || u2.Query().Get("r") != fakeRelayURL || u2.Query().Get("pk") != g.e2eeID.PublicKeyB64() {
		t.Fatalf("expected v=2 URI with relay & pubkey, got %q", v2URI)
	}
	offerCode := u2.Query().Get("k")

	// Mount relay HTTP server onto in-process StreamListener
	ln := relay.NewStreamListener()
	srv := g.newRelayHTTPServer()
	go func() { _ = srv.Serve(ln) }()
	defer func() {
		_ = srv.Close()
		_ = ln.Close()
	}()

	dialRelay := &http.Client{
		Transport: &http.Transport{
			DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
				c1, c2 := net.Pipe()
				ln.EnqueueContext(ctx, c2)
				return c1, nil
			},
		},
	}

	// 3. Plaintext API calls over StreamListener must return HTTP 426 e2ee_required
	for _, path := range []string{"/v1/state", "/v1/pair", "/v1/e2ee/upgrade"} {
		resp, err := dialRelay.Get("http://relay.local" + path)
		if err != nil {
			t.Fatalf("GET %s: %v", path, err)
		}
		resp.Body.Close()
		if resp.StatusCode != http.StatusUpgradeRequired {
			t.Fatalf("plaintext %s over relay got %d, want 426", path, resp.StatusCode)
		}
	}

	// 4. GET /healthz returns e2ee_pub and gateway_id
	hResp, err := dialRelay.Get("http://relay.local/healthz")
	if err != nil {
		t.Fatal(err)
	}
	var health struct {
		Status    string `json:"status"`
		E2EE      bool   `json:"e2ee"`
		E2EEPub   string `json:"e2ee_pub"`
		GatewayID string `json:"gateway_id"`
	}
	if err := json.NewDecoder(hResp.Body).Decode(&health); err != nil {
		t.Fatal(err)
	}
	hResp.Body.Close()
	if !health.E2EE || health.E2EEPub != g.e2eeID.PublicKeyB64() || health.GatewayID != g.e2eeID.GatewayID() {
		t.Fatalf("unexpected /healthz: %+v", health)
	}

	// 5. Remote encrypted pairing via POST /v1/e2ee/pair
	clientID, err := e2ee.GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	shared, err := clientID.ECDH(health.E2EEPub)
	if err != nil {
		t.Fatal(err)
	}
	pairKey := e2ee.DerivePairKey(shared, clientID.PublicKeyB64(), health.E2EEPub)
	pairPlain, _ := json.Marshal(map[string]string{"code": offerCode, "name": "Remote iPhone"})
	pairCipher, err := e2ee.Encrypt(pairKey, pairPlain, e2ee.PairFrameAAD(clientID.PublicKeyB64(), "c2s"))
	if err != nil {
		t.Fatal(err)
	}
	envBody, _ := json.Marshal(e2ee.EncryptedPairEnvelope{
		ClientPub:  clientID.PublicKeyB64(),
		Ciphertext: base64.StdEncoding.EncodeToString(pairCipher),
	})
	pResp, err := dialRelay.Post("http://relay.local/v1/e2ee/pair", "application/json", bytes.NewReader(envBody))
	if err != nil {
		t.Fatal(err)
	}
	var outerPair struct {
		Ciphertext string `json:"ciphertext"`
	}
	_ = json.NewDecoder(pResp.Body).Decode(&outerPair)
	pResp.Body.Close()
	if pResp.StatusCode != 200 || outerPair.Ciphertext == "" {
		t.Fatalf("pair HTTP %d", pResp.StatusCode)
	}
	respEnc, _ := e2ee.DecodeBase64Flexible(outerPair.Ciphertext)
	respPlain, err := e2ee.Decrypt(pairKey, respEnc, e2ee.PairFrameAAD(clientID.PublicKeyB64(), "s2c"))
	if err != nil {
		t.Fatalf("decrypt pair response: %v", err)
	}
	var pairWrapped struct {
		Status int `json:"status"`
		Body   struct {
			Token     string `json:"token"`
			ID        string `json:"id"`
			Host      string `json:"host"`
			E2EESalt  string `json:"e2ee_salt"`
			GatewayID string `json:"gateway_id"`
			RelayURL  string `json:"relay_url"`
		} `json:"body"`
	}
	if err := json.Unmarshal(respPlain, &pairWrapped); err != nil {
		t.Fatal(err)
	}
	if pairWrapped.Status != 200 || pairWrapped.Body.Token == "" || pairWrapped.Body.E2EESalt == "" || pairWrapped.Body.RelayURL != fakeRelayURL {
		t.Fatalf("unexpected pair reply: %+v", pairWrapped)
	}
	salt, _ := e2ee.DecodeBase64Flexible(pairWrapped.Body.E2EESalt)
	devID := pairWrapped.Body.ID
	devKey := e2ee.DeriveDeviceKey(shared, salt, devID)

	// 6. Authenticated encrypted GET /v1/state via POST /v1/e2ee/rpc
	rpcMeta := e2ee.InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/state",
		Headers: map[string]string{"Authorization": "Bearer " + pairWrapped.Body.Token},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "state-req-0001",
	}
	rpcPlain, _ := e2ee.EncodeBinaryHTTPRequest(rpcMeta, nil, false)
	rpcEnc, _ := e2ee.Encrypt(devKey, rpcPlain, e2ee.FrameAAD(devID, "c2s"))
	req, _ := http.NewRequest(http.MethodPost, "http://relay.local/v1/e2ee/rpc", bytes.NewReader(rpcEnc))
	req.Header.Set(e2ee.HeaderDeviceID, devID)
	req.Header.Set(e2ee.HeaderAcceptEnc, "bin2,flate")
	sResp, err := dialRelay.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	sEnc, _ := io.ReadAll(sResp.Body)
	sResp.Body.Close()
	if sResp.StatusCode != 200 {
		t.Fatalf("rpc /v1/state HTTP %d: %s", sResp.StatusCode, string(sEnc))
	}
	sPlain, err := e2ee.Decrypt(devKey, sEnc, e2ee.FrameAAD(devID, "s2c"))
	if err != nil {
		t.Fatal(err)
	}
	status, hdrs, body, err := e2ee.DecodeBinaryHTTPResponse(sPlain)
	if err != nil || status != 200 || hdrs[e2ee.HeaderCloudURL] != fakeRelayURL || hdrs[e2ee.HeaderLANAddresses] != "10.10.20.50,192.168.50.88" {
		t.Fatalf("inner state status=%d hdrs=%v err=%v", status, hdrs, err)
	}
	if sResp.Header.Get(e2ee.HeaderLANAddresses) != "" {
		t.Fatalf("outer relay response leaked LAN addresses: %q", sResp.Header.Get(e2ee.HeaderLANAddresses))
	}
	var ov Overview
	if err := json.Unmarshal(body, &ov); err != nil || !ov.Connected || ov.Host != "TestMac" {
		t.Fatalf("unexpected overview: %+v (err=%v)", ov, err)
	}
	if !g.last[devID].Relay {
		t.Fatalf("expected lastSync.Relay=true after relay state fetch")
	}

	// 7. Silent upgrade for legacy v0.3.0 LAN device via POST /v1/e2ee/upgrade
	g.issue()
	legacyTok, legacyID, err := g.pair(g.offer.Code, "Legacy v0.3.0 Phone")
	if err != nil {
		t.Fatal(err)
	}
	legClient, _ := e2ee.GenerateIdentity()
	upBody, _ := json.Marshal(map[string]string{"client_pub": legClient.PublicKeyB64()})
	upReq := httptest.NewRequest(http.MethodPost, "https://127.0.0.1:47357/v1/e2ee/upgrade", bytes.NewReader(upBody))
	upReq.RemoteAddr = "127.0.0.1:54321"
	upReq.TLS = &tls.ConnectionState{}
	upReq.Header.Set("Authorization", "Bearer "+legacyTok)
	upRec := httptest.NewRecorder()
	g.mobile(upRec, upReq)
	if upRec.Code != 200 {
		t.Fatalf("LAN /v1/e2ee/upgrade got %d: %s", upRec.Code, upRec.Body.String())
	}
	var upResp struct {
		DeviceID   string `json:"device_id"`
		GatewayPub string `json:"gateway_pub"`
		E2EESalt   string `json:"e2ee_salt"`
		RelayURL   string `json:"relay_url"`
	}
	if err := json.Unmarshal(upRec.Body.Bytes(), &upResp); err != nil {
		t.Fatal(err)
	}
	if upResp.DeviceID != legacyID || upResp.RelayURL != fakeRelayURL || upResp.E2EESalt == "" {
		t.Fatalf("unexpected upgrade reply: %+v", upResp)
	}
	legShared, _ := legClient.ECDH(upResp.GatewayPub)
	legSalt, _ := e2ee.DecodeBase64Flexible(upResp.E2EESalt)
	legKey := e2ee.DeriveDeviceKey(legShared, legSalt, legacyID)

	// Legacy device can now immediately call GET /v1/state over relay!
	legMeta := e2ee.InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/state",
		Headers: map[string]string{"Authorization": "Bearer " + legacyTok},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "legacy-upgrade-state-1",
	}
	legPlain, _ := e2ee.EncodeBinaryHTTPRequest(legMeta, nil, false)
	legEnc, _ := e2ee.Encrypt(legKey, legPlain, e2ee.FrameAAD(legacyID, "c2s"))
	legRPCReq, _ := http.NewRequest(http.MethodPost, "http://relay.local/v1/e2ee/rpc", bytes.NewReader(legEnc))
	legRPCReq.Header.Set(e2ee.HeaderDeviceID, legacyID)
	legRPCReq.Header.Set(e2ee.HeaderAcceptEnc, "bin2,flate")
	legRPCResp, err := dialRelay.Do(legRPCReq)
	if err != nil {
		t.Fatal(err)
	}
	legRPCResp.Body.Close()
	if legRPCResp.StatusCode != 200 {
		t.Fatalf("upgraded legacy device relay RPC got %d, want 200", legRPCResp.StatusCode)
	}

	// Verify /v1/e2ee/upgrade cannot be smuggled inside /v1/e2ee/rpc
	badMeta := e2ee.InnerHTTPReqMeta{
		Method:  "POST",
		Path:    "/v1/e2ee/upgrade",
		Headers: map[string]string{"Authorization": "Bearer " + legacyTok},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "smuggle-upgrade-1",
	}
	badPlain, _ := e2ee.EncodeBinaryHTTPRequest(badMeta, upBody, false)
	badEnc, _ := e2ee.Encrypt(legKey, badPlain, e2ee.FrameAAD(legacyID, "c2s"))
	badReq, _ := http.NewRequest(http.MethodPost, "http://relay.local/v1/e2ee/rpc", bytes.NewReader(badEnc))
	badReq.Header.Set(e2ee.HeaderDeviceID, legacyID)
	badResp, err := dialRelay.Do(badReq)
	if err != nil {
		t.Fatal(err)
	}
	badResp.Body.Close()
	if badResp.StatusCode != http.StatusBadRequest {
		t.Fatalf("smuggled /v1/e2ee/upgrade got %d, want 400", badResp.StatusCode)
	}
}

func TestStartRelay_InvalidNodesDoesNotLeavePoolOrServerHanging(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatalf("load gateway: %v", err)
	}

	g.onRelayHTTPStarting = func() {
		t.Error("relay HTTP server launched with invalid nodes")
	}

	var registered atomic.Bool
	disp := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		registered.Store(true)
		w.Header().Set("Content-Type", "application/json")
		_, _ = io.WriteString(w, `{"relay_nodes":[{"id":"broken","url":"","endpoint":"","token":""}]}`)
	}))
	defer disp.Close()

	t.Setenv("MODEX_RELAY_DISABLE", "")
	t.Setenv("MODEX_RELAY_DISPATCHER", disp.URL)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	g.startRelay(ctx)

	if err := ctx.Err(); err != nil {
		t.Fatalf("startRelay did not reject invalid nodes before the timeout: %v", err)
	}
	if !registered.Load() {
		t.Fatal("startRelay returned without contacting the dispatcher")
	}

	g.relayMu.RLock()
	pool := g.relayPool
	g.relayMu.RUnlock()
	if pool != nil {
		t.Fatalf("expected nil relayPool when NewPoolProvider fails, got %v", pool)
	}
	if got := g.activeRelayURL(); got != "" {
		t.Fatalf("expected empty activeRelayURL, got %q", got)
	}
}

func TestStartRelay_PoolStartFailureCleansUpServerAndPool(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatalf("load gateway: %v", err)
	}

	serverStarting := make(chan struct{})
	serverStopped := make(chan struct{})
	var startOnce, stopOnce sync.Once
	g.onRelayHTTPStarting = func() { startOnce.Do(func() { close(serverStarting) }) }
	g.onRelayHTTPStopped = func() { stopOnce.Do(func() { close(serverStopped) }) }

	probeStarted := make(chan struct{})
	var probeOnce sync.Once
	var disp *httptest.Server
	disp = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/healthz" {
			probeOnce.Do(func() { close(probeStarted) })
			<-r.Context().Done()
			return
		}
		w.Header().Set("Content-Type", "application/json")
		resp := map[string]any{
			"relay_nodes": []map[string]any{
				{
					"id":         "node-a",
					"url":        "https://a.example.test",
					"endpoint":   "wss://a.example.test/ws",
					"token":      "tok-a",
					"health_url": disp.URL + "/healthz",
				},
				{
					"id":         "node-b",
					"url":        "https://b.example.test",
					"endpoint":   "wss://b.example.test/ws",
					"token":      "tok-b",
					"health_url": disp.URL + "/healthz",
				},
			},
		}
		_ = json.NewEncoder(w).Encode(resp)
	}))
	defer disp.Close()

	t.Setenv("MODEX_RELAY_DISABLE", "")
	t.Setenv("MODEX_RELAY_DISPATCHER", disp.URL)

	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	done := make(chan struct{})
	go func() {
		defer close(done)
		g.startRelay(ctx)
	}()

	select {
	case <-probeStarted:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for pool.Start initial health probe")
	}
	select {
	case <-serverStarting:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for relay HTTP server to start")
	}

	// Cancel context while pool.Start is probing so pool.Start returns an error.
	cancel()

	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for startRelay to return after pool.Start failure")
	}
	select {
	case <-serverStopped:
	case <-time.After(5 * time.Second):
		t.Fatal("relay HTTP server did not exit after pool.Start failure")
	}

	g.relayMu.RLock()
	pool := g.relayPool
	g.relayMu.RUnlock()
	if pool != nil {
		t.Fatalf("expected relayPool cleared after pool.Start failure, got %v", pool)
	}
	if got := g.activeRelayURL(); got != "" {
		t.Fatalf("expected empty activeRelayURL after pool.Start failure, got %q", got)
	}
}

func TestGatewayAEADCacheInvalidatedOnUpgradeRevokeAndMutation(t *testing.T) {
	dir := t.TempDir()
	g, _, err := load(dir)
	if err != nil {
		t.Fatal(err)
	}
	g.updated = time.Now()
	g.cached = Overview{Host: "TestMac", Connected: true, desktop: true, account: desktopAccount{Type: "apiKey"}.key()}

	// 1. Pair device with E2EE and confirm cached AEAD reuse.
	g.issue()
	c1, err := e2ee.GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	tok, devID, salt1B64, err := g.pairWithE2EE(g.offer.Code, "Phone", c1.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	a1, ok := g.e2eeAEADByDevice(devID)
	if !ok || a1 == nil {
		t.Fatal("expected cached AEAD after pairing")
	}
	a2, ok := g.e2eeAEADByDevice(devID)
	if !ok || a1 != a2 {
		t.Fatal("expected identical cached AEAD instance on repeated lookups")
	}

	shared1, _ := c1.ECDH(g.e2eeID.PublicKeyB64())
	salt1, _ := e2ee.DecodeBase64Flexible(salt1B64)
	oldKey := e2ee.DeriveDeviceKey(shared1, salt1, devID)

	// 2. Rotate key via upgradeDeviceE2EE -> old cached AEAD must be rejected immediately.
	c2, err := e2ee.GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	salt2B64, err := g.upgradeDeviceE2EE(devID, c2.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	shared2, _ := c2.ECDH(g.e2eeID.PublicKeyB64())
	salt2, _ := e2ee.DecodeBase64Flexible(salt2B64)
	newKey := e2ee.DeriveDeviceKey(shared2, salt2, devID)

	h := g.newE2EEHandler()
	sendPing := func(key []byte, reqID string) int {
		meta := e2ee.InnerHTTPReqMeta{
			Method:  "GET",
			Path:    "/v1/ping",
			Headers: map[string]string{"Authorization": "Bearer " + tok},
			TSMs:    time.Now().UnixMilli(),
			ReqID:   reqID,
		}
		plain, _ := e2ee.EncodeBinaryHTTPRequest(meta, nil, false)
		enc, _ := e2ee.Encrypt(key, plain, e2ee.FrameAAD(devID, "c2s"))
		req := httptest.NewRequest(http.MethodPost, "https://relay.local/v1/e2ee/rpc", bytes.NewReader(enc))
		req = req.WithContext(e2ee.WithRelayTransport(req.Context()))
		req.Header.Set(e2ee.HeaderDeviceID, devID)
		req.Header.Set(e2ee.HeaderAcceptEnc, "bin2,flate")
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		return rec.Code
	}
	if code := sendPing(oldKey, "stale-old-key-1"); code != http.StatusUnauthorized {
		t.Fatalf("stale key after upgrade got %d, want 401", code)
	}
	if code := sendPing(newKey, "fresh-new-key-1"); code != http.StatusOK {
		t.Fatalf("new key after upgrade got %d, want 200", code)
	}

	// 3. Revoke device -> cached AEAD evicted immediately; new key fails with 401.
	if err := g.revoke(devID); err != nil {
		t.Fatal(err)
	}
	if _, ok := g.e2eeAEADByDevice(devID); ok {
		t.Fatal("revoked device must not return cached AEAD")
	}
	if code := sendPing(newKey, "revoked-key-1"); code != http.StatusUnauthorized {
		t.Fatalf("revoked device got %d, want 401", code)
	}

	// 4. Direct peer slice mutation (as in unit tests) also purges stale cache entries safely under -race.
	g.issue()
	_, dev2, _, err := g.pairWithE2EE(g.offer.Code, "Phone2", c1.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	if _, ok := g.e2eeAEADByDevice(dev2); !ok {
		t.Fatal("expected dev2 cached")
	}
	var wg sync.WaitGroup
	for i := 0; i < 6; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			for j := 0; j < 20; j++ {
				if idx == 0 && j == 10 {
					g.mu.Lock()
					g.peers = nil
					g.mu.Unlock()
				} else {
					_, _ = g.e2eeAEADByDevice(dev2)
				}
			}
		}(i)
	}
	wg.Wait()
	if _, ok := g.e2eeAEADByDevice(dev2); ok {
		t.Fatal("direct peer removal must invalidate cached AEAD")
	}
}
