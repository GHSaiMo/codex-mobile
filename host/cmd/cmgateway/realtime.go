package main

import (
	"context"
	"encoding/json"
	"net/http"
	"regexp"
	"strings"
	"sync"
	"time"
)

const (
	realtimeMaxAudioBodyBytes   = 256 * 1024
	realtimeMaxTextBodyBytes    = 64 * 1024
	realtimeMaxControlBodyBytes = 16 * 1024
	realtimeDefaultUnattached   = 15 * time.Second
	realtimeDefaultIdleTimeout  = 45 * time.Second
	realtimeKeepaliveInterval   = 8 * time.Second
)

var validVoiceNameRe = regexp.MustCompile(`^[A-Za-z0-9_-]{1,64}$`)

type realtimeVoiceItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Accent      string `json:"accent,omitempty"`
	Description string `json:"description,omitempty"`
}

type realtimeVoicesResponse struct {
	Supported bool                `json:"supported"`
	Voice     string              `json:"voice"`
	Voices    []realtimeVoiceItem `json:"voices"`
}

type realtimeSession struct {
	id         string
	deviceID   string
	grant      access
	threadID   string
	modality   string
	conn       *muxedWSConn
	mgr        *realtimeManager
	gateway    *gateway
	events     chan wire
	done       chan struct{}
	closeOnce  sync.Once
	attachMu   sync.Mutex
	attached   bool
	unattachT  *time.Timer
	activityMu sync.Mutex
	lastActive time.Time
}

type realtimeManager struct {
	mu                sync.Mutex
	active            *realtimeSession
	unattachedTimeout time.Duration
	idleTimeout       time.Duration
	keepaliveInterval time.Duration
	// Optional test hook to inject a mock *rpc connection instead of dialing a real desktop socket.
	dialRPC func(a access, thread string) (*rpc, error)
}

func (g *gateway) realtimeMgr() *realtimeManager {
	g.realtimeMu.Lock()
	defer g.realtimeMu.Unlock()
	if g.realtime == nil {
		g.realtime = &realtimeManager{
			unattachedTimeout: realtimeDefaultUnattached,
			idleTimeout:       realtimeDefaultIdleTimeout,
			keepaliveInterval: realtimeKeepaliveInterval,
		}
	}
	return g.realtime
}

func (g *gateway) hasActiveRealtime() bool {
	g.realtimeMu.Lock()
	rm := g.realtime
	g.realtimeMu.Unlock()
	if rm == nil {
		return false
	}
	rm.mu.Lock()
	active := rm.active != nil
	rm.mu.Unlock()
	return active
}

func (g *gateway) stopRealtimeForThread(threadID, reason string) {
	if threadID == "" {
		return
	}
	g.realtimeMu.Lock()
	rm := g.realtime
	g.realtimeMu.Unlock()
	if rm == nil {
		return
	}
	rm.mu.Lock()
	var target *realtimeSession
	if rm.active != nil && rm.active.threadID == threadID {
		target = rm.active
	}
	rm.mu.Unlock()
	if target != nil {
		target.close(reason, true)
	}
}

func (g *gateway) stopRealtimeForDevice(deviceID, reason string) {
	if deviceID == "" {
		return
	}
	g.realtimeMu.Lock()
	rm := g.realtime
	g.realtimeMu.Unlock()
	if rm == nil {
		return
	}
	rm.mu.Lock()
	var target *realtimeSession
	if rm.active != nil && rm.active.deviceID == deviceID {
		target = rm.active
	}
	rm.mu.Unlock()
	if target != nil {
		target.close(reason, true)
	}
}

func (m *realtimeManager) unattachTTL() time.Duration {
	if m != nil && m.unattachedTimeout > 0 {
		return m.unattachedTimeout
	}
	return realtimeDefaultUnattached
}

func (m *realtimeManager) idleTTL() time.Duration {
	if m != nil && m.idleTimeout > 0 {
		return m.idleTimeout
	}
	return realtimeDefaultIdleTimeout
}

func (m *realtimeManager) pingInterval() time.Duration {
	if m != nil && m.keepaliveInterval > 0 {
		return m.keepaliveInterval
	}
	return realtimeKeepaliveInterval
}

func (m *realtimeManager) getSession(id, deviceID string) (*realtimeSession, int) {
	m.mu.Lock()
	s := m.active
	m.mu.Unlock()
	if s == nil || s.id != id {
		return nil, http.StatusNotFound
	}
	if s.deviceID != deviceID {
		return nil, http.StatusForbidden
	}
	return s, http.StatusOK
}

func (s *realtimeSession) touch() {
	s.activityMu.Lock()
	s.lastActive = time.Now()
	s.activityMu.Unlock()
}

func (s *realtimeSession) idleSince() time.Duration {
	s.activityMu.Lock()
	t := s.lastActive
	s.activityMu.Unlock()
	return time.Since(t)
}

func (s *realtimeSession) emit(evt wire) {
	if evt == nil {
		return
	}
	select {
	case <-s.done:
		return
	default:
	}
	select {
	case s.events <- evt:
	case <-s.done:
	default:
		// If consumer lags on non-control events, drop oldest audio/delta to avoid blocking WS reader.
	}
}

func (s *realtimeSession) close(reason string, sendStop bool) {
	s.closeOnce.Do(func() {
		s.attachMu.Lock()
		if s.unattachT != nil {
			s.unattachT.Stop()
		}
		s.attachMu.Unlock()

		if sendStop && s.conn != nil {
			stopCtx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			_ = s.conn.call(stopCtx, "thread/realtime/stop", wire{"threadId": s.threadID}, nil)
			cancel()
		}

		// Best-effort final closed event before signalling done; evict one stale frame if saturated.
		if reason != "" {
			closedEvt := wire{"kind": "closed", "reason": reason}
			select {
			case s.events <- closedEvt:
			default:
				select {
				case <-s.events:
				default:
				}
				select {
				case s.events <- closedEvt:
				default:
				}
			}
		}
		close(s.done)

		if s.conn != nil {
			s.conn.Close()
		}

		if s.mgr != nil {
			s.mgr.mu.Lock()
			if s.mgr.active == s {
				s.mgr.active = nil
			}
			s.mgr.mu.Unlock()
		}
	})
}

func (s *realtimeSession) runPump() {
	idleCheck := time.NewTicker(1 * time.Second)
	defer idleCheck.Stop()

	for {
		select {
		case <-s.done:
			return
		case <-s.conn.done:
			s.close("upstream_closed", false)
			return
		case <-idleCheck.C:
			if s.idleSince() >= s.mgr.idleTTL() {
				s.close("idle_timeout", true)
				return
			}
		case notice, ok := <-s.conn.notices:
			if !ok {
				s.close("upstream_closed", false)
				return
			}
			s.handleNotice(notice)
		}
	}
}

func (s *realtimeSession) handleNotice(notice wsRPCNotice) {
	if notice.method == "account/updated" {
		if s.gateway != nil {
			s.gateway.invalidate()
		}
		s.close("account_changed", true)
		return
	}

	var p struct {
		ThreadID          string `json:"threadId"`
		Version           string `json:"version"`
		RealtimeSessionID string `json:"realtimeSessionId"`
		Role              string `json:"role"`
		Delta             string `json:"delta"`
		Text              string `json:"text"`
		Message           string `json:"message"`
		Reason            string `json:"reason"`
		Audio             *struct {
			Data              string `json:"data"`
			SampleRate        uint32 `json:"sampleRate"`
			NumChannels       uint16 `json:"numChannels"`
			SamplesPerChannel uint32 `json:"samplesPerChannel,omitempty"`
			ItemID            string `json:"itemId,omitempty"`
		} `json:"audio"`
	}
	if len(notice.params) > 0 {
		_ = json.Unmarshal(notice.params, &p)
	}

	if notice.method == "thread/archived" || notice.method == "thread/deleted" {
		if p.ThreadID == s.threadID {
			if s.gateway != nil {
				s.gateway.forgetThread(s.threadID)
				s.gateway.invalidate()
			}
			s.close("thread_closed", true)
		}
		return
	}

	if p.ThreadID != "" && p.ThreadID != s.threadID {
		return
	}

	switch notice.method {
	case "thread/realtime/started":
		s.touch()
		evt := wire{"kind": "started"}
		if p.Version != "" {
			evt["version"] = p.Version
		}
		if p.RealtimeSessionID != "" {
			evt["realtimeSessionId"] = p.RealtimeSessionID
		}
		s.emit(evt)

	case "thread/realtime/outputAudio/delta":
		if p.Audio == nil || p.Audio.Data == "" {
			return
		}
		s.touch()
		audioMap := wire{
			"data":        p.Audio.Data,
			"sampleRate":  p.Audio.SampleRate,
			"numChannels": p.Audio.NumChannels,
		}
		if p.Audio.SamplesPerChannel > 0 {
			audioMap["samplesPerChannel"] = p.Audio.SamplesPerChannel
		}
		if p.Audio.ItemID != "" {
			audioMap["itemId"] = p.Audio.ItemID
		}
		s.emit(wire{"kind": "outputAudio", "audio": audioMap})

	case "thread/realtime/transcript/delta", "thread/realtime/item/transcript/delta":
		if p.Delta == "" {
			return
		}
		s.touch()
		evt := wire{"kind": "transcriptDelta", "delta": p.Delta}
		if p.Role != "" {
			evt["role"] = p.Role
		}
		s.emit(evt)

	case "thread/realtime/transcript/done":
		s.touch()
		evt := wire{"kind": "transcriptDone", "text": p.Text}
		if p.Role != "" {
			evt["role"] = p.Role
		}
		s.emit(evt)

	case "thread/realtime/error":
		s.touch()
		msg := sanitizePushText(p.Message)
		if msg == "" {
			msg = "realtime error"
		}
		s.emit(wire{"kind": "error", "message": msg})

	case "thread/realtime/closed":
		reason := sanitizePushText(p.Reason)
		if reason == "" {
			reason = "closed"
		}
		s.close(reason, false)
	}
}

func (g *gateway) connectRealtimeRPC(a access, thread string) (*rpc, error) {
	rm := g.realtimeMgr()
	if rm.dialRPC != nil {
		return rm.dialRPC(a, thread)
	}
	if thread != "" {
		return g.connected(a, thread)
	}
	// Read-only account-level RPC (e.g. GET /v1/realtime/voices): allow any authorized scope whose account matches.
	if a.Scope == "" || a.Account == "" {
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
		return nil, errDenied
	}
	c.watchingAccount = true
	return c, nil
}

func titleCaseVoiceID(id string) string {
	id = strings.TrimSpace(id)
	if id == "" {
		return ""
	}
	return strings.ToUpper(id[:1]) + id[1:]
}

func (g *gateway) handleRealtimeVoices(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodGet {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	a, err := g.resolveAccess(deviceID)
	if err != nil {
		if err == errDesktopUnavailable {
			jsonOut(w, realtimeVoicesResponse{Supported: false, Voice: "", Voices: []realtimeVoiceItem{}})
			return
		}
		fail(w, err)
		return
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return
	}
	c, err := g.connectRealtimeRPC(a, "")
	if err != nil {
		if err == errDesktopUnavailable {
			jsonOut(w, realtimeVoicesResponse{Supported: false, Voice: "", Voices: []realtimeVoiceItem{}})
			return
		}
		fail(w, err)
		return
	}
	defer c.ws.Close()

	// Primary: account/voiceSettings/read (strips previewUrl safely).
	var readResp struct {
		Selected string `json:"selected"`
		Voices   []struct {
			Voice       string `json:"voice"`
			Name        string `json:"name"`
			Accent      string `json:"accent"`
			Description string `json:"description"`
		} `json:"voices"`
	}
	if c.call("account/voiceSettings/read", map[string]any{}, &readResp) == nil && (len(readResp.Voices) > 0 || readResp.Selected != "") {
		items := make([]realtimeVoiceItem, 0, len(readResp.Voices))
		for _, v := range readResp.Voices {
			id := strings.TrimSpace(v.Voice)
			if id == "" {
				continue
			}
			name := strings.TrimSpace(v.Name)
			if name == "" {
				name = titleCaseVoiceID(id)
			}
			items = append(items, realtimeVoiceItem{
				ID:          id,
				Name:        name,
				Accent:      strings.TrimSpace(v.Accent),
				Description: strings.TrimSpace(v.Description),
			})
		}
		jsonOut(w, realtimeVoicesResponse{
			Supported: true,
			Voice:     strings.TrimSpace(readResp.Selected),
			Voices:    items,
		})
		return
	}

	// Fallback: thread/realtime/listVoices
	var listResp struct {
		Voices struct {
			DefaultV1 string   `json:"defaultV1"`
			DefaultV2 string   `json:"defaultV2"`
			V1        []string `json:"v1"`
			V2        []string `json:"v2"`
			V3        []string `json:"v3"`
		} `json:"voices"`
	}
	if c.call("thread/realtime/listVoices", map[string]any{}, &listResp) == nil {
		rawList := listResp.Voices.V2
		selected := strings.TrimSpace(listResp.Voices.DefaultV2)
		if len(rawList) == 0 {
			rawList = listResp.Voices.V3
		}
		if len(rawList) == 0 {
			rawList = listResp.Voices.V1
			if selected == "" {
				selected = strings.TrimSpace(listResp.Voices.DefaultV1)
			}
		}
		items := make([]realtimeVoiceItem, 0, len(rawList))
		for _, id := range rawList {
			id = strings.TrimSpace(id)
			if id == "" {
				continue
			}
			items = append(items, realtimeVoiceItem{ID: id, Name: titleCaseVoiceID(id)})
		}
		if len(items) > 0 {
			if selected == "" {
				selected = items[0].ID
			}
			jsonOut(w, realtimeVoicesResponse{
				Supported: true,
				Voice:     selected,
				Voices:    items,
			})
			return
		}
	}

	jsonOut(w, realtimeVoicesResponse{Supported: false, Voice: "", Voices: []realtimeVoiceItem{}})
}

func (g *gateway) handleRealtimeVoiceUpdate(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPut && r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	a, err := g.resolveAccess(deviceID)
	if err != nil {
		fail(w, err)
		return
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return
	}
	if a.Scope != "*" {
		fail(w, errDenied)
		return
	}
	var req struct {
		Voice string `json:"voice"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, realtimeMaxControlBodyBytes)).Decode(&req); err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid json")
		return
	}
	voice := strings.TrimSpace(req.Voice)
	if !validVoiceNameRe.MatchString(voice) {
		writePushJSONError(w, http.StatusBadRequest, "invalid voice id")
		return
	}
	c, err := g.connectRealtimeRPC(a, "")
	if err != nil {
		fail(w, err)
		return
	}
	defer c.ws.Close()
	if err := c.call("account/voiceSettings/write", wire{"voice": voice}, nil); err != nil {
		fail(w, err)
		return
	}
	if g.realtimeMgr().dialRPC == nil {
		if err := g.checkOwner(c, deviceID, a); err != nil {
			fail(w, err)
			return
		}
	}
	jsonOut(w, map[string]string{"status": "ok", "voice": voice})
}

func (g *gateway) handleRealtimeStart(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	a, err := g.resolveAccess(deviceID)
	if err != nil {
		fail(w, err)
		return
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != a.version() {
		fail(w, errChanged)
		return
	}
	var req struct {
		Thread         string `json:"thread"`
		OutputModality string `json:"outputModality"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, realtimeMaxControlBodyBytes)).Decode(&req); err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid json")
		return
	}
	threadID := strings.TrimSpace(req.Thread)
	if threadID == "" || len(threadID) > 256 || strings.ContainsAny(threadID, "\r\n\x00") {
		writePushJSONError(w, http.StatusBadRequest, "thread is required")
		return
	}
	if !a.permits(threadID) {
		fail(w, errDenied)
		return
	}
	modality := strings.ToLower(strings.TrimSpace(req.OutputModality))
	if modality == "" {
		modality = "audio"
	}
	if modality != "audio" && modality != "text" {
		writePushJSONError(w, http.StatusBadRequest, "invalid outputModality")
		return
	}

	rm := g.realtimeMgr()
	rm.mu.Lock()
	if rm.active != nil {
		rm.mu.Unlock()
		writePushJSONError(w, http.StatusConflict, "realtime_session_active")
		return
	}
	rm.mu.Unlock()

	c, err := g.connectRealtimeRPC(a, threadID)
	if err != nil {
		fail(w, err)
		return
	}
	if rm.dialRPC == nil {
		if err := g.checkThreadVisible(c, a, threadID); err != nil {
			c.ws.Close()
			fail(w, err)
			return
		}
		if err := g.checkOwner(c, deviceID, a); err != nil {
			c.ws.Close()
			fail(w, err)
			return
		}
	}

	conn := newMuxedWSConn(c, 128)
	sessID := "rt_" + random(16)
	sess := &realtimeSession{
		id:         sessID,
		deviceID:   deviceID,
		grant:      a,
		threadID:   threadID,
		modality:   modality,
		conn:       conn,
		mgr:        rm,
		gateway:    g,
		events:     make(chan wire, 128),
		done:       make(chan struct{}),
		lastActive: time.Now(),
	}

	rm.mu.Lock()
	if rm.active != nil {
		rm.mu.Unlock()
		conn.Close()
		writePushJSONError(w, http.StatusConflict, "realtime_session_active")
		return
	}
	rm.active = sess
	rm.mu.Unlock()

	startCtx, cancel := context.WithTimeout(r.Context(), 10*time.Second)
	defer cancel()
	startParams := wire{
		"threadId":       threadID,
		"outputModality": modality,
		"transport":      wire{"type": "websocket"},
	}
	if err := conn.call(startCtx, "thread/realtime/start", startParams, nil); err != nil {
		sess.close("", false)
		fail(w, err)
		return
	}

	sess.attachMu.Lock()
	sess.unattachT = time.AfterFunc(rm.unattachTTL(), func() {
		sess.attachMu.Lock()
		isAttached := sess.attached
		sess.attachMu.Unlock()
		if !isAttached {
			sess.close("unattached_timeout", true)
		}
	})
	sess.attachMu.Unlock()

	go sess.runPump()

	jsonOut(w, map[string]string{
		"sessionId":      sessID,
		"thread":         threadID,
		"outputModality": modality,
	})
}

func (g *gateway) handleRealtimeEvents(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodGet {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	sessionID := strings.TrimSpace(r.URL.Query().Get("session"))
	if sessionID == "" {
		writePushJSONError(w, http.StatusBadRequest, "session is required")
		return
	}
	rm := g.realtimeMgr()
	sess, status := rm.getSession(sessionID, deviceID)
	if sess == nil {
		w.WriteHeader(status)
		return
	}
	if version := r.Header.Get("X-Modex-Grant"); version != "" && version != sess.grant.version() {
		fail(w, errChanged)
		return
	}
	if g.accessFor(deviceID, sess.grant.Account) != sess.grant {
		fail(w, errDenied)
		return
	}

	sess.attachMu.Lock()
	if sess.attached {
		sess.attachMu.Unlock()
		writePushJSONError(w, http.StatusConflict, "session stream already attached")
		return
	}
	sess.attached = true
	if sess.unattachT != nil {
		sess.unattachT.Stop()
	}
	sess.attachMu.Unlock()

	// When the HTTP stream closes (client disconnect or write failure), tear down the realtime session.
	defer sess.close("client_disconnected", true)

	w.Header().Set("Content-Type", "application/x-ndjson")
	w.Header().Set("Cache-Control", "no-store")
	controller := http.NewResponseController(w)
	send := func(evt wire) bool {
		if g.accessFor(deviceID, sess.grant.Account) != sess.grant || !g.routeAllowsReq(r, deviceID) {
			return false
		}
		_ = controller.SetWriteDeadline(time.Now().Add(20 * time.Second))
		return json.NewEncoder(w).Encode(evt) == nil && controller.Flush() == nil
	}

	// Send initial keepalive/attach ping so headers flush immediately across proxies/E2EE SSE.
	if !send(wire{"kind": "ping"}) {
		return
	}

	ticker := time.NewTicker(rm.pingInterval())
	defer ticker.Stop()

	for {
		select {
		case <-r.Context().Done():
			return
		case <-sess.done:
			// Drain any queued final events (e.g. "closed") before exiting.
			for {
				select {
				case evt := <-sess.events:
					if !send(evt) {
						return
					}
				default:
					return
				}
			}
		case evt := <-sess.events:
			if !send(evt) {
				return
			}
			if evt["kind"] == "closed" {
				return
			}
		case <-ticker.C:
			if !send(wire{"kind": "ping"}) {
				return
			}
		}
	}
}

// isValidStdBase64 validates standard Base64 syntax (matching encoding/base64
// StdEncoding.DecodeString, ignoring \r/\n) without allocating a decoded buffer.
func isValidStdBase64(s string) bool {
	n := 0
	pad := 0
	for i := 0; i < len(s); i++ {
		c := s[i]
		if c == '\r' || c == '\n' {
			continue
		}
		if c == '=' {
			pad++
			if pad > 2 {
				return false
			}
			n++
			continue
		}
		if pad > 0 {
			return false
		}
		if !((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '+' || c == '/') {
			return false
		}
		n++
	}
	return n > 0 && n%4 == 0
}

func (g *gateway) handleRealtimeAudio(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	if r.ContentLength > realtimeMaxAudioBodyBytes {
		writePushJSONError(w, http.StatusRequestEntityTooLarge, "audio chunk too large")
		return
	}
	var req struct {
		SessionID         string `json:"sessionId"`
		Data              string `json:"data"`
		SampleRate        uint32 `json:"sampleRate"`
		NumChannels       uint16 `json:"numChannels"`
		SamplesPerChannel uint32 `json:"samplesPerChannel"`
		ItemID            string `json:"itemId"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, realtimeMaxAudioBodyBytes)).Decode(&req); err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid audio payload")
		return
	}
	sess, status := g.realtimeMgr().getSession(strings.TrimSpace(req.SessionID), deviceID)
	if sess == nil {
		w.WriteHeader(status)
		return
	}
	if g.accessFor(deviceID, sess.grant.Account) != sess.grant {
		fail(w, errDenied)
		return
	}
	dataStr := strings.TrimSpace(req.Data)
	if dataStr == "" {
		writePushJSONError(w, http.StatusBadRequest, "empty audio data")
		return
	}
	if !isValidStdBase64(dataStr) {
		writePushJSONError(w, http.StatusBadRequest, "invalid base64 audio data")
		return
	}
	rate := req.SampleRate
	if rate < 8000 || rate > 48000 {
		rate = 24000
	}
	channels := req.NumChannels
	if channels < 1 || channels > 2 {
		channels = 1
	}

	audioChunk := wire{
		"data":        dataStr,
		"sampleRate":  rate,
		"numChannels": channels,
	}
	if req.SamplesPerChannel > 0 {
		audioChunk["samplesPerChannel"] = req.SamplesPerChannel
	}
	if itemID := strings.TrimSpace(req.ItemID); itemID != "" {
		audioChunk["itemId"] = itemID
	}

	sess.touch()
	callCtx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	if err := sess.conn.call(callCtx, "thread/realtime/appendAudio", wire{
		"threadId": sess.threadID,
		"audio":    audioChunk,
	}, nil); err != nil {
		fail(w, err)
		return
	}
	jsonOut(w, map[string]string{"status": "ok"})
}

func (g *gateway) handleRealtimeText(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		SessionID string `json:"sessionId"`
		Text      string `json:"text"`
		Role      string `json:"role"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, realtimeMaxTextBodyBytes)).Decode(&req); err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid json")
		return
	}
	sess, status := g.realtimeMgr().getSession(strings.TrimSpace(req.SessionID), deviceID)
	if sess == nil {
		w.WriteHeader(status)
		return
	}
	if g.accessFor(deviceID, sess.grant.Account) != sess.grant {
		fail(w, errDenied)
		return
	}
	text := strings.TrimSpace(req.Text)
	if text == "" {
		writePushJSONError(w, http.StatusBadRequest, "text is required")
		return
	}
	role := strings.ToLower(strings.TrimSpace(req.Role))
	if role != "" && role != "user" {
		writePushJSONError(w, http.StatusBadRequest, "invalid role")
		return
	}
	params := wire{
		"threadId": sess.threadID,
		"text":     text,
	}
	if role == "user" {
		params["role"] = role
	}

	sess.touch()
	callCtx, cancel := context.WithTimeout(r.Context(), 8*time.Second)
	defer cancel()
	if err := sess.conn.call(callCtx, "thread/realtime/appendText", params, nil); err != nil {
		fail(w, err)
		return
	}
	jsonOut(w, map[string]string{"status": "ok"})
}

func (g *gateway) handleRealtimeStop(w http.ResponseWriter, r *http.Request, deviceID string) {
	if r.Method != http.MethodPost {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	var req struct {
		SessionID string `json:"sessionId"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, realtimeMaxControlBodyBytes)).Decode(&req); err != nil {
		writePushJSONError(w, http.StatusBadRequest, "invalid json")
		return
	}
	sessionID := strings.TrimSpace(req.SessionID)
	if sessionID == "" {
		writePushJSONError(w, http.StatusBadRequest, "sessionId is required")
		return
	}
	sess, status := g.realtimeMgr().getSession(sessionID, deviceID)
	if sess == nil {
		if status == http.StatusNotFound {
			// Idempotent stop when session already ended.
			jsonOut(w, map[string]string{"status": "ok"})
			return
		}
		w.WriteHeader(status)
		return
	}
	sess.close("stopped", true)
	jsonOut(w, map[string]string{"status": "ok"})
}
