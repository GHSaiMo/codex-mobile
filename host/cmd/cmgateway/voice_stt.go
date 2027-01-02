package main

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"mime/multipart"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	sttDefaultSampleRate    = 16000
	sttMinSampleRate        = 8000
	sttMaxSampleRate        = 48000
	sttSpeechRMSThreshold   = 0.0035
	sttMaxDictateBodyBytes  = 10 << 20 // 10 MiB
	sttMaxSettingsBodyBytes = 64 * 1024
	sttDictateTimeout       = 35 * time.Second
	sttTestTimeout          = 15 * time.Second
	maxVoiceSTTAPIKeys      = 32
)

var senseVoiceTagRe = regexp.MustCompile(`<\|[^|<>\r\n]{1,32}\|>`)

type voiceSTTPreset struct {
	ID           string `json:"id"`
	Label        string `json:"label"`
	BaseURL      string `json:"baseUrl"`
	DefaultModel string `json:"defaultModel"`
}

func defaultVoiceSTTPresets() []voiceSTTPreset {
	return []voiceSTTPreset{
		{ID: "local-sensevoice", Label: "Local SenseVoice", BaseURL: "http://127.0.0.1:8000/v1", DefaultModel: "FunAudioLLM/SenseVoiceSmall"},
		{ID: "whisper-cpp", Label: "whisper.cpp", BaseURL: "http://127.0.0.1:8080/v1", DefaultModel: "whisper-1"},
		{ID: "siliconflow-stt", Label: "SiliconFlow", BaseURL: "https://api.siliconflow.cn/v1", DefaultModel: "FunAudioLLM/SenseVoiceSmall"},
		{ID: "groq-stt", Label: "Groq", BaseURL: "https://api.groq.com/openai/v1", DefaultModel: "whisper-large-v3-turbo"},
		{ID: "openai-stt", Label: "OpenAI", BaseURL: "https://api.openai.com/v1", DefaultModel: "gpt-4o-mini-transcribe"},
	}
}

type voiceSTTStoredConfig struct {
	BaseURL             string            `json:"base_url,omitempty"`
	Model               string            `json:"model,omitempty"`
	Language            string            `json:"language,omitempty"`
	Prompt              string            `json:"prompt,omitempty"`
	TrailingPunctuation string            `json:"trailing_punctuation,omitempty"`
	APIKeys             map[string]string `json:"api_keys,omitempty"`
}

type voiceSTTSettingsResponse struct {
	Configured          bool             `json:"configured"`
	Ready               bool             `json:"ready"`
	BaseURL             string           `json:"baseUrl"`
	Model               string           `json:"model"`
	Language            string           `json:"language"`
	Prompt              string           `json:"prompt"`
	TrailingPunctuation string           `json:"trailingPunctuation"`
	HasAPIKey           bool             `json:"hasApiKey"`
	MaskedAPIKey        string           `json:"maskedApiKey"`
	DisplayName         string           `json:"displayName"`
	Presets             []voiceSTTPreset `json:"presets"`
	RealtimeSupported   bool             `json:"realtimeSupported"`
	TestOK              *bool            `json:"testOk,omitempty"`
	TestMessage         string           `json:"testMessage,omitempty"`
	TestLatencyMs       *int64           `json:"testLatencyMs,omitempty"`
}

type voiceSTTSettingsPatch struct {
	BaseURL             *string `json:"baseUrl,omitempty"`
	Model               *string `json:"model,omitempty"`
	Language            *string `json:"language,omitempty"`
	Prompt              *string `json:"prompt,omitempty"`
	TrailingPunctuation *string `json:"trailingPunctuation,omitempty"`
	APIKey              *string `json:"apiKey,omitempty"`
	ClearAPIKey         bool    `json:"clearApiKey,omitempty"`
	TestConnection      bool    `json:"testConnection,omitempty"`
}

type activeSTTConfig struct {
	BaseURL             string
	Model               string
	Language            string
	Prompt              string
	TrailingPunctuation string
	APIKey              string
	DisplayName         string
	Configured          bool
	Ready               bool
}

type voiceSTTManager struct {
	mu       sync.RWMutex
	dir      string
	filePath string
	cfg      voiceSTTStoredConfig
	opts     pushDispatcherOptions
	disp     *pushDispatcher
}

func (g *gateway) voiceMgr() *voiceSTTManager {
	g.voiceMu.Lock()
	defer g.voiceMu.Unlock()
	if g.voice != nil {
		return g.voice
	}
	opts := pushDispatcherOptions{
		GatewayPort: func() int {
			p, err := strconv.Atoi(strings.TrimSpace(port))
			if err != nil {
				return 47357
			}
			return p
		},
		LocalAdminPort: func() int {
			g.mu.Lock()
			defer g.mu.Unlock()
			return g.localPort
		},
	}
	m := newVoiceSTTManager(g.dir, opts)
	g.voice = m
	return m
}

func newVoiceSTTManager(dir string, opts pushDispatcherOptions) *voiceSTTManager {
	m := &voiceSTTManager{
		dir:  dir,
		opts: opts,
		cfg: voiceSTTStoredConfig{
			TrailingPunctuation: "keep",
			APIKeys:             make(map[string]string),
		},
	}
	if strings.TrimSpace(dir) != "" {
		m.filePath = filepath.Join(stateDir(dir), "voice_stt.json")
		m.load()
	}
	disp := newPushDispatcher(nil, opts)
	disp.client.Timeout = sttDictateTimeout
	disp.client.CheckRedirect = func(req *http.Request, via []*http.Request) error {
		return fmt.Errorf("blocked redirect: STT endpoints must not redirect")
	}
	m.disp = disp
	return m
}

func (m *voiceSTTManager) load() {
	if m.filePath == "" {
		return
	}
	data, err := os.ReadFile(m.filePath)
	if err != nil {
		return
	}
	var loaded voiceSTTStoredConfig
	if json.Unmarshal(data, &loaded) != nil {
		return
	}
	if loaded.APIKeys == nil {
		loaded.APIKeys = make(map[string]string)
	} else {
		trimSTTAPIKeys(loaded.APIKeys, normalizeSTTOriginSlot(loaded.BaseURL), maxVoiceSTTAPIKeys)
	}
	loaded.TrailingPunctuation = normalizeTrailingPunctuation(loaded.TrailingPunctuation)
	m.cfg = loaded
}

func trimSTTAPIKeys(keys map[string]string, keepSlot string, maxKeys int) {
	if maxKeys <= 0 || len(keys) <= maxKeys {
		return
	}
	for len(keys) > maxKeys {
		var victim string
		for k := range keys {
			if k == keepSlot {
				continue
			}
			if victim == "" || k < victim {
				victim = k
			}
		}
		if victim == "" {
			break
		}
		delete(keys, victim)
	}
}

func (m *voiceSTTManager) saveLocked() error {
	if m.filePath == "" {
		return nil
	}
	raw, err := json.MarshalIndent(m.cfg, "", "  ")
	if err != nil {
		return err
	}
	if err := prepareState(m.dir); err != nil {
		return err
	}
	return save(m.filePath, raw)
}

func normalizeTrailingPunctuation(raw string) string {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "strip", "remove", "off", "none":
		return "strip"
	default:
		return "keep"
	}
}

func normalizeSTTOriginSlot(rawURL string) string {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || u.Hostname() == "" {
		return ""
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return ""
	}
	host := strings.ToLower(strings.TrimSuffix(u.Hostname(), "."))
	p := u.Port()
	if p == "" {
		if scheme == "https" {
			p = "443"
		} else {
			p = "80"
		}
	}
	return scheme + "://" + net.JoinHostPort(host, p)
}

// isKeyOptionalSTTEndpoint permits keyless local/LAN/Tailscale STT servers (SenseVoice, whisper.cpp)
// while strictly blocking cloud IMDS (169.254.169.254, 100.100.100.200, fd00:ec2::254, metadata.google.internal).
func isKeyOptionalSTTEndpoint(rawURL string) bool {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || u.User != nil {
		return false
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return false
	}
	host := strings.ToLower(strings.TrimSuffix(strings.TrimSpace(u.Hostname()), "."))
	if host == "" || isBlockedMetadataHost(host) {
		return false
	}
	if host == "localhost" || strings.HasSuffix(host, ".localhost") {
		return true
	}
	ip, ok := parseWebhookIP(host)
	if !ok || isBlockedSSRFIP(ip) {
		return false
	}
	return isPrivateOrTailscaleIP(ip)
}

func validateSTTBaseURL(rawURL string, opts *pushDispatcherOptions) error {
	trimmed := strings.TrimSpace(rawURL)
	if trimmed == "" {
		return nil
	}
	if err := validateWebhookURL(trimmed, opts); err != nil {
		return err
	}
	if _, err := resolveDictationTranscriptionURL(trimmed); err != nil {
		return err
	}
	return nil
}

func resolveDictationTranscriptionURL(rawBaseURL string) (string, error) {
	trimmed := strings.TrimSpace(rawBaseURL)
	if trimmed == "" {
		return "", errors.New("empty dictation base URL")
	}
	u, err := url.Parse(trimmed)
	scheme := ""
	if u != nil {
		scheme = strings.ToLower(u.Scheme)
	}
	if err != nil || (scheme != "http" && scheme != "https") || u.Hostname() == "" || u.User != nil {
		return "", errors.New("invalid dictation base URL")
	}
	u.Scheme = scheme
	cleanPath := strings.TrimRight(u.Path, "/")
	lowerPath := strings.ToLower(cleanPath)
	switch {
	case strings.HasSuffix(lowerPath, "/audio/transcriptions"),
		strings.HasSuffix(lowerPath, "/inference"):
		u.Path = cleanPath
	case cleanPath == "":
		u.Path = "/v1/audio/transcriptions"
	default:
		u.Path = cleanPath + "/audio/transcriptions"
	}
	u.RawQuery = ""
	u.Fragment = ""
	return u.String(), nil
}

func resolveSTTDisplayName(baseURL, model string) string {
	label := ""
	cleanBase := strings.TrimRight(strings.TrimSpace(baseURL), "/")
	for _, p := range defaultVoiceSTTPresets() {
		if strings.EqualFold(strings.TrimRight(p.BaseURL, "/"), cleanBase) {
			label = p.Label
			break
		}
	}
	if label == "" && cleanBase != "" {
		if u, err := url.Parse(cleanBase); err == nil && u.Host != "" {
			label = u.Host
		}
	}
	m := strings.TrimSpace(model)
	switch {
	case label != "" && m != "":
		return label + " · " + m
	case m != "":
		return m
	case label != "":
		return label
	default:
		return "Custom STT"
	}
}

func maskSTTAPIKey(key string) string {
	key = strings.TrimSpace(key)
	if key == "" {
		return ""
	}
	return maskSecretSegment(key)
}

func (m *voiceSTTManager) activeConfig() activeSTTConfig {
	m.mu.RLock()
	cfg := m.cfg
	keysCopy := make(map[string]string, len(cfg.APIKeys))
	for k, v := range cfg.APIKeys {
		keysCopy[k] = v
	}
	m.mu.RUnlock()

	baseURL := strings.TrimSpace(cfg.BaseURL)
	model := strings.TrimSpace(cfg.Model)
	lang := strings.TrimSpace(cfg.Language)
	prompt := strings.TrimSpace(cfg.Prompt)
	trailing := normalizeTrailingPunctuation(cfg.TrailingPunctuation)

	envBase := strings.TrimSpace(os.Getenv("MODEX_STT_BASE_URL"))
	envModel := strings.TrimSpace(os.Getenv("MODEX_STT_MODEL"))
	envLang := strings.TrimSpace(os.Getenv("MODEX_STT_LANGUAGE"))
	envKey := strings.TrimSpace(os.Getenv("MODEX_STT_API_KEY"))

	if baseURL == "" && envBase != "" {
		baseURL = envBase
		if model == "" {
			model = envModel
		}
		if lang == "" {
			lang = envLang
		}
	}
	apiKey := ""
	if slot := normalizeSTTOriginSlot(baseURL); slot != "" {
		apiKey = strings.TrimSpace(keysCopy[slot])
	}
	if apiKey == "" && envKey != "" && (envBase == "" || normalizeSTTOriginSlot(envBase) == normalizeSTTOriginSlot(baseURL)) {
		apiKey = envKey
	}
	configured := baseURL != ""
	ready := configured && validateSTTBaseURL(baseURL, &m.opts) == nil && (apiKey != "" || isKeyOptionalSTTEndpoint(baseURL))
	return activeSTTConfig{
		BaseURL:             baseURL,
		Model:               model,
		Language:            lang,
		Prompt:              prompt,
		TrailingPunctuation: trailing,
		APIKey:              apiKey,
		DisplayName:         resolveSTTDisplayName(baseURL, model),
		Configured:          configured,
		Ready:               ready,
	}
}

func (m *voiceSTTManager) snapshotResponse() voiceSTTSettingsResponse {
	cfg := m.activeConfig()
	return voiceSTTSettingsResponse{
		Configured:          cfg.Configured,
		Ready:               cfg.Ready,
		BaseURL:             cfg.BaseURL,
		Model:               cfg.Model,
		Language:            cfg.Language,
		Prompt:              cfg.Prompt,
		TrailingPunctuation: cfg.TrailingPunctuation,
		HasAPIKey:           cfg.APIKey != "",
		MaskedAPIKey:        maskSTTAPIKey(cfg.APIKey),
		DisplayName:         cfg.DisplayName,
		Presets:             defaultVoiceSTTPresets(),
		RealtimeSupported:   true,
	}
}

var errVoiceSTTSave = errors.New("failed to save voice settings")

func (m *voiceSTTManager) Update(patch voiceSTTSettingsPatch) (voiceSTTSettingsResponse, error) {
	m.mu.Lock()
	next := m.cfg
	nextKeys := make(map[string]string, len(m.cfg.APIKeys))
	for k, v := range m.cfg.APIKeys {
		nextKeys[k] = v
	}
	next.APIKeys = nextKeys

	if patch.BaseURL != nil {
		u := strings.TrimSpace(*patch.BaseURL)
		if u != "" {
			if err := validateSTTBaseURL(u, &m.opts); err != nil {
				m.mu.Unlock()
				return voiceSTTSettingsResponse{}, err
			}
		}
		next.BaseURL = u
	}
	if patch.Model != nil {
		next.Model = truncateRunes(stripUnsafeControl(strings.TrimSpace(*patch.Model), false), 128)
	}
	if patch.Language != nil {
		next.Language = truncateRunes(stripUnsafeControl(strings.TrimSpace(*patch.Language), false), 32)
	}
	if patch.Prompt != nil {
		next.Prompt = truncateRunes(stripUnsafeControl(strings.TrimSpace(*patch.Prompt), false), 512)
	}
	if patch.TrailingPunctuation != nil {
		next.TrailingPunctuation = normalizeTrailingPunctuation(*patch.TrailingPunctuation)
	}

	slot := normalizeSTTOriginSlot(next.BaseURL)
	if patch.ClearAPIKey && slot != "" {
		delete(next.APIKeys, slot)
	} else if patch.APIKey != nil {
		key := strings.TrimSpace(*patch.APIKey)
		if key != "" && slot != "" {
			next.APIKeys[slot] = key
			trimSTTAPIKeys(next.APIKeys, slot, maxVoiceSTTAPIKeys)
		}
	}

	prev := m.cfg
	m.cfg = next
	if err := m.saveLocked(); err != nil {
		m.cfg = prev
		m.mu.Unlock()
		return voiceSTTSettingsResponse{}, fmt.Errorf("%w: %v", errVoiceSTTSave, err)
	}
	m.mu.Unlock()
	return m.snapshotResponse(), nil
}

// --- Audio Processing Helpers (PCM16 RMS Gate, WAV Encoding, SenseVoice Tag Strip) ---

func parsePCM16SampleRate(contentType string) int {
	for _, part := range strings.Split(contentType, ";") {
		kv := strings.SplitN(strings.TrimSpace(part), "=", 2)
		if len(kv) == 2 && strings.EqualFold(strings.TrimSpace(kv[0]), "rate") {
			if n, err := strconv.Atoi(strings.TrimSpace(kv[1])); err == nil && n >= sttMinSampleRate && n <= sttMaxSampleRate {
				return n
			}
		}
	}
	return sttDefaultSampleRate
}

func encodePCM16ToWAV(pcm []byte, sampleRate int) []byte {
	if sampleRate < sttMinSampleRate || sampleRate > sttMaxSampleRate {
		sampleRate = sttDefaultSampleRate
	}
	dataLen := len(pcm) &^ 1
	const (
		numChannels   = 1
		bitsPerSample = 16
	)
	byteRate := uint32(sampleRate * numChannels * (bitsPerSample / 8))
	blockAlign := uint16(numChannels * (bitsPerSample / 8))

	out := make([]byte, 44+dataLen)
	copy(out[0:4], "RIFF")
	binary.LittleEndian.PutUint32(out[4:8], uint32(36+dataLen))
	copy(out[8:12], "WAVE")
	copy(out[12:16], "fmt ")
	binary.LittleEndian.PutUint32(out[16:20], 16)
	binary.LittleEndian.PutUint16(out[20:22], 1)
	binary.LittleEndian.PutUint16(out[22:24], numChannels)
	binary.LittleEndian.PutUint32(out[24:28], uint32(sampleRate))
	binary.LittleEndian.PutUint32(out[28:32], byteRate)
	binary.LittleEndian.PutUint16(out[32:34], blockAlign)
	binary.LittleEndian.PutUint16(out[34:36], bitsPerSample)
	copy(out[36:40], "data")
	binary.LittleEndian.PutUint32(out[40:44], uint32(dataLen))
	copy(out[44:], pcm[:dataLen])
	return out
}

func extractWAVPCM16Data(wav []byte) ([]byte, bool) {
	if len(wav) < 44 || string(wav[0:4]) != "RIFF" || string(wav[8:12]) != "WAVE" {
		return nil, false
	}
	offset := 12
	var audioFormat, bitsPerSample uint16
	for offset+8 <= len(wav) {
		chunkID := string(wav[offset : offset+4])
		chunkSize := int(binary.LittleEndian.Uint32(wav[offset+4 : offset+8]))
		dataStart := offset + 8
		if chunkSize < 0 || dataStart+chunkSize > len(wav) {
			break
		}
		if chunkID == "fmt " && chunkSize >= 16 {
			audioFormat = binary.LittleEndian.Uint16(wav[dataStart : dataStart+2])
			bitsPerSample = binary.LittleEndian.Uint16(wav[dataStart+14 : dataStart+16])
		} else if chunkID == "data" {
			if audioFormat == 1 && bitsPerSample == 16 {
				return wav[dataStart : dataStart+chunkSize], true
			}
			return nil, false
		}
		offset = dataStart + chunkSize
		if chunkSize%2 == 1 {
			offset++
		}
	}
	return nil, false
}

func pcm16RMS(pcm []byte) float64 {
	n := len(pcm) / 2
	if n == 0 {
		return 0
	}
	var sumSq float64
	for i := 0; i < n; i++ {
		sample := int16(binary.LittleEndian.Uint16(pcm[i*2 : i*2+2]))
		norm := float64(sample) / 32768.0
		sumSq += norm * norm
	}
	return math.Sqrt(sumSq / float64(n))
}

func cleanSTTTranscript(raw string) string {
	cleaned := senseVoiceTagRe.ReplaceAllString(raw, "")
	cleaned = strings.ReplaceAll(cleaned, "\r\n", " ")
	cleaned = strings.ReplaceAll(cleaned, "\n", " ")
	cleaned = strings.ReplaceAll(cleaned, "\r", " ")
	return strings.TrimSpace(cleaned)
}

func parseSTTResponseText(body []byte) string {
	trimmed := bytes.TrimSpace(body)
	if len(trimmed) == 0 {
		return ""
	}
	var obj map[string]any
	if json.Unmarshal(trimmed, &obj) == nil && obj != nil {
		for _, k := range []string{"text", "transcript", "result"} {
			if s, ok := obj[k].(string); ok {
				return cleanSTTTranscript(s)
			}
		}
		if res, ok := obj["result"].(map[string]any); ok {
			if s, ok := res["text"].(string); ok {
				return cleanSTTTranscript(s)
			}
		}
		return ""
	}
	return cleanSTTTranscript(string(trimmed))
}

func extractSTTErrorDetail(body []byte, statusCode int) string {
	var parsed struct {
		Error any    `json:"error"`
		Msg   string `json:"message"`
		Det   string `json:"detail"`
	}
	if json.Unmarshal(body, &parsed) == nil {
		switch e := parsed.Error.(type) {
		case string:
			if strings.TrimSpace(e) != "" {
				return strings.TrimSpace(e)
			}
		case map[string]any:
			if msg, ok := e["message"].(string); ok && strings.TrimSpace(msg) != "" {
				return strings.TrimSpace(msg)
			}
		}
		if strings.TrimSpace(parsed.Msg) != "" {
			return strings.TrimSpace(parsed.Msg)
		}
		if strings.TrimSpace(parsed.Det) != "" {
			return strings.TrimSpace(parsed.Det)
		}
	}
	snippet := truncateRunes(strings.TrimSpace(string(body)), 200)
	if snippet != "" {
		return fmt.Sprintf("HTTP %d: %s", statusCode, snippet)
	}
	return fmt.Sprintf("HTTP %d", statusCode)
}

func sanitizeSTTError(err error, apiKey string) string {
	if err == nil {
		return ""
	}
	s := err.Error()
	if apiKey != "" {
		s = strings.ReplaceAll(s, apiKey, "[REDACTED]")
	}
	return sanitizePushText(s)
}

func (m *voiceSTTManager) transcribeWAV(ctx context.Context, cfg activeSTTConfig, wav []byte) (string, error) {
	if err := validateSTTBaseURL(cfg.BaseURL, &m.opts); err != nil {
		return "", err
	}
	endpoint, err := resolveDictationTranscriptionURL(cfg.BaseURL)
	if err != nil {
		return "", err
	}

	var body bytes.Buffer
	mw := multipart.NewWriter(&body)
	part, err := mw.CreateFormFile("file", "audio.wav")
	if err != nil {
		return "", err
	}
	if _, err := part.Write(wav); err != nil {
		return "", err
	}
	if cfg.Model != "" {
		_ = mw.WriteField("model", cfg.Model)
	}
	if cfg.Language != "" {
		_ = mw.WriteField("language", cfg.Language)
	}
	if cfg.Prompt != "" {
		_ = mw.WriteField("prompt", cfg.Prompt)
	}
	_ = mw.WriteField("response_format", "json")
	if err := mw.Close(); err != nil {
		return "", err
	}

	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(body.Bytes()))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", mw.FormDataContentType())
	req.Header.Set("Accept", "application/json, text/plain;q=0.9")
	req.Header.Set("User-Agent", "Modex-Gateway")
	if cfg.APIKey != "" {
		req.Header.Set("Authorization", "Bearer "+cfg.APIKey)
	}

	resp, err := m.disp.doWebhookHTTP(req)
	if err != nil {
		return "", errors.New(sanitizeSTTError(err, cfg.APIKey))
	}
	defer resp.Body.Close()

	respBytes, err := io.ReadAll(io.LimitReader(resp.Body, 512*1024))
	if err != nil {
		return "", errors.New(sanitizeSTTError(err, cfg.APIKey))
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		detail := sanitizeSTTError(errors.New(extractSTTErrorDetail(respBytes, resp.StatusCode)), cfg.APIKey)
		if strings.HasPrefix(detail, "HTTP ") {
			return "", fmt.Errorf("STT %s", detail)
		}
		return "", fmt.Errorf("STT HTTP %d: %s", resp.StatusCode, detail)
	}
	return parseSTTResponseText(respBytes), nil
}

func (m *voiceSTTManager) testConnection(ctx context.Context) (ok bool, msg string, latencyMs int64) {
	cfg := m.activeConfig()
	if !cfg.Configured {
		return false, "STT baseUrl is required", 0
	}
	if !cfg.Ready {
		return false, "API key is required for this remote STT endpoint", 0
	}
	silentPCM := make([]byte, (sttDefaultSampleRate*300/1000)*2) // 300ms silent 16kHz mono PCM16 (~9.6 KB)
	wav := encodePCM16ToWAV(silentPCM, sttDefaultSampleRate)
	tCtx, cancel := context.WithTimeout(ctx, sttTestTimeout)
	defer cancel()
	started := time.Now()
	text, err := m.transcribeWAV(tCtx, cfg, wav)
	lat := time.Since(started).Milliseconds()
	if err != nil {
		return false, err.Error(), lat
	}
	if text == "" {
		return true, "OK", lat
	}
	return true, text, lat
}

// --- HTTP Handlers: GET/PUT /v1/voice/settings & POST /v1/audio/dictate ---

func (g *gateway) handleVoiceSettings(w http.ResponseWriter, r *http.Request, deviceID string) {
	vm := g.voiceMgr()
	switch r.Method {
	case http.MethodGet:
		if _, ok := g.authorizeActiveGrant(w, r, deviceID, false); !ok {
			return
		}
		jsonOut(w, vm.snapshotResponse())
	case http.MethodPut, http.MethodPost:
		if _, ok := g.authorizeActiveGrant(w, r, deviceID, true); !ok {
			return
		}
		rc := http.NewResponseController(w)
		_ = rc.SetWriteDeadline(time.Now().Add(25 * time.Second))
		var patch voiceSTTSettingsPatch
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, sttMaxSettingsBodyBytes)).Decode(&patch); err != nil {
			writePushJSONError(w, http.StatusBadRequest, "invalid json")
			return
		}
		resp, err := vm.Update(patch)
		if err != nil {
			if errors.Is(err, errVoiceSTTSave) {
				writePushJSONError(w, http.StatusInternalServerError, "failed to save voice settings")
				return
			}
			writePushJSONError(w, http.StatusBadRequest, err.Error())
			return
		}
		if patch.TestConnection {
			ok, msg, lat := vm.testConnection(r.Context())
			resp.TestOK = &ok
			resp.TestMessage = msg
			resp.TestLatencyMs = &lat
		}
		jsonOut(w, resp)
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (g *gateway) handleAudioDictate(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if _, ok := g.authorizeActiveGrant(w, r, deviceID, false); !ok {
		return
	}
	rc := http.NewResponseController(w)
	_ = rc.SetReadDeadline(time.Now().Add(20 * time.Second))
	_ = rc.SetWriteDeadline(time.Now().Add(45 * time.Second))

	vm := g.voiceMgr()
	cfg := vm.activeConfig()
	if !cfg.Ready {
		writePushJSONError(w, http.StatusBadRequest, "custom STT is not configured or missing API key")
		return
	}

	if r.ContentLength > sttMaxDictateBodyBytes {
		writePushJSONError(w, http.StatusRequestEntityTooLarge, "audio payload exceeds 10 MiB limit")
		return
	}
	raw, err := io.ReadAll(io.LimitReader(r.Body, sttMaxDictateBodyBytes+1))
	if err != nil {
		writePushJSONError(w, http.StatusBadRequest, "failed to read audio body")
		return
	}
	if len(raw) > sttMaxDictateBodyBytes {
		writePushJSONError(w, http.StatusRequestEntityTooLarge, "audio payload exceeds 10 MiB limit")
		return
	}
	if len(raw) == 0 {
		jsonOut(w, map[string]any{"text": "", "latencyMs": 0, "silent": true})
		return
	}

	ct := strings.ToLower(strings.TrimSpace(r.Header.Get("Content-Type")))
	var wav []byte
	switch {
	case strings.HasPrefix(ct, "audio/wav"), strings.HasPrefix(ct, "audio/x-wav"), strings.HasPrefix(ct, "audio/wave"):
		if len(raw) < 44 || string(raw[0:4]) != "RIFF" || string(raw[8:12]) != "WAVE" {
			writePushJSONError(w, http.StatusBadRequest, "invalid WAV header")
			return
		}
		if pcm, ok := extractWAVPCM16Data(raw); ok && pcm16RMS(pcm) < sttSpeechRMSThreshold {
			jsonOut(w, map[string]any{"text": "", "latencyMs": 0, "silent": true})
			return
		}
		wav = raw
	case ct == "" || strings.HasPrefix(ct, "audio/pcm") || strings.HasPrefix(ct, "application/octet-stream"):
		if len(raw) < 2 {
			jsonOut(w, map[string]any{"text": "", "latencyMs": 0, "silent": true})
			return
		}
		if pcm16RMS(raw) < sttSpeechRMSThreshold {
			jsonOut(w, map[string]any{"text": "", "latencyMs": 0, "silent": true})
			return
		}
		rate := parsePCM16SampleRate(ct)
		wav = encodePCM16ToWAV(raw, rate)
	default:
		writePushJSONError(w, http.StatusBadRequest, "unsupported audio content type (expected audio/pcm or audio/wav)")
		return
	}

	started := time.Now()
	dCtx, cancel := context.WithTimeout(r.Context(), sttDictateTimeout)
	defer cancel()
	text, err := vm.transcribeWAV(dCtx, cfg, wav)
	if err != nil {
		writePushJSONError(w, http.StatusBadGateway, err.Error())
		return
	}
	jsonOut(w, map[string]any{
		"text":      text,
		"latencyMs": time.Since(started).Milliseconds(),
	})
}
