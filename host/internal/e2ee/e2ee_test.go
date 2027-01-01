package e2ee

import (
	"bufio"
	"bytes"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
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

	var sawSpoofedLANHeader bool
	h := &Handler{
		Identity:     gwID,
		StrictReplay: true,
		CloudURL:     func() string { return "https://r-a1b2c3d4.hk1.modex.page" },
		LANAddresses: func() string { return "10.10.20.50,192.168.50.88" },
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
			if r.Header.Get(HeaderLANAddresses) != "" {
				sawSpoofedLANHeader = true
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

	// 0. /healthz must never leak LAN addresses in plaintext
	hzReq := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	hzReq = hzReq.WithContext(WithRelayTransport(hzReq.Context()))
	hzRec := httptest.NewRecorder()
	h.ServeHTTP(hzRec, hzReq)
	if hzRec.Code != http.StatusOK || hzRec.Header().Get(HeaderLANAddresses) != "" || strings.Contains(hzRec.Body.String(), "10.10.20.50") {
		t.Fatalf("/healthz leaked LAN addresses: code=%d hdr=%q body=%s", hzRec.Code, hzRec.Header().Get(HeaderLANAddresses), hzRec.Body.String())
	}

	// 1. Binary v2 + flate RPC round-trip (spoofed inbound X-Modex-LAN-Addresses must be stripped)
	meta := InnerHTTPReqMeta{
		Method: "GET",
		Path:   "/v1/state",
		Headers: map[string]string{
			"Authorization":    "Bearer " + validTok,
			HeaderLANAddresses: "192.168.99.99",
		},
		TSMs:  time.Now().UnixMilli(),
		ReqID: "req-12345678",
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
	if hdrs[HeaderLANAddresses] != "10.10.20.50,192.168.50.88" {
		t.Fatalf("missing encrypted lan addresses header: %#v", hdrs)
	}
	if rpcRec.Header().Get(HeaderLANAddresses) != "" {
		t.Fatalf("outer relay response must not expose %s in plaintext", HeaderLANAddresses)
	}
	if sawSpoofedLANHeader {
		t.Fatalf("inbound spoofed %s header was not stripped", HeaderLANAddresses)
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

func TestHandlerRealtimeStreamSSEAndRPCBlock(t *testing.T) {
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
	devID := "dev_rt_01"
	devKey := DeriveDeviceKey(shared, salt, devID)
	validTok := "tok_123456789012345678901234567890123456789"

	var gotPath, gotSession string
	h := &Handler{
		Identity:     gwID,
		StrictReplay: true,
		LookupKey: func(id string) ([]byte, bool) {
			if id == devID {
				return devKey, true
			}
			return nil, false
		},
		ValidateToken: func(raw string) (string, bool) {
			return devID, raw == validTok
		},
		InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			gotPath = r.URL.Path
			gotSession = r.URL.Query().Get("session")
			if r.URL.Path == "/v1/realtime/events" && gotSession == "rt_sess_42" {
				w.Header().Set("Content-Type", "application/x-ndjson")
				_, _ = io.WriteString(w, `{"kind":"started","version":"v2"}`+"\n")
				_, _ = io.WriteString(w, `{"kind":"outputAudio","audio":{"data":"AAAA","sampleRate":24000,"numChannels":1}}`+"\n")
				return
			}
			http.NotFound(w, r)
		}),
	}

	// 1. /v1/realtime/events must be blocked inside /v1/e2ee/rpc
	badMeta := InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/realtime/events?session=rt_sess_42",
		Headers: map[string]string{"Authorization": "Bearer " + validTok},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "rt-rpc-block-1",
	}
	badPlain, _ := EncodeBinaryHTTPRequest(badMeta, nil, false)
	badEnc, _ := Encrypt(devKey, badPlain, FrameAAD(devID, "c2s"))
	badReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(badEnc))
	badReq.Header.Set(HeaderDeviceID, devID)
	badRec := httptest.NewRecorder()
	h.ServeHTTP(badRec, badReq)
	if badRec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 blocking /v1/realtime/events in RPC, got %d body=%s", badRec.Code, badRec.Body.String())
	}

	// 2. /v1/e2ee/stream with Session routes to /v1/realtime/events?session=...
	openBody, _ := json.Marshal(StreamOpenRequest{
		Session: "rt_sess_42",
		Grant:   "gv1",
		Auth:    "Bearer " + validTok,
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "rt-stream-open-1",
	})
	openEnc, _ := Encrypt(devKey, openBody, FrameAAD(devID, "stream-open"))
	stReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(openEnc))
	stReq = stReq.WithContext(WithRelayTransport(stReq.Context()))
	stReq.Header.Set(HeaderDeviceID, devID)
	stReq.Header.Set(HeaderAcceptEnc, "flate")
	stRec := httptest.NewRecorder()
	h.ServeHTTP(stRec, stReq)
	if stRec.Code != http.StatusOK || gotPath != "/v1/realtime/events" || gotSession != "rt_sess_42" {
		t.Fatalf("realtime stream failed: code=%d path=%q session=%q body=%s", stRec.Code, gotPath, gotSession, stRec.Body.String())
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
			t.Fatalf("decode b64: %v", err)
		}
		plain, err := Decrypt(devKey, rawFrame, FrameSeqAAD(devID, "stream-s2c", seq))
		if err != nil {
			t.Fatalf("decrypt seq=%d: %v", seq, err)
		}
		events = append(events, string(plain[1:]))
		seq++
	}
	if len(events) != 2 || !strings.Contains(events[0], `"started"`) || !strings.Contains(events[1], `"outputAudio"`) {
		t.Fatalf("unexpected realtime SSE events: %#v", events)
	}

	// 3. Mismatched path for session must fail cleanly with 400
	mismatchBody, _ := json.Marshal(StreamOpenRequest{
		Session: "rt_sess_42",
		Path:    "/v1/events",
		Auth:    "Bearer " + validTok,
		TSMs:    time.Now().UnixMilli(),
		ReqID:   "rt-stream-mismatch-1",
	})
	mismatchEnc, _ := Encrypt(devKey, mismatchBody, FrameAAD(devID, "stream-open"))
	mReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(mismatchEnc))
	mReq.Header.Set(HeaderDeviceID, devID)
	mRec := httptest.NewRecorder()
	h.ServeHTTP(mRec, mReq)
	if mRec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 on mismatched stream path, got %d", mRec.Code)
	}
}

func TestReplayGuard_BlocksExactTwoWindowBoundaryReplay(t *testing.T) {
	const window = 5 * time.Minute
	t0 := time.Unix(1700000000, 250_000)
	now := t0
	g := NewReplayGuardWithOptions(window, 16, func() time.Time { return now })

	// Client clock ahead by +window (still valid inside ±window).
	tsMs := t0.UnixMilli() + window.Milliseconds()
	if code, _ := g.Check("dev-1", "req-boundary-0001", tsMs); code != "" {
		t.Fatalf("initial valid request rejected: %s", code)
	}

	// Replay at exact t0 + 2*window: |nowMs - tsMs| == windowMs is still accepted by the
	// timestamp check, so the dedup entry MUST still reject the duplicate reqID.
	now = t0.Add(2 * window)
	if code, _ := g.Check("dev-1", "req-boundary-0001", tsMs); code != ErrReplayDetected {
		t.Fatalf("replay at exact t0+2*window got %q, want %q", code, ErrReplayDetected)
	}

	// Same millisecond with higher sub-millisecond nanoseconds (UnixMilli truncation window).
	now = t0.Add(2*window + 500*time.Microsecond)
	if code, _ := g.Check("dev-1", "req-boundary-0001", tsMs); code != ErrReplayDetected {
		t.Fatalf("replay inside same-ms truncation window got %q, want %q", code, ErrReplayDetected)
	}
}

type failingFlushResponseWriter struct {
	header     http.Header
	statusCode int
	buf        bytes.Buffer
	flushErr   error
	failWriteN int
	writeCalls int
	flushCalls int
}

func newFailingFlushResponseWriter(flushErr error, failWriteN int) *failingFlushResponseWriter {
	return &failingFlushResponseWriter{
		header:     make(http.Header),
		flushErr:   flushErr,
		failWriteN: failWriteN,
	}
}

func (w *failingFlushResponseWriter) Header() http.Header { return w.header }
func (w *failingFlushResponseWriter) WriteHeader(code int) {
	if w.statusCode == 0 {
		w.statusCode = code
	}
}
func (w *failingFlushResponseWriter) Write(p []byte) (int, error) {
	w.writeCalls++
	if w.writeCalls <= w.failWriteN {
		return 0, net.ErrClosed
	}
	return w.buf.Write(p)
}
func (w *failingFlushResponseWriter) Flush() {
	_ = w.FlushError()
}
func (w *failingFlushResponseWriter) FlushError() error {
	w.flushCalls++
	return w.flushErr
}

func makeStreamOpenRequest(t *testing.T, devID string, devKey []byte, tok, reqID string) *http.Request {
	t.Helper()
	openBody, _ := json.Marshal(StreamOpenRequest{
		Thread: "thread-1",
		Auth:   "Bearer " + tok,
		TSMs:   time.Now().UnixMilli(),
		ReqID:  reqID,
	})
	openEnc, err := Encrypt(devKey, openBody, FrameAAD(devID, "stream-open"))
	if err != nil {
		t.Fatal(err)
	}
	req := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(openEnc))
	req = req.WithContext(WithRelayTransport(req.Context()))
	req.Header.Set(HeaderDeviceID, devID)
	return req
}

func TestHandleStream_PropagatesFlushErrorAndPreventsFinishCorruptReemit(t *testing.T) {
	devKey, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	const (
		devID = "dev-sse-1"
		tok   = "tok_123456789012345678901234567890123456789"
	)

	t.Run("propagates underlying FlushError to inner handler ResponseController", func(t *testing.T) {
		var encodeErr, flushErr error
		h := &Handler{
			StrictReplay:  true,
			LookupKey:     func(id string) ([]byte, bool) { return devKey, id == devID },
			ValidateToken: func(raw string) (string, bool) { return devID, raw == tok },
			InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/x-ndjson")
				encodeErr = json.NewEncoder(w).Encode(map[string]string{"kind": "snapshot"})
				flushErr = http.NewResponseController(w).Flush()
			}),
		}

		fw := newFailingFlushResponseWriter(net.ErrClosed, 0)
		h.ServeHTTP(fw, makeStreamOpenRequest(t, devID, devKey, tok, "stream-flush-err-1"))

		if !errors.Is(encodeErr, net.ErrClosed) && !errors.Is(flushErr, net.ErrClosed) {
			t.Fatalf("underlying FlushError was swallowed: encodeErr=%v flushErr=%v (flushCalls=%d)",
				encodeErr, flushErr, fw.flushCalls)
		}
	})

	t.Run("write failure stops finish() from re-emitting stale buffered lines with skipped seq", func(t *testing.T) {
		var innerWriteErr error
		h := &Handler{
			StrictReplay:  true,
			LookupKey:     func(id string) ([]byte, bool) { return devKey, id == devID },
			ValidateToken: func(raw string) (string, bool) { return devID, raw == tok },
			InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "application/x-ndjson")
				_, innerWriteErr = io.WriteString(w, "{\"kind\":\"a\"}\n{\"kind\":\"b\"}\n")
			}),
		}

		// Fail first underlying Write, succeed if finish() erroneously attempts a second Write.
		fw := newFailingFlushResponseWriter(nil, 1)
		h.ServeHTTP(fw, makeStreamOpenRequest(t, devID, devKey, tok, "stream-write-err-1"))

		if !errors.Is(innerWriteErr, net.ErrClosed) {
			t.Fatalf("expected innerWriteErr=net.ErrClosed, got %v", innerWriteErr)
		}
		if fw.buf.Len() != 0 {
			t.Fatalf("finish() emitted residual/corrupt frame after write failure: %q", fw.buf.String())
		}
	})

	t.Run("empty 200 stream still sets SSE response headers", func(t *testing.T) {
		h := &Handler{
			StrictReplay:  true,
			LookupKey:     func(id string) ([]byte, bool) { return devKey, id == devID },
			ValidateToken: func(raw string) (string, bool) { return devID, raw == tok },
			InnerHandler:  http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {}),
		}

		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, makeStreamOpenRequest(t, devID, devKey, tok, "stream-empty-200-1"))

		if rec.Code != http.StatusOK {
			t.Fatalf("status=%d, want 200", rec.Code)
		}
		if ct := rec.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/event-stream") {
			t.Fatalf("empty 200 stream missing text/event-stream Content-Type, got %q", ct)
		}
		if caps := rec.Header().Get(HeaderCaps); caps != SupportedCaps {
			t.Fatalf("empty 200 stream missing %s=%q, got %q", HeaderCaps, SupportedCaps, caps)
		}
	})

	t.Run("forwards incremental sync query parameters to inner /v1/events", func(t *testing.T) {
		var gotQuery map[string]string
		h := &Handler{
			StrictReplay:  true,
			LookupKey:     func(id string) ([]byte, bool) { return devKey, id == devID },
			ValidateToken: func(raw string) (string, bool) { return devID, raw == tok },
			InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				q := r.URL.Query()
				gotQuery = map[string]string{
					"thread":     q.Get("thread"),
					"itemWindow": q.Get("itemWindow"),
					"sinceRev":   q.Get("sinceRev"),
					"anchorTurn": q.Get("anchorTurn"),
					"anchorItem": q.Get("anchorItem"),
				}
				w.Header().Set("Content-Type", "application/x-ndjson")
				_, _ = io.WriteString(w, "{\"kind\":\"sync\",\"unchanged\":true}\n")
			}),
		}

		openBody, _ := json.Marshal(StreamOpenRequest{
			Thread:     "thread-sync-1",
			ItemWindow: 200,
			SinceRev:   "REV-1:11",
			AnchorTurn: "turn-9",
			AnchorItem: "item-42",
			Auth:       "Bearer " + tok,
			TSMs:       time.Now().UnixMilli(),
			ReqID:      "stream-sync-params-1",
		})
		openEnc, err := Encrypt(devKey, openBody, FrameAAD(devID, "stream-open"))
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(openEnc))
		req = req.WithContext(WithRelayTransport(req.Context()))
		req.Header.Set(HeaderDeviceID, devID)
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)

		if rec.Code != http.StatusOK {
			t.Fatalf("status=%d", rec.Code)
		}
		if gotQuery["thread"] != "thread-sync-1" || gotQuery["itemWindow"] != "200" ||
			gotQuery["sinceRev"] != "REV-1:11" || gotQuery["anchorTurn"] != "turn-9" ||
			gotQuery["anchorItem"] != "item-42" {
			t.Fatalf("unexpected inner query params: %+v", gotQuery)
		}
	})
}
