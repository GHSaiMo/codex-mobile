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
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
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

func TestLoadOrCreateIdentityRejectsSymlink(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("unix symlink test")
	}
	dir := t.TempDir()
	otherDir := t.TempDir()
	if _, err := LoadOrCreateIdentity(otherDir); err != nil {
		t.Fatal(err)
	}
	target := filepath.Join(otherDir, "e2ee_identity.json")
	if err := os.Chmod(target, 0644); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(target, filepath.Join(dir, "e2ee_identity.json")); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadOrCreateIdentity(dir); err == nil {
		t.Fatal("expected symlink e2ee_identity.json to be rejected")
	}
	fi, err := os.Stat(target)
	if err != nil {
		t.Fatal(err)
	}
	if fi.Mode().Perm() != 0644 {
		t.Fatalf("symlink target permissions modified to %o", fi.Mode().Perm())
	}
}

func TestHandlerBind1ResponseAndStreamAADBinding(t *testing.T) {
	gwID, err := GenerateIdentity()
	if err != nil {
		t.Fatal(err)
	}
	devKey, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	const (
		devID = "dev-bind1-test"
		tok   = "tok_123456789012345678901234567890123456789"
	)
	h := &Handler{
		Identity:      gwID,
		StrictReplay:  false,
		LookupKey:     func(id string) ([]byte, bool) { return devKey, id == devID },
		ValidateToken: func(raw string) (string, bool) { return devID, raw == tok },
		InnerHandler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			switch r.URL.Path {
			case "/v1/ping":
				w.Header().Set("Content-Type", "application/json")
				_, _ = io.WriteString(w, `{"ok":true}`)
			case "/v1/events":
				w.Header().Set("Content-Type", "application/x-ndjson")
				_, _ = io.WriteString(w, `{"kind":"ping"}`+"\n")
				_, _ = io.WriteString(w, `{"kind":"pong"}`+"\n")
			default:
				http.NotFound(w, r)
			}
		}),
	}

	// 1. /healthz advertises bind1 in enc and bind-v1 in X-Modex-E2EE-Caps.
	hzReq := httptest.NewRequest(http.MethodGet, "/healthz", nil)
	hzRec := httptest.NewRecorder()
	h.ServeHTTP(hzRec, hzReq)
	if !strings.Contains(hzRec.Header().Get(HeaderCaps), "bind-v1") || !strings.Contains(hzRec.Body.String(), `"bind1"`) {
		t.Fatalf("missing bind1 capability advertisement: hdr=%q body=%s", hzRec.Header().Get(HeaderCaps), hzRec.Body.String())
	}

	// 2. RPC with bind1 binds s2c AAD to reqID; legacy AAD and wrong reqID fail decryption.
	const rpcReqID = "bind1-rpc-req-0001"
	meta := InnerHTTPReqMeta{
		Method:  "GET",
		Path:    "/v1/ping",
		Headers: map[string]string{"Authorization": "Bearer " + tok},
		TSMs:    time.Now().UnixMilli(),
		ReqID:   rpcReqID,
	}
	plainReq, _ := EncodeBinaryHTTPRequest(meta, nil, false)
	encReq, _ := Encrypt(devKey, plainReq, FrameAAD(devID, "c2s"))
	req := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(encReq))
	req = req.WithContext(WithRelayTransport(req.Context()))
	req.Header.Set(HeaderDeviceID, devID)
	req.Header.Set(HeaderAcceptEnc, "bin2,flate,bind1")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("bind1 RPC status=%d body=%s", rec.Code, rec.Body.String())
	}
	if _, err := Decrypt(devKey, rec.Body.Bytes(), FrameAAD(devID, "s2c")); err == nil {
		t.Fatal("bind1 response must not decrypt under unbound legacy s2c AAD")
	}
	if _, err := Decrypt(devKey, rec.Body.Bytes(), FrameBoundAAD(devID, "s2c", "other-req-id-9999")); err == nil {
		t.Fatal("bind1 response must not decrypt under different reqID")
	}
	decPlain, err := Decrypt(devKey, rec.Body.Bytes(), FrameBoundAAD(devID, "s2c", rpcReqID))
	if err != nil {
		t.Fatalf("decrypt bound s2c failed: %v", err)
	}
	status, _, body, err := DecodeBinaryHTTPResponse(decPlain)
	if err != nil || status != 200 || string(body) != `{"ok":true}` {
		t.Fatalf("unexpected bound RPC payload: status=%d body=%q err=%v", status, string(body), err)
	}

	// 3. bind1 rejects empty reqID (even with StrictReplay=false) and colon in reqID.
	for _, tc := range []struct {
		reqID, wantCode string
	}{
		{"", ErrReplayRequired},
		{"bad:req:id-1234", ErrReplayInvalidID},
	} {
		badMeta := InnerHTTPReqMeta{
			Method:  "GET",
			Path:    "/v1/ping",
			Headers: map[string]string{"Authorization": "Bearer " + tok},
			TSMs:    time.Now().UnixMilli(),
			ReqID:   tc.reqID,
		}
		bp, _ := EncodeBinaryHTTPRequest(badMeta, nil, false)
		be, _ := Encrypt(devKey, bp, FrameAAD(devID, "c2s"))
		br := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(be))
		br.Header.Set(HeaderDeviceID, devID)
		br.Header.Set(HeaderAcceptEnc, "bin2,bind1")
		bw := httptest.NewRecorder()
		h.ServeHTTP(bw, br)
		if bw.Code != http.StatusBadRequest || bw.Header().Get(HeaderError) != tc.wantCode {
			t.Fatalf("reqID=%q got %d/%q, want 400/%q", tc.reqID, bw.Code, bw.Header().Get(HeaderError), tc.wantCode)
		}
	}

	// 4. Stream with bind1 binds every SSE frame to openReq.ReqID + seq.
	const streamReqID = "bind1-stream-0001"
	openBody, _ := json.Marshal(StreamOpenRequest{
		Thread: "thread-1",
		Auth:   "Bearer " + tok,
		TSMs:   time.Now().UnixMilli(),
		ReqID:  streamReqID,
	})
	openEnc, _ := Encrypt(devKey, openBody, FrameAAD(devID, "stream-open"))
	stReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/stream", bytes.NewReader(openEnc))
	stReq = stReq.WithContext(WithRelayTransport(stReq.Context()))
	stReq.Header.Set(HeaderDeviceID, devID)
	stReq.Header.Set(HeaderAcceptEnc, "flate,bind1")
	stRec := httptest.NewRecorder()
	h.ServeHTTP(stRec, stReq)
	if stRec.Code != http.StatusOK {
		t.Fatalf("bind1 stream status=%d body=%s", stRec.Code, stRec.Body.String())
	}
	scanner := bufio.NewScanner(stRec.Body)
	var seq uint64
	for scanner.Scan() {
		line := scanner.Text()
		if !strings.HasPrefix(line, "data: ") {
			continue
		}
		rawFrame, err := base64.RawURLEncoding.DecodeString(strings.TrimPrefix(line, "data: "))
		if err != nil {
			t.Fatal(err)
		}
		if _, err := Decrypt(devKey, rawFrame, FrameSeqAAD(devID, "stream-s2c", seq)); err == nil {
			t.Fatalf("bind1 stream frame seq=%d must not decrypt under legacy unbound AAD", seq)
		}
		if _, err := Decrypt(devKey, rawFrame, FrameBoundSeqAAD(devID, "stream-s2c", "other-stream-999", seq)); err == nil {
			t.Fatalf("bind1 stream frame seq=%d must not decrypt under another stream reqID", seq)
		}
		if _, err := Decrypt(devKey, rawFrame, FrameBoundSeqAAD(devID, "stream-s2c", streamReqID, seq)); err != nil {
			t.Fatalf("bind1 stream frame seq=%d decrypt failed: %v", seq, err)
		}
		seq++
	}
	if seq != 2 {
		t.Fatalf("expected 2 bound stream frames, got %d", seq)
	}
}

type blockingBodyReader struct {
	chunk    []byte
	sent     bool
	entered  chan struct{}
	release  chan struct{}
	enterHit sync.Once
}

func (b *blockingBodyReader) Read(p []byte) (int, error) {
	b.enterHit.Do(func() { close(b.entered) })
	if !b.sent {
		b.sent = true
		n := copy(p, b.chunk)
		return n, nil
	}
	<-b.release
	return 0, io.EOF
}

func TestHandlerDecryptRateLimitsSpoofedCFAndInFlightBudget(t *testing.T) {
	devKey, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	const devID = "dev-dos-test"

	// 1. Direct relay X-Forwarded-For takes priority over spoofable CF-Connecting-IP + CF-Ray.
	spoofReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", nil)
	spoofReq = spoofReq.WithContext(WithRelayTransport(spoofReq.Context()))
	spoofReq.Header.Set("X-Forwarded-For", "198.51.100.77")
	spoofReq.Header.Set("CF-Connecting-IP", "203.0.113.9")
	spoofReq.Header.Set("CF-Ray", "0123456789abcdef-HKG")
	if got := extractClientIP(spoofReq); got != "198.51.100.77" {
		t.Fatalf("extractClientIP prioritized spoofable CF-Connecting-IP over XFF: got %q", got)
	}
	// Invalid CF-Ray format is ignored even without XFF.
	badCFReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", nil)
	badCFReq = badCFReq.WithContext(WithRelayTransport(badCFReq.Context()))
	badCFReq.RemoteAddr = "10.0.0.5:1234"
	badCFReq.Header.Set("CF-Connecting-IP", "203.0.113.9")
	badCFReq.Header.Set("CF-Ray", "fake")
	if got := extractClientIP(badCFReq); got != "10.0.0.5" {
		t.Fatalf("extractClientIP accepted invalid CF-Ray: got %q", got)
	}

	// 2. Rotating X-Forwarded-For still trips per-device decrypt failure cap & warn body cap.
	h := &Handler{
		StrictReplay:              true,
		DecryptFailLimitPerMin:    20,
		DecryptFailLimitPerDevice: 5,
		DecryptFailLimitGlobal:    100,
		LookupKey:                 func(id string) ([]byte, bool) { return devKey, id == devID },
		InnerHandler:              http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) }),
	}
	for i := 0; i < 3; i++ {
		req := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader([]byte("bad-ciphertext-0123456789abcdef")))
		req = req.WithContext(WithRelayTransport(req.Context()))
		req.Header.Set(HeaderDeviceID, devID)
		req.Header.Set("X-Forwarded-For", fmt.Sprintf("198.51.100.%d", i+1))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d got %d, want 401", i, rec.Code)
		}
	}
	// After 3 failures on devID, bodies > 1 MiB must fail fast with 413.
	bigReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(make([]byte, defaultDecryptWarnBodyCapBytes+1)))
	bigReq = bigReq.WithContext(WithRelayTransport(bigReq.Context()))
	bigReq.Header.Set(HeaderDeviceID, devID)
	bigReq.Header.Set("X-Forwarded-For", "198.51.100.99")
	bigRec := httptest.NewRecorder()
	h.ServeHTTP(bigRec, bigReq)
	if bigRec.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("warn-capped oversized body got %d, want 413", bigRec.Code)
	}
	// 2 more failures hit per-device cap of 5 despite distinct IPs.
	for i := 3; i < 5; i++ {
		req := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader([]byte("bad-ciphertext-0123456789abcdef")))
		req = req.WithContext(WithRelayTransport(req.Context()))
		req.Header.Set(HeaderDeviceID, devID)
		req.Header.Set("X-Forwarded-For", fmt.Sprintf("198.51.100.%d", i+1))
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != http.StatusUnauthorized {
			t.Fatalf("attempt %d got %d, want 401", i, rec.Code)
		}
	}
	blockedReq := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader([]byte("bad-ciphertext-0123456789abcdef")))
	blockedReq = blockedReq.WithContext(WithRelayTransport(blockedReq.Context()))
	blockedReq.Header.Set(HeaderDeviceID, devID)
	blockedReq.Header.Set("X-Forwarded-For", "203.0.113.200")
	blockedRec := httptest.NewRecorder()
	h.ServeHTTP(blockedRec, blockedReq)
	if blockedRec.Code != http.StatusTooManyRequests || blockedRec.Header().Get(HeaderError) != "e2ee_decrypt_rate_limited" {
		t.Fatalf("expected 429 per-device decrypt limit, got %d/%q", blockedRec.Code, blockedRec.Header().Get(HeaderError))
	}

	// 3. Aggregate in-flight body budget rejects concurrent excess under -race and releases cleanly.
	bh := &Handler{
		StrictReplay:           true,
		DecryptFailLimitPerMin: -1,
		MaxInFlightRPCBytes:    128 << 10,
		LookupKey:              func(id string) ([]byte, bool) { return devKey, id == devID },
		InnerHandler:           http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(200) }),
	}
	slow := &blockingBodyReader{
		chunk:   bytes.Repeat([]byte("A"), 96<<10),
		entered: make(chan struct{}),
		release: make(chan struct{}),
	}
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		r1 := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", slow)
		r1.ContentLength = -1 // chunked/unknown length
		r1.Header.Set(HeaderDeviceID, devID)
		w1 := httptest.NewRecorder()
		bh.ServeHTTP(w1, r1)
	}()
	<-slow.entered
	// Give the first goroutine time to reserve its 96 KiB chunk and block on second Read.
	deadline := time.Now().Add(2 * time.Second)
	for bh.inFlightRPCBytes.Load() < 64<<10 && time.Now().Before(deadline) {
		time.Sleep(5 * time.Millisecond)
	}
	// Concurrent request needing 96 KiB exceeds the 128 KiB aggregate budget -> 429 e2ee_busy.
	r2 := httptest.NewRequest(http.MethodPost, "/v1/e2ee/rpc", bytes.NewReader(bytes.Repeat([]byte("B"), 96<<10)))
	r2.Header.Set(HeaderDeviceID, devID)
	w2 := httptest.NewRecorder()
	bh.ServeHTTP(w2, r2)
	if w2.Code != http.StatusTooManyRequests || w2.Header().Get(HeaderError) != "e2ee_busy" {
		t.Fatalf("expected 429 e2ee_busy when budget saturated, got %d/%q", w2.Code, w2.Header().Get(HeaderError))
	}
	close(slow.release)
	wg.Wait()
	if got := bh.inFlightRPCBytes.Load(); got != 0 {
		t.Fatalf("inFlightRPCBytes leaked: %d", got)
	}
}

func TestHandlerAEADCacheReuseRotationRevocationAndRace(t *testing.T) {
	key1, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	key2, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	const devID = "dev-cache-1"
	var mu sync.RWMutex
	curKey := key1
	active := true

	h := &Handler{
		LookupKey: func(id string) ([]byte, bool) {
			if id != devID {
				return nil, false
			}
			mu.RLock()
			defer mu.RUnlock()
			if !active {
				return nil, false
			}
			return curKey, true
		},
	}

	a1, ok := h.lookupAEAD(devID)
	if !ok || a1 == nil {
		t.Fatal("expected initial AEAD")
	}
	a2, ok := h.lookupAEAD(devID)
	if !ok || a1 != a2 {
		t.Fatal("expected cached AEAD reuse for unchanged key")
	}

	// Rotate key -> cached AEAD must refresh immediately; old key ciphertext must fail.
	mu.Lock()
	curKey = key2
	mu.Unlock()
	a3, ok := h.lookupAEAD(devID)
	if !ok || a3 == a1 {
		t.Fatal("expected new AEAD after key rotation")
	}
	ct1, _ := EncryptWithAEAD(a1, []byte("hello"), FrameAAD(devID, "c2s"))
	if _, err := DecryptWithAEAD(a3, ct1, FrameAAD(devID, "c2s")); err == nil {
		t.Fatal("rotated AEAD decrypted stale key ciphertext")
	}

	// Revoke device -> lookupAEAD returns false and evicts cache entry.
	mu.Lock()
	active = false
	mu.Unlock()
	if _, ok := h.lookupAEAD(devID); ok {
		t.Fatal("expected revoked device lookup to fail")
	}
	h.aeadCacheMu.RLock()
	_, stillCached := h.aeadCache[devID]
	h.aeadCacheMu.RUnlock()
	if stillCached {
		t.Fatal("revoked device stayed in aeadCache")
	}

	// Concurrent lookup + rotation under -race.
	mu.Lock()
	active = true
	mu.Unlock()
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func(idx int) {
			defer wg.Done()
			for j := 0; j < 50; j++ {
				if idx == 0 {
					mu.Lock()
					if j%2 == 0 {
						curKey = key1
					} else {
						curKey = key2
					}
					mu.Unlock()
				} else {
					_, _ = h.lookupAEAD(devID)
				}
			}
		}(i)
	}
	wg.Wait()
}

func TestReadRPCBodyBudgetedBoundedPrealloc(t *testing.T) {
	h := &Handler{MaxInFlightRPCBytes: 128 << 20}

	// 1. Validated medium Content-Length (128 KiB) pre-sizes cleanly.
	payload128K := bytes.Repeat([]byte("X"), 128<<10)
	out, res, status, code := h.readRPCBodyBudgeted(bytes.NewReader(payload128K), int64(len(payload128K)), MaxEncryptedRPCBytes)
	if res > 0 {
		h.releaseInFlightBytes(res)
	}
	if code != "" || status != 0 || !bytes.Equal(out, payload128K) || cap(out) != len(payload128K) {
		t.Fatalf("128 KiB prealloc mismatch: status=%d code=%q len=%d cap=%d", status, code, len(out), cap(out))
	}

	// 2. Spoofed huge Content-Length (64 MiB) + immediate EOF must NOT pre-allocate 64 MiB.
	out, res, status, code = h.readRPCBodyBudgeted(bytes.NewReader(nil), 64<<20, MaxEncryptedRPCBytes)
	if res > 0 {
		h.releaseInFlightBytes(res)
	}
	if code != "" || status != 0 || len(out) != 0 || cap(out) > maxInitialRPCPreallocBytes {
		t.Fatalf("spoofed Content-Length over-allocated: status=%d code=%q len=%d cap=%d", status, code, len(out), cap(out))
	}
	if got := h.inFlightRPCBytes.Load(); got != 0 {
		t.Fatalf("inFlightRPCBytes leaked after spoofed Content-Length: %d", got)
	}

	// 3. Genuine 1.5 MiB body with matching Content-Length steps cleanly up to exact Content-Length without overshoot.
	payload15M := bytes.Repeat([]byte("Y"), 1536<<10)
	out, res, status, code = h.readRPCBodyBudgeted(bytes.NewReader(payload15M), int64(len(payload15M)), MaxEncryptedRPCBytes)
	if res > 0 {
		h.releaseInFlightBytes(res)
	}
	if code != "" || status != 0 || !bytes.Equal(out, payload15M) || cap(out) > len(payload15M) {
		t.Fatalf("1.5 MiB read mismatch: status=%d code=%q len=%d cap=%d", status, code, len(out), cap(out))
	}
	if got := h.inFlightRPCBytes.Load(); got != 0 {
		t.Fatalf("inFlightRPCBytes leaked after 1.5 MiB read: %d", got)
	}
}

func TestEncryptedSSEWriterShrinksIdleLineBuf(t *testing.T) {
	devKey, err := RandomBytes(KeySize)
	if err != nil {
		t.Fatal(err)
	}
	aead, err := NewAEAD(devKey)
	if err != nil {
		t.Fatal(err)
	}
	rec := httptest.NewRecorder()
	sw := &encryptedSSEWriter{
		w:          rec,
		innerHdr:   make(http.Header),
		statusCode: http.StatusOK,
		aead:       aead,
		deviceID:   "dev-sse-shrink",
	}
	bigSnap := fmt.Sprintf(`{"kind":"snapshot","pad":%q}`+"\n", strings.Repeat("S", 256<<10))
	if _, err := sw.Write([]byte(bigSnap)); err != nil {
		t.Fatal(err)
	}
	if sw.lineBuf.Len() != 0 || sw.lineBuf.Cap() > maxIdleSSELineBufCap {
		t.Fatalf("expected lineBuf shrunk after large snapshot: len=%d cap=%d", sw.lineBuf.Len(), sw.lineBuf.Cap())
	}
	if _, err := sw.Write([]byte(`{"kind":"ping"}` + "\n")); err != nil {
		t.Fatal(err)
	}
	sw.finish()
	if sw.seq != 2 {
		t.Fatalf("expected 2 emitted frames, got %d", sw.seq)
	}
}

func TestHandlerCustomRelayMaxPayloadEnforcesOfficialHostGuard(t *testing.T) {
	id, err := GenerateIdentity()
	if err != nil {
		t.Fatalf("GenerateIdentity: %v", err)
	}
	key := make([]byte, KeySize)
	const devID = "dev-modex-custom-max"
	h := &Handler{
		Identity:         id,
		LookupKey:        func(d string) ([]byte, bool) { return key, d == devID },
		InnerHandler:     http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) }),
		MaxPayloadBytes:  200 << 20,
		MaxResponseBytes: 200 << 20,
		IsOfficialHost: func(host string) bool {
			low := strings.ToLower(host)
			return low == "modex.page" || strings.HasSuffix(low, ".modex.page")
		},
	}

	wantMinBudget := int64((200<<20)+RelayEnvelopeHeadroom) * 2
	if got := h.maxInFlightBudget(); got < wantMinBudget {
		t.Fatalf("auto-scaled maxInFlightBudget() = %d, want >= %d", got, wantMinBudget)
	}

	officialReq := httptest.NewRequest(http.MethodPost, "https://r-1234abcd.hk1.modex.page/v1/e2ee/rpc", bytes.NewReader(nil))
	officialReq.ContentLength = 70 << 20
	officialReq.Header.Set(HeaderDeviceID, devID)
	rrOff := httptest.NewRecorder()
	h.ServeHTTP(rrOff, officialReq)
	if rrOff.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("official host 70 MiB status = %d, want 413", rrOff.Code)
	}

	customOver := httptest.NewRequest(http.MethodPost, "https://r-1234abcd.myrelay.example.com/v1/e2ee/rpc", bytes.NewReader(nil))
	customOver.ContentLength = 205 << 20
	customOver.Header.Set(HeaderDeviceID, devID)
	rrCustom := httptest.NewRecorder()
	h.ServeHTTP(rrCustom, customOver)
	if rrCustom.Code != http.StatusRequestEntityTooLarge {
		t.Fatalf("custom host 205 MiB status = %d, want 413", rrCustom.Code)
	}

	if got := h.effectivePayloadLimitForRequest(officialReq); got != MaxRelayPayloadBytes {
		t.Fatalf("official effectivePayloadLimitForRequest = %d, want %d", got, MaxRelayPayloadBytes)
	}
	if got := h.effectivePayloadLimitForRequest(customOver); got != 200<<20 {
		t.Fatalf("custom effectivePayloadLimitForRequest = %d, want %d", got, 200<<20)
	}
}
