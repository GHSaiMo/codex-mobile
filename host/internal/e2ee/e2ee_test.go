package e2ee

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"
)

func TestIdentityPersistenceAndECDH(t *testing.T) {
	dir := t.TempDir()
	id1, err := LoadOrCreateIdentity(dir)
	if err != nil {
		t.Fatalf("LoadOrCreateIdentity: %v", err)
	}
	id2, err := LoadOrCreateIdentity(dir)
	if err != nil {
		t.Fatalf("reload identity: %v", err)
	}
	if id1.PublicKeyB64() != id2.PublicKeyB64() || id1.GatewayID() != id2.GatewayID() {
		t.Fatalf("identity changed across reload")
	}
	if got := GatewayIDFromPubKeyB64(id1.PublicKeyB64()); got != id1.GatewayID() || !strings.HasPrefix(got, "gw_") {
		t.Fatalf("GatewayID mismatch: %q vs %q", got, id1.GatewayID())
	}

	client, err := GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	s1, err := id1.ECDH(client.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	s2, err := client.ECDH(id1.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(s1, s2) {
		t.Fatal("ECDH shared secret mismatch")
	}
}

func TestRelayGuardBlocksPlaintextAPI(t *testing.T) {
	inner := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
	})
	guarded := RelayGuardMiddleware(inner)

	blocked := []struct{ method, path string }{
		{"GET", "/v1/state"},
		{"POST", "/v1/pair"},
		{"POST", "/v1/action"},
		{"GET", "/v1/events?thread=t1"},
		{"POST", "/v1/e2ee/upgrade"},
		{"DELETE", "/v1/device"},
	}
	for _, tc := range blocked {
		req := httptest.NewRequest(tc.method, tc.path, nil)
		req = req.WithContext(WithRelayTransport(req.Context()))
		rec := httptest.NewRecorder()
		guarded.ServeHTTP(rec, req)
		if rec.Code != http.StatusUpgradeRequired {
			t.Fatalf("%s %s over relay: got %d, want 426", tc.method, tc.path, rec.Code)
		}
		if !strings.Contains(rec.Body.String(), "e2ee_required") {
			t.Fatalf("%s %s body=%s", tc.method, tc.path, rec.Body.String())
		}
	}

	// Non-relay (LAN) traffic passes untouched
	lanReq := httptest.NewRequest("GET", "/v1/state", nil)
	lanRec := httptest.NewRecorder()
	guarded.ServeHTTP(lanRec, lanReq)
	if lanRec.Code != http.StatusOK {
		t.Fatalf("LAN GET /v1/state got %d, want 200", lanRec.Code)
	}
}

func TestHandlerRPCReplayAndStreamSSE(t *testing.T) {
	gwID, err := GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	clientID, err := GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	shared, err := clientID.ECDH(gwID.PublicKeyB64())
	if err != nil {
		t.Fatal(err)
	}
	salt, _ := RandomBytes(16)
	devID := "dev_test_01"
	devKey := DeriveDeviceKey(shared, salt, devID)
	validTok := "tok_123456789012345678901234567890123456789"

	largeJSON := fmt.Sprintf(`{"ok":true,"pad":%q}`, strings.Repeat("hello-modex-e2ee-", 80))

	h := &Handler{
		Identity:     gwID,
		StrictReplay: true,
		CloudURL:     func() string { return "https://r-a1b2c3d4.hk1.modex.page" },
		LookupKey: func(id string) ([]byte, bool) {
			if id == devID {
				return devKey, true
			}
			return nil, false
		},
		ValidateToken: func(raw string) (string, bool) {
			if raw == validTok {
				return devID, true
			}
			if raw == "other_device_token" {
				return "dev_other", true
			}
			return "", false
		},
		InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if DecryptedDeviceID(r.Context()) != devID {
				w.WriteHeader(http.StatusForbidden)
				return
			}
			switch r.URL.Path {
			case "/v1/state":
				w.Header().Set("Content-Type", "application/json")
				_, _ = io.WriteString(w, largeJSON)
			case "/v1/events":
				if r.URL.Query().Get("thread") == "denied" {
					w.WriteHeader(http.StatusForbidden)
					return
				}
				w.Header().Set("Content-Type", "application/x-ndjson")
				_, _ = io.WriteString(w, fmt.Sprintf(`{"kind":"snapshot","pad":%q}`+"\n", strings.Repeat("snap-", 200)))
				_, _ = io.WriteString(w, `{"kind":"ping"}`+"\n")
			default:
				http.NotFound(w, r)
			}
		}),
	}

	// 1. Binary v2 + flate RPC round-trip
	meta := InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/state",
		Headers: map[string]string{"Authorization": "Bearer " + validTok},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "req-12345678",
	}
	reqPlain, err := EncodeBinaryHTTPRequest(meta, nil, false)
	if err != nil {
		t.Fatal(err)
	}
	reqEnc, err := Encrypt(devKey, reqPlain, FrameAAD(devID, "c2s"))
	if err != nil {
		t.Fatal(err)
	}
	rpcReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(reqEnc))
	rpcReq = rpcReq.WithContext(WithRelayTransport(rpcReq.Context()))
	rpcReq.Header.Set(HeaderDeviceID, devID)
	rpcReq.Header.Set(HeaderAcceptEnc, "bin2,flate")
	rpcRec := httptest.NewRecorder()
	h.ServeHTTP(rpcRec, rpcReq)
	if rpcRec.Code != http.StatusOK {
		t.Fatalf("RPC status=%d body=%s", rpcRec.Code, rpcRec.Body.String())
	}
	respPlain, err := Decrypt(devKey, rpcRec.Body.Bytes(), FrameAAD(devID, "s2c"))
	if err != nil {
		t.Fatalf("decrypt RPC resp: %v", err)
	}
	if respPlain[0] != FrameTypeBinFlate {
		t.Fatalf("expected flate-compressed binary v2 frame (0x02), got 0x%02x", respPlain[0])
	}
	status, hdrs, body, err := DecodeBinaryHTTPResponse(respPlain)
	if err != nil || status != 200 || string(body) != largeJSON {
		t.Fatalf("decoded RPC mismatch: status=%d err=%v len=%d", status, err, len(body))
	}
	if hdrs[HeaderCloudURL] != "https://r-a1b2c3d4.hk1.modex.page" {
		t.Fatalf("missing encrypted cloud url header: %#v", hdrs)
	}

	// 2. Replay attack with identical ciphertext must return 409
	replayReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(reqEnc))
	replayReq = replayReq.WithContext(WithRelayTransport(replayReq.Context()))
	replayReq.Header.Set(HeaderDeviceID, devID)
	replayRec := httptest.NewRecorder()
	h.ServeHTTP(replayRec, replayReq)
	if replayRec.Code != http.StatusConflict {
		t.Fatalf("replay status=%d, want 409", replayRec.Code)
	}

	// 3. Cross-device token smuggling must return 401
	smuggleMeta := InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/state",
		Headers: map[string]string{"Authorization": "Bearer other_device_token"},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "req-smuggle-1",
	}
	smugglePlain, _ := EncodeBinaryHTTPRequest(smuggleMeta, nil, false)
	smuggleEnc, _ := Encrypt(devKey, smugglePlain, FrameAAD(devID, "c2s"))
	smuggleReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(smuggleEnc))
	smuggleReq.Header.Set(HeaderDeviceID, devID)
	smuggleRec := httptest.NewRecorder()
	h.ServeHTTP(smuggleRec, smuggleReq)
	if smuggleRec.Code != http.StatusUnauthorized {
		t.Fatalf("cross-device token status=%d, want 401", smuggleRec.Code)
	}

	// 4. Encrypted SSE stream with monotonic seq AAD & flate compression
	openBody, _ := json.Marshal(StreamOpenRequest{
		Thread: "thread-1",
		Grant:  "gv1",
		Auth:   "Bearer " + validTok,
		TSMs:   time.Now().UnixMilli(),
		ReqID:  "stream-req-1",
	})
	openEnc, _ := Encrypt(devKey, openBody, FrameAAD(devID, "stream-open"))
	stReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(openEnc))
	stReq = stReq.WithContext(WithRelayTransport(stReq.Context()))
	stReq.Header.Set(HeaderDeviceID, devID)
	stReq.Header.Set(HeaderAcceptEnc, "flate")
	stRec := httptest.NewRecorder()
	h.ServeHTTP(stRec, stReq)
	if stRec.Code != http.StatusOK || !strings.HasPrefix(stRec.Header().Get("Content-Type"), "text/event-stream") {
		t.Fatalf("stream status=%d ct=%q body=%s", stRec.Code, stRec.Header().Get("Content-Type"), stRec.Body.String())
	}

	scanner := bufio.NewScanner(stRec.Body)
	var events []string
	var seq uint64
	for scanner.Scan() {
		line := scanner.Text()
		if !strings.HasPrefix(line, "data: ") {
			continue
		}
		rawFrame, err := base64.RawURLEncoding.DecodeString(strings.TrimPrefix(line, "data: "))
		if err != nil {
			t.Fatalf("decode sse b64 seq=%d: %v", seq, err)
		}
		plain, err := Decrypt(devKey, rawFrame, FrameSeqAAD(devID, "stream-s2c", seq))
		if err != nil {
			t.Fatalf("decrypt sse seq=%d: %v", seq, err)
		}
		var payload []byte
		switch plain[0] {
		case StreamFlagRaw:
			payload = plain[1:]
		case StreamFlagFlate:
			payload, err = InflateRaw(plain[1:], MaxResponseBytes)
			if err != nil {
				t.Fatalf("inflate sse seq=%d: %v", seq, err)
			}
		default:
			t.Fatalf("unknown stream flag 0x%02x", plain[0])
		}
		events = append(events, string(payload))
		seq++
	}
	if len(events) != 2 || !strings.Contains(events[0], `"snapshot"`) || !strings.Contains(events[1], `"ping"`) {
		t.Fatalf("unexpected decrypted SSE events: %#v", events)
	}

	// 5. Pre-stream 403 returns encrypted _http_error frame inside SSE
	deniedBody, _ := json.Marshal(StreamOpenRequest{
		Thread: "denied",
		Auth:   "Bearer " + validTok,
		TSMs:   time.Now().UnixMilli(),
		ReqID:  "stream-req-2",
	})
	deniedEnc, _ := Encrypt(devKey, deniedBody, FrameAAD(devID, "stream-open"))
	dReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(deniedEnc))
	dReq.Header.Set(HeaderDeviceID, devID)
	dRec := httptest.NewRecorder()
	h.ServeHTTP(dRec, dReq)
	if dRec.Code != http.StatusOK {
		t.Fatalf("denied SSE outer status=%d, want 200", dRec.Code)
	}
	b64Line := strings.TrimPrefix(strings.TrimSpace(dRec.Body.String()), "data: ")
	encErrFrame, _ := base64.RawURLEncoding.DecodeString(b64Line)
	decErr, err := Decrypt(devKey, encErrFrame, FrameSeqAAD(devID, "stream-s2c", 0))
	if err != nil || !strings.Contains(string(decErr[1:]), `"status":403`) {
		t.Fatalf("expected encrypted _http_error 403, got err=%v payload=%s", err, string(decErr))
	}
}
