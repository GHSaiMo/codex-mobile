package e2ee

import (
	"bytes"
	"compress/flate"
	"context"
	"crypto/cipher"
	"crypto/sha256"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"net/url"
	"path"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	// HeaderDeviceID identifies which paired device's AES-256-GCM key decrypts the envelope.
	HeaderDeviceID = "X-Modex-E2EE-Device"
	// HeaderAcceptEnc advertises inner framing/compression ("bin2,flate").
	HeaderAcceptEnc = "X-Modex-E2EE-Enc"
	// HeaderCaps advertises gateway E2EE capabilities.
	HeaderCaps = "X-Modex-E2EE-Caps"
	// HeaderCloudURL is injected inside encrypted inner responses so clients track active relay URLs.
	HeaderCloudURL = "X-Modex-Cloud-URL"
	// HeaderLANAddresses carries active RFC 1918 IPv4 LAN addresses inside authenticated responses
	// (encrypted inside E2EE RPC envelopes on relay) so paired clients follow DHCP/network changes.
	HeaderLANAddresses = "X-Modex-LAN-Addresses"
	// HeaderError carries a machine-readable E2EE error code on non-200 responses.
	HeaderError = "X-Modex-Error"

	SupportedCaps = "req-bin2,replay-v1,stream-sse1,bind-v1"

	// Inner binary v2 framing markers (never collide with JSON '{' = 0x7b).
	FrameTypeBinRaw   byte = 0x01 // [0x01][u32 BE metaLen][metaJSON][rawBody]
	FrameTypeBinFlate byte = 0x02 // [0x02][raw-deflate([u32 BE metaLen][metaJSON][rawBody])]

	// Encrypted SSE event payload compression flags.
	StreamFlagRaw   byte = 0x00
	StreamFlagFlate byte = 0x01

	compressMinBytes = 512
	flateLevel       = 4

	// MaxRelayPayloadBytes is the default/official max plaintext payload transported via E2EE relay RPC (64 MiB).
	MaxRelayPayloadBytes = 64 << 20
	// MaxCustomRelayPayloadBytes is the absolute safety ceiling for self-hosted custom relays (256 MiB)
	// to protect mobile RAM under whole-body AES-256-GCM encryption.
	MaxCustomRelayPayloadBytes = 256 << 20
	// RelayEnvelopeHeadroom reserves framing, metadata, and GCM tag overhead on top of MaxRelayPayloadBytes.
	RelayEnvelopeHeadroom = 64 << 10
	// MaxEncryptedRPCBytes caps default outer encrypted RPC request bodies (covers 64 MiB attachment uploads + framing overhead).
	MaxEncryptedRPCBytes = MaxRelayPayloadBytes + RelayEnvelopeHeadroom
	// MaxResponseBytes caps default buffered inner RPC responses (covers 64 MiB attachment/archive downloads).
	MaxResponseBytes = 64 << 20

	defaultRPCReadTimeout        = 180 * time.Second
	maxAutoRPCReadTimeout        = 720 * time.Second

	defaultPairRateLimitPerIP        = 12
	defaultPairRateLimitGlobal       = 60
	defaultDecryptFailLimitPerMin    = 20
	defaultDecryptFailLimitPerDevice = 40
	defaultDecryptFailLimitGlobal    = 120
	defaultDecryptWarnThreshold      = 3
	defaultDecryptWarnBodyCapBytes   = 1 << 20
	defaultMaxInFlightRPCBytes       = 128 << 20
	maxInitialRPCPreallocBytes       = 256 << 10
	maxIdleSSELineBufCap             = 64 << 10
	maxAEADCacheEntries              = 256
	maxRateLimiterEntries            = 4096
)

var flateWriterPool = sync.Pool{
	New: func() any {
		w, _ := flate.NewWriter(io.Discard, flateLevel)
		return w
	},
}

// DeflateRaw compresses src with RFC 1951 raw deflate (level 4) when beneficial.
func DeflateRaw(src []byte) ([]byte, bool) {
	if len(src) < compressMinBytes {
		return nil, false
	}
	buf := bytes.NewBuffer(make([]byte, 0, len(src)/3+32))
	fw := flateWriterPool.Get().(*flate.Writer)
	fw.Reset(buf)
	_, wErr := fw.Write(src)
	cErr := fw.Close()
	fw.Reset(io.Discard)
	flateWriterPool.Put(fw)
	if wErr != nil || cErr != nil {
		return nil, false
	}
	out := buf.Bytes()
	if len(out) >= len(src) {
		return nil, false
	}
	return out, true
}

// InflateRaw decompresses RFC 1951 raw deflate bytes with a strict size limit.
func InflateRaw(src []byte, maxBytes int) ([]byte, error) {
	fr := flate.NewReader(bytes.NewReader(src))
	defer fr.Close()
	out, err := io.ReadAll(io.LimitReader(fr, int64(maxBytes)+1))
	if err != nil {
		return nil, err
	}
	if len(out) > maxBytes {
		return nil, io.ErrShortBuffer
	}
	return out, nil
}

func headerContainsToken(raw, token string) bool {
	for _, part := range strings.Split(raw, ",") {
		if strings.EqualFold(strings.TrimSpace(part), token) {
			return true
		}
	}
	return false
}

// InnerHTTPRequest is the JSON v1 inner RPC request envelope.
type InnerHTTPRequest struct {
	Method  string            `json:"m"`
	Path    string            `json:"p"`
	Headers map[string]string `json:"h,omitempty"`
	BodyB64 string            `json:"b,omitempty"`
	TSMs    int64             `json:"ts,omitempty"`
	ReqID   string            `json:"id,omitempty"`
}

// InnerHTTPReqMeta is the Binary v2 metadata header (body bytes follow raw without base64).
type InnerHTTPReqMeta struct {
	Method  string            `json:"m"`
	Path    string            `json:"p"`
	Headers map[string]string `json:"h,omitempty"`
	TSMs    int64             `json:"ts,omitempty"`
	ReqID   string            `json:"id,omitempty"`
}

// InnerHTTPResponse is the JSON v1 inner RPC response envelope.
type InnerHTTPResponse struct {
	Status  int               `json:"s"`
	Headers map[string]string `json:"h,omitempty"`
	BodyB64 string            `json:"b,omitempty"`
}

// InnerHTTPMeta is the Binary v2 response metadata header.
type InnerHTTPMeta struct {
	Status  int               `json:"s"`
	Headers map[string]string `json:"h,omitempty"`
}

// StreamOpenRequest is the decrypted plaintext of POST /v1/e2ee/stream.
type StreamOpenRequest struct {
	Thread     string `json:"thread,omitempty"`
	Session    string `json:"session,omitempty"`
	Path       string `json:"path,omitempty"`
	Grant      string `json:"grant,omitempty"`
	ItemWindow int    `json:"itemWindow,omitempty"`
	SinceRev   string `json:"sinceRev,omitempty"`
	AnchorTurn string `json:"anchorTurn,omitempty"`
	AnchorItem string `json:"anchorItem,omitempty"`
	Auth       string `json:"auth"`
	TSMs       int64  `json:"ts"`
	ReqID      string `json:"id"`
}

// EncryptedPairEnvelope is the outer JSON envelope for POST /v1/e2ee/pair.
type EncryptedPairEnvelope struct {
	ClientPub  string `json:"client_pub"`
	Ciphertext string `json:"ciphertext"`
}

// EncodeBinaryHTTPRequest encodes an inner request in Binary v2 format.
func EncodeBinaryHTTPRequest(meta InnerHTTPReqMeta, body []byte, allowFlate bool) ([]byte, error) {
	metaJSON, err := json.Marshal(meta)
	if err != nil {
		return nil, err
	}
	rawLen := 4 + len(metaJSON) + len(body)
	payload := make([]byte, 1+rawLen)
	payload[0] = FrameTypeBinRaw
	binary.BigEndian.PutUint32(payload[1:5], uint32(len(metaJSON)))
	copy(payload[5:5+len(metaJSON)], metaJSON)
	copy(payload[5+len(metaJSON):], body)
	if allowFlate && rawLen >= compressMinBytes {
		if comp, ok := DeflateRaw(payload[1:]); ok {
			out := make([]byte, 1+len(comp))
			out[0] = FrameTypeBinFlate
			copy(out[1:], comp)
			return out, nil
		}
	}
	return payload, nil
}

// EncodeBinaryHTTPResponse encodes an inner response in Binary v2 format.
func EncodeBinaryHTTPResponse(status int, headers map[string]string, body []byte, allowFlate bool) ([]byte, error) {
	metaJSON, err := json.Marshal(InnerHTTPMeta{Status: status, Headers: headers})
	if err != nil {
		return nil, err
	}
	rawLen := 4 + len(metaJSON) + len(body)
	payload := make([]byte, 1+rawLen)
	payload[0] = FrameTypeBinRaw
	binary.BigEndian.PutUint32(payload[1:5], uint32(len(metaJSON)))
	copy(payload[5:5+len(metaJSON)], metaJSON)
	copy(payload[5+len(metaJSON):], body)
	if allowFlate && rawLen >= compressMinBytes && !shouldSkipCompression(headers, len(body)) {
		if comp, ok := DeflateRaw(payload[1:]); ok {
			out := make([]byte, 1+len(comp))
			out[0] = FrameTypeBinFlate
			copy(out[1:], comp)
			return out, nil
		}
	}
	return payload, nil
}

// DecodeBinaryHTTPResponse decodes either Binary v2 (0x01/0x02) or JSON v1 inner responses.
func DecodeBinaryHTTPResponse(plain []byte) (status int, headers map[string]string, body []byte, err error) {
	if len(plain) == 0 {
		return 0, nil, nil, io.ErrUnexpectedEOF
	}
	if plain[0] == FrameTypeBinRaw || plain[0] == FrameTypeBinFlate {
		var unpacked []byte
		if plain[0] == FrameTypeBinFlate {
			unpacked, err = InflateRaw(plain[1:], MaxResponseBytes+64*1024)
			if err != nil {
				return 0, nil, nil, err
			}
		} else {
			unpacked = plain[1:]
		}
		if len(unpacked) < 4 {
			return 0, nil, nil, io.ErrUnexpectedEOF
		}
		metaLen := binary.BigEndian.Uint32(unpacked[:4])
		if metaLen < 2 || uint64(4)+uint64(metaLen) > uint64(len(unpacked)) {
			return 0, nil, nil, io.ErrUnexpectedEOF
		}
		var meta InnerHTTPMeta
		if err := json.Unmarshal(unpacked[4:4+metaLen], &meta); err != nil {
			return 0, nil, nil, err
		}
		return meta.Status, meta.Headers, unpacked[4+metaLen:], nil
	}
	var resp InnerHTTPResponse
	if err := json.Unmarshal(plain, &resp); err != nil {
		return 0, nil, nil, err
	}
	if resp.BodyB64 != "" {
		body, err = base64.StdEncoding.DecodeString(resp.BodyB64)
		if err != nil {
			return 0, nil, nil, err
		}
	}
	return resp.Status, resp.Headers, body, nil
}

func decodeInnerHTTPRequest(plain []byte) (method, reqPath string, headers map[string]string, body []byte, tsMs int64, reqID string, errStatus int, errCode string) {
	return decodeInnerHTTPRequestWithLimit(plain, MaxEncryptedRPCBytes)
}

func decodeInnerHTTPRequestWithLimit(plain []byte, maxUnpackedBytes int) (method, reqPath string, headers map[string]string, body []byte, tsMs int64, reqID string, errStatus int, errCode string) {
	if maxUnpackedBytes <= 0 {
		maxUnpackedBytes = MaxEncryptedRPCBytes
	}
	if len(plain) == 0 {
		return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
	}
	first := plain[0]
	if first == FrameTypeBinRaw || first == FrameTypeBinFlate {
		var unpacked []byte
		if first == FrameTypeBinFlate {
			var err error
			unpacked, err = InflateRaw(plain[1:], maxUnpackedBytes)
			if err != nil {
				if err == io.ErrShortBuffer {
					return "", "", nil, nil, 0, "", http.StatusRequestEntityTooLarge, "payload_too_large"
				}
				return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
			}
		} else {
			unpacked = plain[1:]
		}
		if len(unpacked) < 4 {
			return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
		}
		metaLen := binary.BigEndian.Uint32(unpacked[:4])
		if metaLen < 2 || uint64(4)+uint64(metaLen) > uint64(len(unpacked)) {
			return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
		}
		var meta InnerHTTPReqMeta
		if err := json.Unmarshal(unpacked[4:4+metaLen], &meta); err != nil {
			return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
		}
		return meta.Method, meta.Path, meta.Headers, unpacked[4+metaLen:], meta.TSMs, strings.TrimSpace(meta.ReqID), 0, ""
	}
	var inner InnerHTTPRequest
	if err := json.Unmarshal(plain, &inner); err != nil {
		return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_request"
	}
	if inner.BodyB64 != "" {
		var err error
		body, err = base64.StdEncoding.DecodeString(inner.BodyB64)
		if err != nil {
			return "", "", nil, nil, 0, "", http.StatusBadRequest, "invalid_inner_body_b64"
		}
	}
	return inner.Method, inner.Path, inner.Headers, body, inner.TSMs, strings.TrimSpace(inner.ReqID), 0, ""
}

func shouldSkipCompression(headers map[string]string, bodyLen int) bool {
	if bodyLen < compressMinBytes {
		return true
	}
	for k, v := range headers {
		lk := strings.ToLower(strings.TrimSpace(k))
		lv := strings.ToLower(strings.TrimSpace(v))
		if lk == "content-encoding" && lv != "" && lv != "identity" {
			return true
		}
		if lk == "content-type" {
			if semi := strings.IndexByte(lv, ';'); semi >= 0 {
				lv = strings.TrimSpace(lv[:semi])
			}
			if strings.HasPrefix(lv, "image/") && lv != "image/svg+xml" && lv != "image/bmp" {
				return true
			}
			if strings.HasPrefix(lv, "video/") || strings.HasPrefix(lv, "audio/") || lv == "application/zip" || lv == "application/gzip" {
				return true
			}
		}
	}
	return false
}

func isCanonicalCleanPath(p string) bool {
	if !strings.HasPrefix(p, "/") || strings.ContainsAny(p, "\\\r\n\x00") || strings.Contains(p, "//") {
		return false
	}
	for _, seg := range strings.Split(p[1:], "/") {
		if seg == "." || seg == ".." {
			return false
		}
	}
	return true
}

func validateInnerPath(rawPath string) (*url.URL, bool) {
	if !strings.HasPrefix(rawPath, "/") || strings.HasPrefix(rawPath, "//") || strings.ContainsAny(rawPath, "\r\n\x00") {
		return nil, false
	}
	pathOnly := rawPath
	if idx := strings.IndexAny(pathOnly, "?#"); idx >= 0 {
		pathOnly = pathOnly[:idx]
	}
	if strings.ContainsRune(pathOnly, '\\') {
		return nil, false
	}
	parsed, err := url.Parse(rawPath)
	if err != nil || parsed.Scheme != "" || parsed.Host != "" || parsed.User != nil || parsed.Opaque != "" {
		return nil, false
	}
	if !isCanonicalCleanPath(parsed.Path) {
		return nil, false
	}
	cleaned := strings.ToLower(path.Clean(parsed.Path))
	// Forbid recursive E2EE re-entry and plaintext pairing/upgrade or streaming endpoints inside RPC.
	if cleaned == "/v1/e2ee" || strings.HasPrefix(cleaned, "/v1/e2ee/") || cleaned == "/v1/pair" || cleaned == "/v1/events" || cleaned == "/v1/realtime/events" {
		return nil, false
	}
	return parsed, true
}

func isRestrictedInnerHeader(name string) bool {
	switch strings.ToLower(strings.TrimSpace(name)) {
	case "origin", "accept-encoding", "cf-connecting-ip", "cf-ipcountry", "cf-ray",
		"x-forwarded-for", "x-forwarded-proto", "x-forwarded-host", "x-real-ip", "forwarded",
		"x-modex-relay", "x-modex-e2ee-device", "x-modex-e2ee-enc", "x-modex-cloud-url", "x-modex-lan-addresses":
		return true
	}
	return false
}

// RelayGuardMiddleware strictly enforces zero-knowledge E2EE on any request arriving
// through the untrusted relay transport. Plaintext API traffic returns HTTP 426.
func RelayGuardMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !IsRelayTransport(r.Context()) {
			next.ServeHTTP(w, r)
			return
		}
		switch r.URL.Path {
		case "/healthz":
			if r.Method == http.MethodGet || r.Method == http.MethodHead {
				next.ServeHTTP(w, r)
				return
			}
		case "/v1/e2ee/pair", "/v1/e2ee/rpc", "/v1/e2ee/stream":
			if r.Method == http.MethodPost {
				next.ServeHTTP(w, r)
				return
			}
		}
		writeE2EEError(w, http.StatusUpgradeRequired, "e2ee_required")
	})
}

type cachedAEADEntry struct {
	keyHash [sha256.Size]byte
	aead    cipher.AEAD
}

// Handler serves /healthz, /v1/e2ee/pair, /v1/e2ee/rpc, and /v1/e2ee/stream on the relay server.
type Handler struct {
	Identity       *Identity
	LookupKey      func(deviceID string) ([]byte, bool)
	LookupAEAD     func(deviceID string) (cipher.AEAD, bool)
	ValidateToken  func(rawBearerToken string) (deviceID string, ok bool)
	InnerHandler   http.Handler
	PairDispatcher func(rawPairBody []byte, clientPubB64 string, outerReq *http.Request) (respJSON []byte, deviceID string, status int, err error)
	CloudURL       func() string
	LANAddresses   func() string
	ReplayGuard    *ReplayGuard
	StrictReplay   bool

	MaxPayloadBytes  int                    // optional override for self-hosted relays; defaults to MaxRelayPayloadBytes (64 MiB), clamped <= 256 MiB
	MaxResponseBytes int                    // optional override; defaults to MaxResponseBytes (64 MiB), clamped <= 256 MiB
	IsOfficialHost   func(host string) bool // optional predicate; official relay hosts are always forced <= 64 MiB

	PairRateLimitPerIP        int
	PairRateLimitGlobal       int
	DecryptFailLimitPerMin    int
	DecryptFailLimitPerDevice int
	DecryptFailLimitGlobal    int
	MaxInFlightRPCBytes       int64

	replayOnce    sync.Once
	defaultReplay *ReplayGuard

	budgetOnce               sync.Once
	pairIPLimiter            *windowLimiter
	pairGlobalLimiter        *windowLimiter
	decryptFailLimiter       *windowLimiter
	decryptFailDevLimiter    *windowLimiter
	decryptFailGlobalLimiter *windowLimiter

	aeadCacheMu sync.RWMutex
	aeadCache   map[string]cachedAEADEntry

	inFlightRPCBytes atomic.Int64
}

func (h *Handler) effectivePayloadLimitForRequest(r *http.Request) int {
	limit := h.MaxPayloadBytes
	if limit <= 0 {
		limit = MaxRelayPayloadBytes
	}
	if limit > MaxCustomRelayPayloadBytes {
		limit = MaxCustomRelayPayloadBytes
	}
	if r != nil && h.IsOfficialHost != nil && h.IsOfficialHost(r.Host) && limit > MaxRelayPayloadBytes {
		return MaxRelayPayloadBytes
	}
	return limit
}

func (h *Handler) effectiveResponseLimitForRequest(r *http.Request) int {
	limit := h.MaxResponseBytes
	if limit <= 0 {
		limit = MaxResponseBytes
	}
	if limit > MaxCustomRelayPayloadBytes {
		limit = MaxCustomRelayPayloadBytes
	}
	if r != nil && h.IsOfficialHost != nil && h.IsOfficialHost(r.Host) && limit > MaxResponseBytes {
		return MaxResponseBytes
	}
	return limit
}

func rpcReadTimeoutForLimit(maxPayloadBytes int) time.Duration {
	if maxPayloadBytes <= MaxRelayPayloadBytes {
		return defaultRPCReadTimeout
	}
	scaled := time.Duration(int64(defaultRPCReadTimeout) * int64(maxPayloadBytes) / int64(MaxRelayPayloadBytes))
	if scaled < defaultRPCReadTimeout {
		return defaultRPCReadTimeout
	}
	if scaled > maxAutoRPCReadTimeout {
		return maxAutoRPCReadTimeout
	}
	return scaled
}

func (h *Handler) replayGuard() *ReplayGuard {
	if h.ReplayGuard != nil {
		return h.ReplayGuard
	}
	h.replayOnce.Do(func() { h.defaultReplay = NewReplayGuard() })
	return h.defaultReplay
}

func (h *Handler) initLimiters() {
	h.budgetOnce.Do(func() {
		h.pairIPLimiter = newWindowLimiter(time.Minute, maxRateLimiterEntries)
		h.pairGlobalLimiter = newWindowLimiter(time.Minute, 16)
		h.decryptFailLimiter = newWindowLimiter(time.Minute, maxRateLimiterEntries)
		h.decryptFailDevLimiter = newWindowLimiter(time.Minute, maxRateLimiterEntries)
		h.decryptFailGlobalLimiter = newWindowLimiter(time.Minute, 16)
	})
}

func (h *Handler) lookupAEAD(deviceID string) (cipher.AEAD, bool) {
	if h.LookupAEAD != nil {
		gcm, ok := h.LookupAEAD(deviceID)
		if !ok || gcm == nil {
			return nil, false
		}
		return gcm, true
	}
	if h.LookupKey == nil {
		return nil, false
	}
	key, ok := h.LookupKey(deviceID)
	if !ok || len(key) != KeySize {
		h.aeadCacheMu.RLock()
		_, cached := h.aeadCache[deviceID]
		h.aeadCacheMu.RUnlock()
		if cached {
			h.aeadCacheMu.Lock()
			delete(h.aeadCache, deviceID)
			h.aeadCacheMu.Unlock()
		}
		return nil, false
	}
	keyHash := sha256.Sum256(key)
	h.aeadCacheMu.RLock()
	if ent, exists := h.aeadCache[deviceID]; exists && ent.keyHash == keyHash && ent.aead != nil {
		h.aeadCacheMu.RUnlock()
		return ent.aead, true
	}
	h.aeadCacheMu.RUnlock()

	gcm, err := NewAEAD(key)
	if err != nil {
		return nil, false
	}
	h.aeadCacheMu.Lock()
	if h.aeadCache == nil {
		h.aeadCache = make(map[string]cachedAEADEntry, 16)
	}
	if _, exists := h.aeadCache[deviceID]; !exists && len(h.aeadCache) >= maxAEADCacheEntries {
		clear(h.aeadCache)
	}
	h.aeadCache[deviceID] = cachedAEADEntry{keyHash: keyHash, aead: gcm}
	h.aeadCacheMu.Unlock()
	return gcm, true
}

// ServeHTTP routes relay endpoints under RelayGuardMiddleware protection.
func (h *Handler) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	switch r.URL.Path {
	case "/healthz":
		h.HandleHealthz(w, r)
	case "/v1/e2ee/pair":
		h.HandleEncryptedPair(w, r)
	case "/v1/e2ee/rpc":
		h.HandleRPC(w, r)
	case "/v1/e2ee/stream":
		h.HandleStream(w, r)
	default:
		writeE2EEError(w, http.StatusUpgradeRequired, "e2ee_required")
	}
}

// HandleHealthz returns non-secret gateway identity & E2EE capabilities for RelayPoolResolver probing.
func (h *Handler) HandleHealthz(w http.ResponseWriter, r *http.Request) {
	if r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeE2EEError(w, http.StatusMethodNotAllowed, "method_not_allowed")
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set(HeaderCaps, SupportedCaps)
	if r.Method == http.MethodHead {
		w.WriteHeader(http.StatusOK)
		return
	}
	resp := map[string]any{
		"status": "ok",
		"e2ee":   h.Identity != nil,
		"enc":    []string{"bin2", "flate", "stream-sse1", "bind1"},
	}
	if h.Identity != nil {
		resp["e2ee_pub"] = h.Identity.PublicKeyB64()
		resp["gateway_id"] = h.Identity.GatewayID()
	}
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(resp)
}

// HandleEncryptedPair processes POST /v1/e2ee/pair using ephemeral P-256 ECDH with the gateway's QR pubkey.
func (h *Handler) HandleEncryptedPair(w http.ResponseWriter, r *http.Request) {
	if IsE2EEDecrypted(r.Context()) {
		writeE2EEError(w, http.StatusBadRequest, "nested_e2ee_forbidden")
		return
	}
	if r.Method != http.MethodPost {
		writeE2EEError(w, http.StatusMethodNotAllowed, "method_not_allowed")
		return
	}
	if h.Identity == nil || h.PairDispatcher == nil {
		writeE2EEError(w, http.StatusServiceUnavailable, "e2ee_not_configured")
		return
	}
	if !h.allowPairRequest(r) {
		w.Header().Set("Retry-After", "60")
		writeE2EEError(w, http.StatusTooManyRequests, "pair_rate_limited")
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(10 * time.Second))
	defer func() { _ = rc.SetReadDeadline(time.Time{}) }()

	var env EncryptedPairEnvelope
	if err := json.NewDecoder(io.LimitReader(r.Body, 16<<10)).Decode(&env); err != nil {
		writeE2EEError(w, http.StatusBadRequest, "invalid_pair_envelope")
		return
	}
	_ = rc.SetReadDeadline(time.Time{})
	clientPub := strings.TrimSpace(env.ClientPub)
	if clientPub == "" || strings.TrimSpace(env.Ciphertext) == "" {
		writeE2EEError(w, http.StatusBadRequest, "missing_pair_fields")
		return
	}
	shared, err := h.Identity.ECDH(clientPub)
	if err != nil {
		writeE2EEError(w, http.StatusBadRequest, "invalid_client_pubkey")
		return
	}
	pairKey := DerivePairKey(shared, clientPub, h.Identity.PublicKeyB64())
	encFrame, err := DecodeBase64Flexible(env.Ciphertext)
	if err != nil {
		writeE2EEError(w, http.StatusBadRequest, "invalid_ciphertext_encoding")
		return
	}
	plainReq, err := Decrypt(pairKey, encFrame, PairFrameAAD(clientPub, "c2s"))
	if err != nil {
		writeE2EEError(w, http.StatusUnauthorized, "pair_decrypt_failed")
		return
	}

	respPlain, _, status, err := h.PairDispatcher(plainReq, clientPub, r)
	if err != nil {
		writeE2EEError(w, http.StatusInternalServerError, "pair_dispatch_failed")
		return
	}
	if status == 0 {
		status = http.StatusOK
	}
	if len(respPlain) == 0 {
		respPlain = []byte("{}")
	}
	wrappedResp, err := json.Marshal(map[string]any{
		"status": status,
		"body":   json.RawMessage(respPlain),
	})
	if err != nil {
		writeE2EEError(w, http.StatusInternalServerError, "pair_encode_failed")
		return
	}
	respEnc, err := Encrypt(pairKey, wrappedResp, PairFrameAAD(clientPub, "s2c"))
	if err != nil {
		writeE2EEError(w, http.StatusInternalServerError, "pair_encrypt_failed")
		return
	}

	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set(HeaderCaps, SupportedCaps)
	w.WriteHeader(http.StatusOK)
	_ = json.NewEncoder(w).Encode(map[string]string{
		"ciphertext": base64.StdEncoding.EncodeToString(respEnc),
	})
}

// HandleRPC decrypts an encrypted HTTP request envelope, dispatches it through InnerHandler,
// and returns the encrypted response (Binary v2 + optional raw-deflate or JSON v1).
func (h *Handler) HandleRPC(w http.ResponseWriter, r *http.Request) {
	if IsE2EEDecrypted(r.Context()) {
		writeE2EEError(w, http.StatusBadRequest, "nested_e2ee_forbidden")
		return
	}
	if r.Method != http.MethodPost {
		writeE2EEError(w, http.StatusMethodNotAllowed, "method_not_allowed")
		return
	}
	deviceID := strings.TrimSpace(r.Header.Get(HeaderDeviceID))
	if deviceID == "" {
		writeE2EEError(w, http.StatusUnauthorized, "missing_e2ee_device")
		return
	}
	aead, ok := h.lookupAEAD(deviceID)
	if !ok {
		writeE2EEError(w, http.StatusUnauthorized, "unknown_e2ee_device")
		return
	}
	if allowed, retrySec := h.allowDecryptAttempt(r, deviceID); !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(retrySec))
		writeE2EEError(w, http.StatusTooManyRequests, "e2ee_decrypt_rate_limited")
		return
	}
	maxPayloadBytes := h.effectivePayloadLimitForRequest(r)
	maxEncBytes := maxPayloadBytes + RelayEnvelopeHeadroom
	maxBodyBytes := int64(maxEncBytes)
	if h.hasRecentDecryptFailures(deviceID) && maxBodyBytes > defaultDecryptWarnBodyCapBytes {
		maxBodyBytes = defaultDecryptWarnBodyCapBytes
	}
	if r.ContentLength > maxBodyBytes {
		writeE2EEError(w, http.StatusRequestEntityTooLarge, "payload_too_large")
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(rpcReadTimeoutForLimit(maxPayloadBytes)))
	encBody, reservedBytes, readStatus, readErrCode := h.readRPCBodyBudgeted(r.Body, r.ContentLength, maxBodyBytes)
	_ = rc.SetReadDeadline(time.Time{})
	if reservedBytes > 0 {
		defer h.releaseInFlightBytes(reservedBytes)
	}
	if readErrCode != "" {
		if readStatus == http.StatusTooManyRequests {
			w.Header().Set("Retry-After", "5")
		}
		writeE2EEError(w, readStatus, readErrCode)
		return
	}

	plainBytes, err := DecryptWithAEAD(aead, encBody, FrameAAD(deviceID, "c2s"))
	encBody = nil
	if err != nil {
		h.recordDecryptFailure(r, deviceID)
		writeE2EEError(w, http.StatusUnauthorized, "e2ee_decrypt_failed")
		return
	}

	innerMethod, innerPath, innerHeaders, innerBody, tsMs, reqID, errStatus, errCode := decodeInnerHTTPRequestWithLimit(plainBytes, maxEncBytes)
	if errCode != "" {
		writeE2EEError(w, errStatus, errCode)
		return
	}
	if _, ok := validateInnerPath(innerPath); !ok {
		writeE2EEError(w, http.StatusBadRequest, "invalid_inner_path")
		return
	}
	if !h.checkInnerAuthMatchesDevice(innerHeaders, deviceID) {
		writeE2EEError(w, http.StatusUnauthorized, "invalid_auth")
		return
	}
	acceptEnc := r.Header.Get(HeaderAcceptEnc)
	bindReq := headerContainsToken(acceptEnc, "bind1")
	if bindReq {
		if reqID == "" {
			writeE2EEError(w, http.StatusBadRequest, ErrReplayRequired)
			return
		}
		if strings.ContainsAny(reqID, ":\r\n\x00") {
			writeE2EEError(w, http.StatusBadRequest, ErrReplayInvalidID)
			return
		}
	}
	if !h.checkReplay(w, deviceID, reqID, tsMs) {
		return
	}
	if innerMethod == "" {
		innerMethod = http.MethodGet
	}

	upperMethod := strings.ToUpper(innerMethod)
	baseCtx := r.Context()
	if upperMethod != http.MethodGet && upperMethod != http.MethodHead {
		baseCtx = context.WithoutCancel(baseCtx)
	}
	innerCtx := WithE2EEDecrypted(baseCtx, deviceID)
	innerReq, err := http.NewRequestWithContext(innerCtx, upperMethod, "https://localhost"+innerPath, bytes.NewReader(innerBody))
	if err != nil {
		writeE2EEError(w, http.StatusBadRequest, "build_inner_request_failed")
		return
	}
	innerReq.Host = r.Host
	innerReq.RemoteAddr = r.RemoteAddr
	for k, v := range innerHeaders {
		if isRestrictedInnerHeader(k) {
			continue
		}
		innerReq.Header.Set(k, v)
	}

	rec := &bufferedResponseWriter{
		header:     make(http.Header),
		statusCode: http.StatusOK,
		maxBytes:   h.effectiveResponseLimitForRequest(r),
	}
	h.InnerHandler.ServeHTTP(rec, innerReq)

	var respStatus int
	var respHeaders map[string]string
	var respBody []byte
	if rec.overflowed {
		respStatus = http.StatusRequestEntityTooLarge
		respHeaders = map[string]string{"Content-Type": "application/json; charset=utf-8"}
		respBody = []byte(`{"error":"relay_response_too_large"}`)
	} else {
		respStatus = rec.statusCode
		respHeaders = make(map[string]string, len(rec.header)+1)
		for k, vals := range rec.header {
			if len(vals) > 0 {
				respHeaders[k] = strings.Join(vals, ", ")
			}
		}
		respBody = rec.body.Bytes()
	}
	if h.CloudURL != nil {
		if cloudURL := strings.TrimSpace(h.CloudURL()); cloudURL != "" {
			respHeaders[HeaderCloudURL] = cloudURL
		}
	}
	if h.LANAddresses != nil {
		if lanAddrs := strings.TrimSpace(h.LANAddresses()); lanAddrs != "" {
			respHeaders[HeaderLANAddresses] = lanAddrs
		}
	}

	var respPlain []byte
	if headerContainsToken(acceptEnc, "bin2") {
		respPlain, err = EncodeBinaryHTTPResponse(respStatus, respHeaders, respBody, headerContainsToken(acceptEnc, "flate"))
	} else {
		env := InnerHTTPResponse{Status: respStatus, Headers: respHeaders}
		if len(respBody) > 0 {
			env.BodyB64 = base64.StdEncoding.EncodeToString(respBody)
		}
		respPlain, err = json.Marshal(env)
	}
	if err != nil {
		writeE2EEError(w, http.StatusInternalServerError, "encode_inner_response_failed")
		return
	}
	respAAD := FrameAAD(deviceID, "s2c")
	if bindReq {
		respAAD = FrameBoundAAD(deviceID, "s2c", reqID)
	}
	respEnc, err := EncryptWithAEAD(aead, respPlain, respAAD)
	if err != nil {
		writeE2EEError(w, http.StatusInternalServerError, "encrypt_response_failed")
		return
	}

	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set(HeaderCaps, SupportedCaps)
	w.Header().Set("Content-Length", strconv.Itoa(len(respEnc)))
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(respEnc)
}

// HandleStream serves POST /v1/e2ee/stream, encrypting the newline-delimited JSON event stream
// from GET /v1/events?thread=<id> into sequenced AES-256-GCM Server-Sent Events (text/event-stream).
func (h *Handler) HandleStream(w http.ResponseWriter, r *http.Request) {
	if IsE2EEDecrypted(r.Context()) {
		writeE2EEError(w, http.StatusBadRequest, "nested_e2ee_forbidden")
		return
	}
	if r.Method != http.MethodPost {
		writeE2EEError(w, http.StatusMethodNotAllowed, "method_not_allowed")
		return
	}
	deviceID := strings.TrimSpace(r.Header.Get(HeaderDeviceID))
	if deviceID == "" {
		writeE2EEError(w, http.StatusUnauthorized, "missing_e2ee_device")
		return
	}
	aead, ok := h.lookupAEAD(deviceID)
	if !ok {
		writeE2EEError(w, http.StatusUnauthorized, "unknown_e2ee_device")
		return
	}
	if allowed, retrySec := h.allowDecryptAttempt(r, deviceID); !allowed {
		w.Header().Set("Retry-After", strconv.Itoa(retrySec))
		writeE2EEError(w, http.StatusTooManyRequests, "e2ee_decrypt_rate_limited")
		return
	}

	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(15 * time.Second))
	encBody, err := io.ReadAll(io.LimitReader(r.Body, 16<<10))
	_ = rc.SetReadDeadline(time.Time{})
	if err != nil {
		writeE2EEError(w, http.StatusBadRequest, "read_body_failed")
		return
	}
	plain, err := DecryptWithAEAD(aead, encBody, FrameAAD(deviceID, "stream-open"))
	if err != nil {
		h.recordDecryptFailure(r, deviceID)
		writeE2EEError(w, http.StatusUnauthorized, "e2ee_decrypt_failed")
		return
	}
	var openReq StreamOpenRequest
	if err := json.Unmarshal(plain, &openReq); err != nil {
		writeE2EEError(w, http.StatusBadRequest, "invalid_stream_request")
		return
	}
	reqPath := strings.TrimSpace(openReq.Path)
	threadID := strings.TrimSpace(openReq.Thread)
	sessionID := strings.TrimSpace(openReq.Session)
	var innerURL string
	switch {
	case sessionID != "":
		if reqPath != "" && reqPath != "/v1/realtime/events" {
			writeE2EEError(w, http.StatusBadRequest, "invalid_stream_request")
			return
		}
		q := url.Values{"session": {sessionID}}
		innerURL = "https://localhost/v1/realtime/events?" + q.Encode()
	case threadID != "":
		if reqPath != "" && reqPath != "/v1/events" {
			writeE2EEError(w, http.StatusBadRequest, "invalid_stream_request")
			return
		}
		q := url.Values{"thread": {threadID}}
		if openReq.ItemWindow > 0 {
			q.Set("itemWindow", strconv.Itoa(openReq.ItemWindow))
		}
		if sr := strings.TrimSpace(openReq.SinceRev); sr != "" {
			q.Set("sinceRev", sr)
		}
		if at := strings.TrimSpace(openReq.AnchorTurn); at != "" {
			q.Set("anchorTurn", at)
		}
		if ai := strings.TrimSpace(openReq.AnchorItem); ai != "" {
			q.Set("anchorItem", ai)
		}
		innerURL = "https://localhost/v1/events?" + q.Encode()
	default:
		writeE2EEError(w, http.StatusBadRequest, "invalid_stream_request")
		return
	}
	acceptEnc := r.Header.Get(HeaderAcceptEnc)
	bindStream := headerContainsToken(acceptEnc, "bind1")
	streamReqID := strings.TrimSpace(openReq.ReqID)
	if bindStream {
		if streamReqID == "" {
			writeE2EEError(w, http.StatusBadRequest, ErrReplayRequired)
			return
		}
		if strings.ContainsAny(streamReqID, ":\r\n\x00") {
			writeE2EEError(w, http.StatusBadRequest, ErrReplayInvalidID)
			return
		}
	}
	if !h.checkReplay(w, deviceID, streamReqID, openReq.TSMs) {
		return
	}
	authHdr := strings.TrimSpace(openReq.Auth)
	if !strings.HasPrefix(authHdr, "Bearer ") {
		writeE2EEError(w, http.StatusUnauthorized, "invalid_auth")
		return
	}
	if h.ValidateToken != nil {
		tokDev, valid := h.ValidateToken(strings.TrimSpace(authHdr[7:]))
		if !valid || tokDev != deviceID {
			writeE2EEError(w, http.StatusUnauthorized, "invalid_auth")
			return
		}
	}

	innerCtx := WithE2EEDecrypted(r.Context(), deviceID)
	innerReq, err := http.NewRequestWithContext(innerCtx, http.MethodGet, innerURL, nil)
	if err != nil {
		writeE2EEError(w, http.StatusBadRequest, "build_inner_request_failed")
		return
	}
	innerReq.RemoteAddr = r.RemoteAddr
	innerReq.Header.Set("Authorization", authHdr)
	if openReq.Grant != "" {
		innerReq.Header.Set("X-Modex-Grant", openReq.Grant)
	}

	allowFlate := headerContainsToken(acceptEnc, "flate")
	sw := &encryptedSSEWriter{
		w:          w,
		innerHdr:   make(http.Header),
		statusCode: http.StatusOK,
		aead:       aead,
		deviceID:   deviceID,
		allowFlate: allowFlate,
	}
	if bindStream {
		sw.bindReqID = streamReqID
	}
	h.InnerHandler.ServeHTTP(sw, innerReq)
	sw.finish()
}

func (h *Handler) checkInnerAuthMatchesDevice(headers map[string]string, deviceID string) bool {
	if h.ValidateToken == nil {
		return true
	}
	for k, v := range headers {
		if strings.EqualFold(strings.TrimSpace(k), "Authorization") {
			val := strings.TrimSpace(v)
			if len(val) > 7 && strings.EqualFold(val[:7], "Bearer ") {
				if tokDev, ok := h.ValidateToken(strings.TrimSpace(val[7:])); ok && tokDev != "" && tokDev != deviceID {
					return false
				}
			}
		}
	}
	return true
}

func (h *Handler) checkReplay(w http.ResponseWriter, deviceID, reqID string, tsMs int64) bool {
	if tsMs == 0 && reqID == "" && !h.StrictReplay {
		return true
	}
	if tsMs == 0 || reqID == "" {
		writeE2EEError(w, http.StatusBadRequest, ErrReplayRequired)
		return false
	}
	rCode, serverTS := h.replayGuard().Check(deviceID, reqID, tsMs)
	if rCode == "" {
		return true
	}
	switch rCode {
	case ErrReplayClockSkew:
		w.Header().Set("Content-Type", "application/json; charset=utf-8")
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set(HeaderError, ErrReplayClockSkew)
		w.Header().Set(HeaderCaps, SupportedCaps)
		w.WriteHeader(http.StatusUnauthorized)
		_ = json.NewEncoder(w).Encode(map[string]any{
			"error":        ErrReplayClockSkew,
			"server_ts_ms": serverTS,
		})
	case ErrReplayDetected:
		writeE2EEError(w, http.StatusConflict, ErrReplayDetected)
	default:
		writeE2EEError(w, http.StatusBadRequest, rCode)
	}
	return false
}

// encryptedSSEWriter intercepts NDJSON writes from gateway.events() and emits
// AES-256-GCM encrypted SSE frames (`data: <base64url(nonce||ct||tag)>\n\n`)
// with monotonic seq AAD binding.
type encryptedSSEWriter struct {
	w           http.ResponseWriter
	innerHdr    http.Header
	statusCode  int
	wroteHeader bool
	committed   bool
	failed      bool
	writeErr    error
	aead        cipher.AEAD
	deviceID    string
	bindReqID   string
	allowFlate  bool
	seq         uint64
	lineBuf     bytes.Buffer
}

func (s *encryptedSSEWriter) Header() http.Header         { return s.innerHdr }
func (s *encryptedSSEWriter) Unwrap() http.ResponseWriter { return s.w }

func (s *encryptedSSEWriter) WriteHeader(code int) {
	if !s.wroteHeader {
		s.statusCode = code
		s.wroteHeader = true
	}
}

func (s *encryptedSSEWriter) commitSSEHeaders() {
	if s.committed {
		return
	}
	s.committed = true
	s.w.Header().Set("Content-Type", "text/event-stream; charset=utf-8")
	s.w.Header().Set("Cache-Control", "no-store")
	s.w.Header().Set("X-Accel-Buffering", "no")
	s.w.Header().Set(HeaderCaps, SupportedCaps)
	s.w.WriteHeader(http.StatusOK)
}

func (s *encryptedSSEWriter) fail(err error) error {
	s.failed = true
	s.writeErr = err
	s.lineBuf = bytes.Buffer{}
	return err
}

func (s *encryptedSSEWriter) FlushError() error {
	if s.failed {
		return s.writeErr
	}
	if !s.committed {
		return nil
	}
	if err := http.NewResponseController(s.w).Flush(); err != nil && !errors.Is(err, http.ErrNotSupported) {
		return s.fail(err)
	}
	return nil
}

func (s *encryptedSSEWriter) emitEncryptedFrame(jsonLine []byte) error {
	if s.failed {
		return s.writeErr
	}
	s.commitSSEHeaders()
	var payload []byte
	if s.allowFlate && len(jsonLine) >= compressMinBytes {
		if comp, ok := DeflateRaw(jsonLine); ok {
			payload = make([]byte, 1+len(comp))
			payload[0] = StreamFlagFlate
			copy(payload[1:], comp)
		}
	}
	if payload == nil {
		payload = make([]byte, 1+len(jsonLine))
		payload[0] = StreamFlagRaw
		copy(payload[1:], jsonLine)
	}
	var aad []byte
	if s.bindReqID != "" {
		aad = FrameBoundSeqAAD(s.deviceID, "stream-s2c", s.bindReqID, s.seq)
	} else {
		aad = FrameSeqAAD(s.deviceID, "stream-s2c", s.seq)
	}
	enc, err := EncryptWithAEAD(s.aead, payload, aad)
	if err != nil {
		return s.fail(err)
	}
	b64 := base64.RawURLEncoding.EncodeToString(enc)
	if _, err := io.WriteString(s.w, "data: "+b64+"\n\n"); err != nil {
		return s.fail(err)
	}
	if err := s.FlushError(); err != nil {
		return err
	}
	s.seq++
	return nil
}

func (s *encryptedSSEWriter) Write(p []byte) (int, error) {
	if s.failed {
		return 0, s.writeErr
	}
	if !s.wroteHeader {
		s.WriteHeader(http.StatusOK)
	}
	if s.statusCode != http.StatusOK {
		// Suppress plaintext inner error body; finish() sends an encrypted _http_error frame.
		return len(p), nil
	}
	s.lineBuf.Write(p)
	for {
		data := s.lineBuf.Bytes()
		idx := bytes.IndexByte(data, '\n')
		if idx < 0 {
			break
		}
		line := bytes.TrimSpace(data[:idx])
		if len(line) > 0 {
			if err := s.emitEncryptedFrame(line); err != nil {
				return 0, err
			}
		}
		s.lineBuf.Next(idx + 1)
	}
	if s.lineBuf.Len() == 0 && s.lineBuf.Cap() > maxIdleSSELineBufCap {
		s.lineBuf = bytes.Buffer{}
	}
	return len(p), nil
}

func (s *encryptedSSEWriter) Flush() {
	_ = s.FlushError()
}

func (s *encryptedSSEWriter) finish() {
	if s.failed {
		return
	}
	if s.statusCode != http.StatusOK && !s.committed {
		errEvent, _ := json.Marshal(map[string]any{
			"kind":   "_http_error",
			"status": s.statusCode,
		})
		_ = s.emitEncryptedFrame(errEvent)
		return
	}
	if rem := bytes.TrimSpace(s.lineBuf.Bytes()); len(rem) > 0 {
		_ = s.emitEncryptedFrame(rem)
		s.lineBuf = bytes.Buffer{}
		return
	}
	if s.lineBuf.Cap() > maxIdleSSELineBufCap {
		s.lineBuf = bytes.Buffer{}
	}
	if !s.committed {
		s.commitSSEHeaders()
		_ = s.FlushError()
	}
}

type bufferedResponseWriter struct {
	header      http.Header
	body        bytes.Buffer
	statusCode  int
	wroteHeader bool
	maxBytes    int
	overflowed  bool
}

func (b *bufferedResponseWriter) Header() http.Header { return b.header }
func (b *bufferedResponseWriter) WriteHeader(code int) {
	if !b.wroteHeader {
		b.statusCode = code
		b.wroteHeader = true
	}
}
func (b *bufferedResponseWriter) Write(p []byte) (int, error) {
	if !b.wroteHeader {
		b.WriteHeader(http.StatusOK)
	}
	if b.overflowed {
		return 0, io.ErrShortWrite
	}
	if b.maxBytes > 0 && b.body.Len()+len(p) > b.maxBytes {
		b.overflowed = true
		b.body.Reset()
		return 0, io.ErrShortWrite
	}
	return b.body.Write(p)
}
func (b *bufferedResponseWriter) Flush() {}

func writeE2EEError(w http.ResponseWriter, status int, code string) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.Header().Set("Cache-Control", "no-store")
	if code != "" {
		w.Header().Set(HeaderError, code)
	}
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": code})
}

// --- Lightweight IP / global window rate limiters (IPv6 /64 normalized) ---

func normalizeIP(raw string) string {
	s := strings.TrimSpace(strings.Trim(raw, "[]"))
	if s == "" {
		return ""
	}
	if addr, err := netip.ParseAddr(s); err == nil {
		addr = addr.Unmap()
		if addr.Is6() {
			return netip.PrefixFrom(addr, 64).Masked().String()
		}
		return addr.String()
	}
	return s
}

func isValidCFRay(raw string) bool {
	s := strings.TrimSpace(raw)
	if len(s) != 20 || s[16] != '-' {
		return false
	}
	for i := 0; i < 16; i++ {
		c := s[i]
		if !((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')) {
			return false
		}
	}
	for i := 17; i < 20; i++ {
		c := s[i]
		if c < 'A' || c > 'Z' {
			return false
		}
	}
	return true
}

func extractClientIP(r *http.Request) string {
	if r == nil {
		return ""
	}
	if IsRelayTransport(r.Context()) {
		// Prefer the rightmost valid IP in X-Forwarded-For (appended by the relay proxy
		// from the TCP peer address) so client-supplied CF-Connecting-IP/CF-Ray headers on
		// direct VPS relay nodes cannot spoof arbitrary rate-limit buckets.
		if xff := strings.TrimSpace(r.Header.Get("X-Forwarded-For")); xff != "" {
			parts := strings.Split(xff, ",")
			for i := len(parts) - 1; i >= 0; i-- {
				cand := strings.Trim(strings.TrimSpace(parts[i]), "[]")
				if addr, err := netip.ParseAddr(cand); err == nil {
					return normalizeIP(addr.Unmap().String())
				}
			}
		}
		if len(r.Header.Values("CF-Connecting-IP")) == 1 && len(r.Header.Values("CF-Ray")) == 1 && isValidCFRay(r.Header.Get("CF-Ray")) {
			if cf := strings.TrimSpace(r.Header.Get("CF-Connecting-IP")); cf != "" {
				if addr, err := netip.ParseAddr(strings.Trim(cf, "[]")); err == nil {
					return normalizeIP(addr.String())
				}
			}
		}
	}
	peer := strings.TrimSpace(r.RemoteAddr)
	if h, _, err := net.SplitHostPort(peer); err == nil && h != "" {
		peer = h
	}
	return normalizeIP(peer)
}

type windowBucket struct {
	start    time.Time
	lastSeen time.Time
	count    int
}

type windowLimiter struct {
	mu         sync.Mutex
	window     time.Duration
	maxEntries int
	buckets    map[string]*windowBucket
}

func newWindowLimiter(window time.Duration, maxEntries int) *windowLimiter {
	return &windowLimiter{
		window:     window,
		maxEntries: maxEntries,
		buckets:    make(map[string]*windowBucket),
	}
}

func (l *windowLimiter) evictIfNeededLocked(now time.Time) {
	if len(l.buckets) < l.maxEntries {
		return
	}
	for k, b := range l.buckets {
		if now.Sub(b.start) > l.window {
			delete(l.buckets, k)
		}
	}
	if len(l.buckets) < l.maxEntries {
		return
	}
	type item struct {
		k  string
		ts time.Time
	}
	all := make([]item, 0, len(l.buckets))
	for k, b := range l.buckets {
		all = append(all, item{k: k, ts: b.lastSeen})
	}
	sort.Slice(all, func(i, j int) bool { return all[i].ts.Before(all[j].ts) })
	n := len(l.buckets) - l.maxEntries + 32
	if n > len(all) {
		n = len(all)
	}
	for i := 0; i < n; i++ {
		delete(l.buckets, all[i].k)
	}
}

func (l *windowLimiter) allow(key string, limit int) bool {
	if limit <= 0 {
		return true
	}
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	if b, ok := l.buckets[key]; ok {
		b.lastSeen = now
		if now.Sub(b.start) > l.window {
			b.start = now
			b.count = 1
			return true
		}
		b.count++
		return b.count <= limit
	}
	l.evictIfNeededLocked(now)
	l.buckets[key] = &windowBucket{start: now, lastSeen: now, count: 1}
	return true
}

func (l *windowLimiter) blockedRetryAfter(key string, limit int) (bool, int) {
	if limit <= 0 {
		return false, 0
	}
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	b, ok := l.buckets[key]
	if !ok {
		return false, 0
	}
	elapsed := now.Sub(b.start)
	if elapsed > l.window {
		delete(l.buckets, key)
		return false, 0
	}
	if b.count < limit {
		return false, 0
	}
	secs := int((l.window - elapsed + time.Second - 1) / time.Second)
	if secs < 1 {
		secs = 1
	}
	return true, secs
}

func (l *windowLimiter) currentCount(key string) int {
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	b, ok := l.buckets[key]
	if !ok {
		return 0
	}
	if now.Sub(b.start) > l.window {
		delete(l.buckets, key)
		return 0
	}
	return b.count
}

func (l *windowLimiter) recordFailure(key string) {
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	if b, ok := l.buckets[key]; ok {
		b.lastSeen = now
		if now.Sub(b.start) > l.window {
			b.start = now
			b.count = 1
			return
		}
		b.count++
		return
	}
	l.evictIfNeededLocked(now)
	l.buckets[key] = &windowBucket{start: now, lastSeen: now, count: 1}
}

func (h *Handler) allowPairRequest(r *http.Request) bool {
	h.initLimiters()
	ipLimit := h.PairRateLimitPerIP
	if ipLimit == 0 {
		ipLimit = defaultPairRateLimitPerIP
	}
	globalLimit := h.PairRateLimitGlobal
	if globalLimit == 0 {
		globalLimit = defaultPairRateLimitGlobal
	}
	ip := extractClientIP(r)
	if ip == "" {
		ip = "unknown"
	}
	if ipLimit > 0 && !h.pairIPLimiter.allow(ip, ipLimit) {
		return false
	}
	if globalLimit > 0 && !h.pairGlobalLimiter.allow("global", globalLimit) {
		return false
	}
	return true
}

func (h *Handler) effectiveDecryptLimits() (ipLimit, devLimit, globalLimit int) {
	if h.DecryptFailLimitPerMin < 0 {
		return -1, -1, -1
	}
	ipLimit = h.DecryptFailLimitPerMin
	if ipLimit == 0 {
		ipLimit = defaultDecryptFailLimitPerMin
	}
	devLimit = h.DecryptFailLimitPerDevice
	if devLimit == 0 {
		devLimit = defaultDecryptFailLimitPerDevice
		if ipLimit*2 > devLimit {
			devLimit = ipLimit * 2
		}
	}
	globalLimit = h.DecryptFailLimitGlobal
	if globalLimit == 0 {
		globalLimit = defaultDecryptFailLimitGlobal
		if ipLimit*6 > globalLimit {
			globalLimit = ipLimit * 6
		}
	}
	return ipLimit, devLimit, globalLimit
}

func (h *Handler) allowDecryptAttempt(r *http.Request, deviceID string) (bool, int) {
	h.initLimiters()
	ipLimit, devLimit, globalLimit := h.effectiveDecryptLimits()
	if ipLimit < 0 {
		return true, 0
	}
	maxRetry := 0
	if blocked, secs := h.decryptFailLimiter.blockedRetryAfter(extractClientIP(r)+"|"+deviceID, ipLimit); blocked && secs > maxRetry {
		maxRetry = secs
	}
	if devLimit > 0 {
		if blocked, secs := h.decryptFailDevLimiter.blockedRetryAfter(deviceID, devLimit); blocked && secs > maxRetry {
			maxRetry = secs
		}
	}
	if globalLimit > 0 {
		if blocked, secs := h.decryptFailGlobalLimiter.blockedRetryAfter("global", globalLimit); blocked && secs > maxRetry {
			maxRetry = secs
		}
	}
	if maxRetry > 0 {
		return false, maxRetry
	}
	return true, 0
}

func (h *Handler) hasRecentDecryptFailures(deviceID string) bool {
	h.initLimiters()
	if h.DecryptFailLimitPerMin < 0 || h.DecryptFailLimitPerDevice < 0 {
		return false
	}
	return h.decryptFailDevLimiter.currentCount(deviceID) >= defaultDecryptWarnThreshold
}

func (h *Handler) recordDecryptFailure(r *http.Request, deviceID string) {
	h.initLimiters()
	if h.DecryptFailLimitPerMin < 0 {
		return
	}
	h.decryptFailLimiter.recordFailure(extractClientIP(r) + "|" + deviceID)
	if h.DecryptFailLimitPerDevice >= 0 {
		h.decryptFailDevLimiter.recordFailure(deviceID)
	}
	if h.DecryptFailLimitGlobal >= 0 {
		h.decryptFailGlobalLimiter.recordFailure("global")
	}
}

func (h *Handler) maxInFlightBudget() int64 {
	if h.MaxInFlightRPCBytes < 0 {
		return 0
	}
	if h.MaxInFlightRPCBytes == 0 {
		budget := int64(defaultMaxInFlightRPCBytes)
		peak := h.MaxPayloadBytes
		if h.MaxResponseBytes > peak {
			peak = h.MaxResponseBytes
		}
		if peak > MaxRelayPayloadBytes {
			if peak > MaxCustomRelayPayloadBytes {
				peak = MaxCustomRelayPayloadBytes
			}
			scaled := int64(peak+RelayEnvelopeHeadroom) * 2
			if scaled > budget {
				budget = scaled
			}
		}
		return budget
	}
	return h.MaxInFlightRPCBytes
}

func (h *Handler) acquireInFlightBytes(n int64) bool {
	if n <= 0 {
		return true
	}
	limit := h.maxInFlightBudget()
	if limit <= 0 {
		return true
	}
	for {
		cur := h.inFlightRPCBytes.Load()
		if cur+n > limit {
			return false
		}
		if h.inFlightRPCBytes.CompareAndSwap(cur, cur+n) {
			return true
		}
	}
}

func (h *Handler) releaseInFlightBytes(n int64) {
	if n <= 0 || h.maxInFlightBudget() <= 0 {
		return
	}
	for {
		cur := h.inFlightRPCBytes.Load()
		next := cur - n
		if next < 0 {
			next = 0
		}
		if h.inFlightRPCBytes.CompareAndSwap(cur, next) {
			return
		}
	}
}

func (h *Handler) readRPCBodyBudgeted(body io.Reader, contentLength, maxBytes int64) ([]byte, int64, int, string) {
	if contentLength > maxBytes {
		return nil, 0, http.StatusRequestEntityTooLarge, "payload_too_large"
	}
	var reserved int64
	if contentLength > 0 {
		if !h.acquireInFlightBytes(contentLength) {
			return nil, 0, http.StatusTooManyRequests, "e2ee_busy"
		}
		reserved = contentLength
	}

	const chunkSize = 64 << 10
	// Pre-size directly for validated small/medium Content-Length up to maxInitialRPCPreallocBytes,
	// without trusting an arbitrary huge Content-Length to pre-allocate before bytes arrive.
	var initCap int
	switch {
	case contentLength == 0:
		initCap = 0
	case contentLength > 0:
		cl := contentLength
		if cl > maxBytes {
			cl = maxBytes
		}
		if cl > maxInitialRPCPreallocBytes {
			cl = maxInitialRPCPreallocBytes
		}
		initCap = int(cl)
	default:
		initCap = 4 << 10
	}
	var out []byte
	if initCap > 0 {
		out = make([]byte, 0, initCap)
	}
	var scratch [chunkSize]byte
	for {
		n, err := body.Read(scratch[:])
		if n > 0 {
			newLen := int64(len(out)) + int64(n)
			if newLen > maxBytes {
				h.releaseInFlightBytes(reserved)
				return nil, 0, http.StatusRequestEntityTooLarge, "payload_too_large"
			}
			if newLen > reserved {
				delta := newLen - reserved
				if !h.acquireInFlightBytes(delta) {
					h.releaseInFlightBytes(reserved)
					return nil, 0, http.StatusTooManyRequests, "e2ee_busy"
				}
				reserved += delta
			}
			// For genuine multi-megabyte bodies with known Content-Length, step capacity
			// up to 4x currently buffered size (capped at contentLength) so large uploads
			// avoid ~17 reallocations and overshoot while never pre-allocating blindly.
			if newLen > int64(cap(out)) && contentLength > newLen && contentLength <= maxBytes {
				target := int64(cap(out)) * 4
				if target < newLen {
					target = newLen
				}
				if target > contentLength {
					target = contentLength
				}
				grown := make([]byte, len(out), int(target))
				copy(grown, out)
				out = grown
			}
			out = append(out, scratch[:n]...)
		}
		if err == io.EOF {
			if excess := reserved - int64(len(out)); excess > 0 {
				h.releaseInFlightBytes(excess)
				reserved -= excess
			}
			return out, reserved, 0, ""
		}
		if err != nil {
			h.releaseInFlightBytes(reserved)
			return nil, 0, http.StatusBadRequest, "read_body_failed"
		}
	}
}
