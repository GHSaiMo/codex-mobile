package main

import (
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	pushCategoryApproval  = "modex_approval"
	pushCategoryQuestion  = "modex_question"
	pushCategoryCompleted = "modex_complete"
	pushCategoryError     = "modex_error"
	pushCategoryTest      = "push_test"

	defaultDesktopIdleSeconds          = 60
	minDesktopIdleSeconds              = 10
	maxDesktopIdleSeconds              = 3600
	defaultDesktopApprovalDelaySeconds = 30
	minDesktopApprovalDelaySeconds     = 0
	maxDesktopApprovalDelaySeconds     = 600
	presenceCacheTTL                   = 3 * time.Second

	pushDedupTTL          = 4 * time.Hour
	maxPushDedupEntries   = 4096
	maxPushDevices        = 32
	maxPushBodyBytes      = 64 * 1024
	pushUntitledThreadMsg = "未命名对话"
)

// pushMeta carries structured context for rich external push formatting.
type pushMeta struct {
	EventType       string   `json:"event_type,omitempty"` // "approval" | "question" | "completed" | "error" | "test"
	ThreadTitle     string   `json:"thread_title,omitempty"`
	ActionLabel     string   `json:"action_label,omitempty"`
	CommandOrTarget string   `json:"command_or_target,omitempty"`
	RiskLevel       string   `json:"risk_level,omitempty"` // "high" | "normal"
	RiskReasons     []string `json:"risk_reasons,omitempty"`
}

// pushPayload represents one notification event emitted by the gateway watcher or test endpoint.
type pushPayload struct {
	Title       string
	Subtitle    string
	Body        string
	Group       string
	Level       string // "active" | "timeSensitive" | "passive" | "critical"
	Sound       string
	Category    string
	ThreadID    string
	GatewayID   string
	GatewayName string
	URL         string
	Silent      bool
	Action      string // e.g. "dismiss_approval"
	Meta        *pushMeta
	Localize    func(lang string) (title, body string)
}

// pushSettings holds persisted gateway push notification rules (push_settings.json, mode 0600).
type pushSettings struct {
	Enabled                       bool   `json:"enabled"`
	NotifyCompleted               bool   `json:"notify_completed"`
	NotifyApproval                bool   `json:"notify_approval"`
	NotifyQuestion                bool   `json:"notify_question"`
	NotifyError                   bool   `json:"notify_error"`
	DesktopActiveMute             bool   `json:"desktop_active_mute"`
	DesktopIdleSeconds            int    `json:"desktop_idle_seconds"`
	DesktopActiveMuteApprovals    bool   `json:"desktop_active_mute_approvals"`
	DesktopApprovalDelaySeconds   int    `json:"desktop_approval_delay_seconds"`
	DesktopPresenceSupported      *bool  `json:"desktop_presence_supported,omitempty"`
	DesktopForegroundSupported    *bool  `json:"desktop_foreground_supported,omitempty"`
	MuteAppPushWhenExternalActive bool   `json:"mute_app_push_when_external_active"`
	QuietHoursEnabled             bool   `json:"quiet_hours_enabled"`
	QuietHoursStart               string `json:"quiet_hours_start"`
	QuietHoursEnd                 string `json:"quiet_hours_end"`
	QuietHoursAllow               string `json:"quiet_hours_allow"`
	QuietHoursTZ                  string `json:"quiet_hours_tz"`
}

// pushSettingsPatch supports partial updates via PUT /v1/push/settings.
type pushSettingsPatch struct {
	Enabled                       *bool   `json:"enabled,omitempty"`
	NotifyCompleted               *bool   `json:"notify_completed,omitempty"`
	NotifyApproval                *bool   `json:"notify_approval,omitempty"`
	NotifyQuestion                *bool   `json:"notify_question,omitempty"`
	NotifyError                   *bool   `json:"notify_error,omitempty"`
	DesktopActiveMute             *bool   `json:"desktop_active_mute,omitempty"`
	DesktopIdleSeconds            *int    `json:"desktop_idle_seconds,omitempty"`
	DesktopActiveMuteApprovals    *bool   `json:"desktop_active_mute_approvals,omitempty"`
	DesktopApprovalDelaySeconds   *int    `json:"desktop_approval_delay_seconds,omitempty"`
	MuteAppPushWhenExternalActive *bool   `json:"mute_app_push_when_external_active,omitempty"`
	QuietHoursEnabled             *bool   `json:"quiet_hours_enabled,omitempty"`
	QuietHoursStart               *string `json:"quiet_hours_start,omitempty"`
	QuietHoursEnd                 *string `json:"quiet_hours_end,omitempty"`
	QuietHoursAllow               *string `json:"quiet_hours_allow,omitempty"`
	QuietHoursTZ                  *string `json:"quiet_hours_tz,omitempty"`
}

func defaultPushSettings() pushSettings {
	return pushSettings{
		Enabled:                       true,
		NotifyCompleted:               true,
		NotifyApproval:                true,
		NotifyQuestion:                true,
		NotifyError:                   true,
		DesktopActiveMute:             false,
		DesktopIdleSeconds:            defaultDesktopIdleSeconds,
		DesktopActiveMuteApprovals:    false,
		DesktopApprovalDelaySeconds:   defaultDesktopApprovalDelaySeconds,
		MuteAppPushWhenExternalActive: false,
		QuietHoursEnabled:             false,
		QuietHoursStart:               defaultQuietHoursStart,
		QuietHoursEnd:                 defaultQuietHoursEnd,
		QuietHoursAllow:               quietHoursAllowHighRisk,
		QuietHoursTZ:                  "",
	}
}

func clampDesktopIdleSeconds(sec int) int {
	if sec <= 0 {
		return defaultDesktopIdleSeconds
	}
	if sec < minDesktopIdleSeconds {
		return minDesktopIdleSeconds
	}
	if sec > maxDesktopIdleSeconds {
		return maxDesktopIdleSeconds
	}
	return sec
}

func clampDesktopApprovalDelaySeconds(sec int) int {
	if sec < minDesktopApprovalDelaySeconds {
		return defaultDesktopApprovalDelaySeconds
	}
	if sec > maxDesktopApprovalDelaySeconds {
		return maxDesktopApprovalDelaySeconds
	}
	return sec
}

func applyPushSettingsPatch(dst *pushSettings, p pushSettingsPatch) {
	if p.Enabled != nil {
		dst.Enabled = *p.Enabled
	}
	if p.NotifyCompleted != nil {
		dst.NotifyCompleted = *p.NotifyCompleted
	}
	if p.NotifyApproval != nil {
		dst.NotifyApproval = *p.NotifyApproval
	}
	if p.NotifyQuestion != nil {
		dst.NotifyQuestion = *p.NotifyQuestion
	}
	if p.NotifyError != nil {
		dst.NotifyError = *p.NotifyError
	}
	if p.DesktopActiveMute != nil {
		dst.DesktopActiveMute = *p.DesktopActiveMute
	}
	if p.DesktopIdleSeconds != nil {
		dst.DesktopIdleSeconds = clampDesktopIdleSeconds(*p.DesktopIdleSeconds)
	}
	if p.DesktopActiveMuteApprovals != nil {
		dst.DesktopActiveMuteApprovals = *p.DesktopActiveMuteApprovals
	}
	if p.DesktopApprovalDelaySeconds != nil {
		dst.DesktopApprovalDelaySeconds = clampDesktopApprovalDelaySeconds(*p.DesktopApprovalDelaySeconds)
	}
	if p.MuteAppPushWhenExternalActive != nil {
		dst.MuteAppPushWhenExternalActive = *p.MuteAppPushWhenExternalActive
	}
	if p.QuietHoursEnabled != nil {
		dst.QuietHoursEnabled = *p.QuietHoursEnabled
	}
	if p.QuietHoursStart != nil {
		if _, canon, ok := parseQuietHoursClock(*p.QuietHoursStart); ok {
			dst.QuietHoursStart = canon
		}
	}
	if p.QuietHoursEnd != nil {
		if _, canon, ok := parseQuietHoursClock(*p.QuietHoursEnd); ok {
			dst.QuietHoursEnd = canon
		}
	}
	if p.QuietHoursAllow != nil {
		dst.QuietHoursAllow = normalizeQuietHoursAllow(*p.QuietHoursAllow)
	}
	if p.QuietHoursTZ != nil {
		dst.QuietHoursTZ = sanitizeQuietHoursTZ(*p.QuietHoursTZ)
	}
	if strings.TrimSpace(dst.QuietHoursStart) == "" {
		dst.QuietHoursStart = defaultQuietHoursStart
	}
	if strings.TrimSpace(dst.QuietHoursEnd) == "" {
		dst.QuietHoursEnd = defaultQuietHoursEnd
	}
	dst.QuietHoursAllow = normalizeQuietHoursAllow(dst.QuietHoursAllow)
	dst.DesktopIdleSeconds = clampDesktopIdleSeconds(dst.DesktopIdleSeconds)
	dst.DesktopApprovalDelaySeconds = clampDesktopApprovalDelaySeconds(dst.DesktopApprovalDelaySeconds)
}

func (s pushSettings) allowsEvent(eventType string) bool {
	if !s.Enabled {
		return false
	}
	switch strings.ToLower(strings.TrimSpace(eventType)) {
	case "approval":
		return s.NotifyApproval
	case "question":
		return s.NotifyQuestion
	case "completed":
		return s.NotifyCompleted
	case "error":
		return s.NotifyError
	default:
		return true
	}
}

type pushSettingsStore struct {
	mu       sync.RWMutex
	dir      string
	filePath string
	settings pushSettings
}

func newPushSettingsStore(dir string) *pushSettingsStore {
	s := &pushSettingsStore{
		dir:      dir,
		settings: defaultPushSettings(),
	}
	if strings.TrimSpace(dir) != "" {
		s.filePath = filepath.Join(stateDir(dir), "push_settings.json")
		s.load()
	}
	return s
}

func (s *pushSettingsStore) load() {
	if s.filePath == "" {
		return
	}
	data, err := os.ReadFile(s.filePath)
	if err != nil {
		return
	}
	var patch pushSettingsPatch
	if json.Unmarshal(data, &patch) == nil {
		applyPushSettingsPatch(&s.settings, patch)
	}
}

func (s *pushSettingsStore) Get() pushSettings {
	if s == nil {
		return defaultPushSettings()
	}
	s.mu.RLock()
	out := s.settings
	s.mu.RUnlock()
	return out
}

func (s *pushSettingsStore) Update(patch pushSettingsPatch) (pushSettings, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	next := s.settings
	applyPushSettingsPatch(&next, patch)
	if s.filePath != "" {
		diskPayload := next
		diskPayload.DesktopPresenceSupported = nil
		diskPayload.DesktopForegroundSupported = nil
		raw, err := json.MarshalIndent(diskPayload, "", "  ")
		if err != nil {
			return s.settings, err
		}
		if err := prepareState(s.dir); err != nil {
			return s.settings, err
		}
		if err := save(s.filePath, raw); err != nil {
			return s.settings, err
		}
	}
	s.settings = next
	return next, nil
}

// --- Registered Push Devices (push_devices.json, mode 0600, max 32) ---

type pushDeviceRecord struct {
	DeviceID             string    `json:"device_id"`
	Platform             string    `json:"platform"`
	Provider             string    `json:"provider"`
	TokenType            string    `json:"token_type,omitempty"`
	Token                string    `json:"token,omitempty"`
	APNsEnv              string    `json:"apns_env,omitempty"`
	NotificationsEnabled bool      `json:"notifications_enabled"`
	Lang                 string    `json:"lang,omitempty"`
	ShowGatewayLabel     bool      `json:"show_gateway_label,omitempty"`
	GatewayLabel         string    `json:"gateway_label,omitempty"`
	UpdatedAt            time.Time `json:"updated_at"`
}

type pushRegisterRequest struct {
	Platform             string `json:"platform,omitempty"`
	Provider             string `json:"provider,omitempty"`
	TokenType            string `json:"token_type,omitempty"`
	Token                string `json:"token,omitempty"`
	APNsEnv              string `json:"apns_env,omitempty"`
	NotificationsEnabled *bool  `json:"notifications_enabled,omitempty"`
	Lang                 string `json:"lang,omitempty"`
	ShowGatewayLabel     *bool  `json:"show_gateway_label,omitempty"`
	GatewayLabel         string `json:"gateway_label,omitempty"`
}

type pushDeviceStore struct {
	mu       sync.RWMutex
	dir      string
	filePath string
	devices  map[string]pushDeviceRecord
}

func newPushDeviceStore(dir string) *pushDeviceStore {
	s := &pushDeviceStore{
		dir:     dir,
		devices: make(map[string]pushDeviceRecord),
	}
	if strings.TrimSpace(dir) != "" {
		s.filePath = filepath.Join(stateDir(dir), "push_devices.json")
		s.load()
	}
	return s
}

func (s *pushDeviceStore) load() {
	if s.filePath == "" {
		return
	}
	data, err := os.ReadFile(s.filePath)
	if err != nil {
		return
	}
	var list []pushDeviceRecord
	if json.Unmarshal(data, &list) != nil {
		return
	}
	for _, rec := range list {
		if strings.TrimSpace(rec.DeviceID) != "" {
			s.devices[rec.DeviceID] = rec
		}
	}
}

func (s *pushDeviceStore) saveLocked() error {
	if s.filePath == "" {
		return nil
	}
	list := make([]pushDeviceRecord, 0, len(s.devices))
	for _, rec := range s.devices {
		list = append(list, rec)
	}
	raw, err := json.MarshalIndent(list, "", "  ")
	if err != nil {
		return err
	}
	if err := prepareState(s.dir); err != nil {
		return err
	}
	return save(s.filePath, raw)
}

func (s *pushDeviceStore) Upsert(deviceID string, req pushRegisterRequest) (pushDeviceRecord, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	rec, exists := s.devices[deviceID]
	if !exists {
		if len(s.devices) >= maxPushDevices {
			// Evict oldest registration to keep store bounded.
			var oldestID string
			var oldestAt time.Time
			for id, d := range s.devices {
				if oldestID == "" || d.UpdatedAt.Before(oldestAt) {
					oldestID = id
					oldestAt = d.UpdatedAt
				}
			}
			if oldestID != "" {
				delete(s.devices, oldestID)
			}
		}
		rec = pushDeviceRecord{
			DeviceID:             deviceID,
			Platform:             "ios",
			Provider:             "local",
			NotificationsEnabled: true,
		}
	}
	if p := strings.ToLower(strings.TrimSpace(req.Platform)); p == "ios" || p == "android" {
		rec.Platform = p
	}
	if prov := strings.ToLower(strings.TrimSpace(req.Provider)); prov == "apns" || prov == "fcm" || prov == "local" {
		rec.Provider = prov
	}
	if tt := strings.ToLower(strings.TrimSpace(req.TokenType)); tt == "alert" || tt == "preferences" {
		rec.TokenType = tt
	}
	if tok := strings.TrimSpace(req.Token); tok != "" && len(tok) <= 4096 {
		rec.Token = tok
	}
	if env := strings.ToLower(strings.TrimSpace(req.APNsEnv)); env == "sandbox" || env == "production" {
		rec.APNsEnv = env
	}
	if req.NotificationsEnabled != nil {
		rec.NotificationsEnabled = *req.NotificationsEnabled
	}
	if lang := strings.TrimSpace(req.Lang); lang != "" && len(lang) <= 32 {
		rec.Lang = lang
	}
	if req.ShowGatewayLabel != nil {
		rec.ShowGatewayLabel = *req.ShowGatewayLabel
	}
	if label := strings.TrimSpace(req.GatewayLabel); label != "" {
		rec.GatewayLabel = truncateUTF8(stripUnsafeControl(label, false), 64)
	}
	rec.UpdatedAt = time.Now().UTC()
	prev, hadPrev := s.devices[deviceID]
	s.devices[deviceID] = rec
	if err := s.saveLocked(); err != nil {
		if hadPrev {
			s.devices[deviceID] = prev
		} else {
			delete(s.devices, deviceID)
		}
		return pushDeviceRecord{}, err
	}
	return rec, nil
}

func (s *pushDeviceStore) Delete(deviceID string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	prev, ok := s.devices[deviceID]
	if !ok {
		return nil
	}
	delete(s.devices, deviceID)
	if err := s.saveLocked(); err != nil {
		s.devices[deviceID] = prev
		return err
	}
	return nil
}

func (s *pushDeviceStore) Get(deviceID string) (pushDeviceRecord, bool) {
	s.mu.RLock()
	defer s.mu.RUnlock()
	rec, ok := s.devices[deviceID]
	return rec, ok
}

// --- Desktop Presence Detector (3s singleflight cache + macOS/Windows parsers) ---

var (
	reHIDIdleTime         = regexp.MustCompile(`"HIDIdleTime"\s*=\s*(\d+)`)
	reIOConsoleLocked     = regexp.MustCompile(`"IOConsoleLocked"\s*=\s*(Yes|No|true|false)`)
	reCGScreenLocked      = regexp.MustCompile(`"CGSSessionScreenIsLocked"\s*=\s*(Yes|No|true|false|1|0)`)
	reLSAppInfoFrontASN   = regexp.MustCompile(`(ASN:0x[0-9a-fA-F]+-0x[0-9a-fA-F]+:)`)
	reLSAppInfoHeaderName = regexp.MustCompile(`^\s*"([^"]*)"\s+ASN:`)
	reLSAppInfoBundleID   = regexp.MustCompile(`bundleID="([^"]*)"`)
	reLSAppInfoBundlePath = regexp.MustCompile(`bundle path="([^"]*)"`)
	reLSAppInfoExecPath   = regexp.MustCompile(`executable path="([^"]*)"`)
	reLSAppInfoPID        = regexp.MustCompile(`(?:^|[\s"])pid"?\s*=\s*(\d+)`)
)

type desktopPresenceSnapshot struct {
	Supported            bool
	ScreenLocked         bool
	IdleDuration         time.Duration
	ForegroundSupported  bool
	ForegroundApp        string
	ForegroundIsCodex    bool
	ForegroundBundlePath string
	ForegroundPID        int
	CheckedAt            time.Time
}

type presenceFlight struct {
	done chan struct{}
	snap desktopPresenceSnapshot
}

type desktopPresenceDetector struct {
	mu       sync.Mutex
	probe    func() desktopPresenceSnapshot
	now      func() time.Time
	cacheTTL time.Duration
	cached   desktopPresenceSnapshot
	hasCache bool
	inflight *presenceFlight
}

func newDesktopPresenceDetector() *desktopPresenceDetector {
	return &desktopPresenceDetector{
		probe:    probeDesktopPresenceOS,
		now:      time.Now,
		cacheTTL: presenceCacheTTL,
	}
}

func newDesktopPresenceDetectorWithProbe(probe func() desktopPresenceSnapshot) *desktopPresenceDetector {
	return &desktopPresenceDetector{
		probe:    probe,
		now:      time.Now,
		cacheTTL: 0,
	}
}

func (d *desktopPresenceDetector) Snapshot() desktopPresenceSnapshot {
	if d == nil || d.probe == nil {
		return desktopPresenceSnapshot{Supported: false}
	}
	nowFn := d.now
	if nowFn == nil {
		nowFn = time.Now
	}
	now := nowFn()

	d.mu.Lock()
	if d.hasCache && d.cacheTTL > 0 && !d.cached.CheckedAt.IsZero() {
		elapsed := now.Sub(d.cached.CheckedAt)
		if elapsed >= 0 && elapsed < d.cacheTTL {
			snap := d.cached
			d.mu.Unlock()
			return snap
		}
	}
	if flight := d.inflight; flight != nil {
		d.mu.Unlock()
		<-flight.done
		return flight.snap
	}
	flight := &presenceFlight{done: make(chan struct{})}
	d.inflight = flight
	probeFn := d.probe
	d.mu.Unlock()

	var snap desktopPresenceSnapshot
	defer func() {
		flight.snap = snap
		d.mu.Lock()
		if d.inflight == flight {
			d.inflight = nil
		}
		if !snap.CheckedAt.IsZero() {
			d.cached = snap
			d.hasCache = true
		}
		d.mu.Unlock()
		close(flight.done)
	}()

	snap = probeFn()
	if snap.CheckedAt.IsZero() {
		snap.CheckedAt = nowFn()
	}
	return snap
}

func evaluatePresenceSnapshot(snap desktopPresenceSnapshot, idleThreshold time.Duration) (
	active bool,
	idle time.Duration,
	supported bool,
	fgSupported bool,
	fgIsCodex bool,
	screenLocked bool,
	fgApp string,
) {
	if idleThreshold <= 0 {
		idleThreshold = time.Duration(defaultDesktopIdleSeconds) * time.Second
	}
	if !snap.Supported {
		return false, 0, false, false, false, false, ""
	}
	if snap.ScreenLocked {
		return false, snap.IdleDuration, true, snap.ForegroundSupported, false, true, snap.ForegroundApp
	}
	return snap.IdleDuration < idleThreshold, snap.IdleDuration, true, snap.ForegroundSupported, snap.ForegroundIsCodex, false, snap.ForegroundApp
}

func configuredCustomDesktopAppPath() string {
	for _, key := range []string{"MODEX_DESKTOP_APP_PATH"} {
		raw := strings.Trim(strings.TrimSpace(os.Getenv(key)), `"'`)
		if raw == "" || strings.ContainsAny(raw, "\r\n\x00") {
			continue
		}
		return filepath.Clean(raw)
	}
	return ""
}

func baseFromPathAnyOS(p string) string {
	p = strings.Trim(strings.TrimSpace(p), `"'`)
	if p == "" {
		return ""
	}
	if idx := strings.LastIndexAny(p, `/\`); idx != -1 {
		return p[idx+1:]
	}
	return p
}

func parseDarwinHIDIdleTime(raw string) (time.Duration, bool) {
	m := reHIDIdleTime.FindStringSubmatch(raw)
	if len(m) < 2 {
		return 0, false
	}
	ns, err := strconv.ParseInt(m[1], 10, 64)
	if err != nil || ns < 0 {
		return 0, false
	}
	return time.Duration(ns), true
}

func parseDarwinScreenLocked(raw string) bool {
	if m := reIOConsoleLocked.FindStringSubmatch(raw); len(m) >= 2 {
		v := strings.ToLower(strings.TrimSpace(m[1]))
		if v == "yes" || v == "true" {
			return true
		}
	}
	if m := reCGScreenLocked.FindStringSubmatch(raw); len(m) >= 2 {
		v := strings.ToLower(strings.TrimSpace(m[1]))
		if v == "yes" || v == "true" || v == "1" {
			return true
		}
	}
	return false
}

func parseDarwinLSAppInfoFrontASN(raw string) string {
	m := reLSAppInfoFrontASN.FindStringSubmatch(strings.TrimSpace(raw))
	if len(m) < 2 {
		return ""
	}
	return strings.TrimSpace(m[1])
}

func parseDarwinLSAppInfoDetails(raw string) (bundleID, name, bundlePath, execPath string) {
	if m := reLSAppInfoHeaderName.FindStringSubmatch(raw); len(m) >= 2 {
		name = strings.TrimSpace(m[1])
	}
	if m := reLSAppInfoBundleID.FindStringSubmatch(raw); len(m) >= 2 {
		bundleID = strings.TrimSpace(m[1])
	}
	if m := reLSAppInfoBundlePath.FindStringSubmatch(raw); len(m) >= 2 {
		bundlePath = strings.TrimSpace(m[1])
	}
	if m := reLSAppInfoExecPath.FindStringSubmatch(raw); len(m) >= 2 {
		execPath = strings.TrimSpace(m[1])
	}
	return bundleID, name, bundlePath, execPath
}

func parseDarwinLSAppInfoPID(raw string) int {
	m := reLSAppInfoPID.FindStringSubmatch(raw)
	if len(m) < 2 {
		return 0
	}
	pid, err := strconv.Atoi(m[1])
	if err != nil || pid <= 0 {
		return 0
	}
	return pid
}

// isDarwinCodexForeground matches Codex Desktop (com.openai.codex or ChatGPT.app / Codex.app)
// and NEVER matches CodexMobile / Modex.
func isDarwinCodexForeground(bundleID, name, bundlePath, execPath, customAppPath string) bool {
	bid := strings.ToLower(strings.TrimSpace(bundleID))
	if strings.Contains(bid, "codexmobile") || strings.Contains(bid, "modex") {
		return false
	}
	switch bid {
	case "com.openai.codex", "com.openai.chat":
		return true
	}

	checkBundle := func(p string) bool {
		p = strings.TrimSpace(p)
		if p == "" {
			return false
		}
		lowerP := strings.ToLower(p)
		if strings.Contains(lowerP, "codexmobile") || strings.Contains(lowerP, "modex") {
			return false
		}
		if idx := strings.Index(lowerP, ".app/contents/"); idx > 0 {
			p = p[:idx+4]
			lowerP = strings.ToLower(p)
		}
		base := strings.ToLower(baseFromPathAnyOS(p))
		if base == "codex.app" || base == "chatgpt.app" {
			return true
		}
		if custom := strings.TrimSpace(customAppPath); custom != "" {
			lowerCustom := strings.ToLower(filepath.ToSlash(filepath.Clean(custom)))
			if strings.ToLower(filepath.ToSlash(filepath.Clean(p))) == lowerCustom {
				return true
			}
			if !strings.HasSuffix(lowerCustom, ".app") && strings.ToLower(filepath.ToSlash(filepath.Clean(execPath))) == lowerCustom {
				return true
			}
		}
		return false
	}

	if checkBundle(bundlePath) || checkBundle(execPath) {
		return true
	}
	if bid == "" && strings.TrimSpace(bundlePath) == "" && strings.TrimSpace(execPath) == "" {
		n := strings.ToLower(strings.TrimSpace(name))
		return n == "codex" || n == "chatgpt"
	}
	return false
}

func isWindowsCodexForeground(imagePath, customAppPath string) bool {
	trimmed := strings.TrimSpace(imagePath)
	if trimmed == "" {
		return false
	}
	baseLower := strings.ToLower(baseFromPathAnyOS(trimmed))
	if baseLower == "cmgateway.exe" || baseLower == "modex.exe" || strings.HasPrefix(baseLower, "codexmobile") {
		return false
	}
	if baseLower == "chatgpt.exe" || baseLower == "codex.exe" {
		return true
	}
	if custom := strings.TrimSpace(customAppPath); custom != "" {
		normImg := strings.ToLower(strings.ReplaceAll(trimmed, "/", `\`))
		normCustom := strings.ToLower(strings.ReplaceAll(custom, "/", `\`))
		if normImg == normCustom {
			return true
		}
		customBase := strings.ToLower(baseFromPathAnyOS(custom))
		if customBase != "" && strings.HasSuffix(customBase, ".exe") &&
			customBase != "cmgateway.exe" && customBase != "modex.exe" &&
			baseLower == customBase {
			return true
		}
	}
	return false
}

func parseWindowsDesktopNameLocked(name string) bool {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return false
	}
	return !strings.EqualFold(trimmed, "Default")
}

// --- 4-Hour Dedup Cache ---

type pushDedupCache struct {
	mu      sync.Mutex
	entries map[string]time.Time
	nowFunc func() time.Time
}

func newPushDedupCache(nowFunc func() time.Time) *pushDedupCache {
	if nowFunc == nil {
		nowFunc = time.Now
	}
	return &pushDedupCache{
		entries: make(map[string]time.Time),
		nowFunc: nowFunc,
	}
}

func (c *pushDedupCache) pruneLocked(now time.Time, ttl time.Duration) {
	if len(c.entries) < maxPushDedupEntries {
		return
	}
	if ttl <= 0 {
		ttl = pushDedupTTL
	}
	for k, ts := range c.entries {
		if now.Sub(ts) >= ttl {
			delete(c.entries, k)
		}
	}
	if len(c.entries) < maxPushDedupEntries {
		return
	}
	// Amortize hard-cap eviction by dropping the oldest batch down to 90% capacity.
	target := maxPushDedupEntries - (maxPushDedupEntries / 10)
	for len(c.entries) > target {
		var oldestKey string
		var oldestTS time.Time
		first := true
		for k, ts := range c.entries {
			if first || ts.Before(oldestTS) {
				oldestKey = k
				oldestTS = ts
				first = false
			}
		}
		if first {
			break
		}
		delete(c.entries, oldestKey)
	}
}

func (c *pushDedupCache) TryNotify(key string, ttl time.Duration) bool {
	if c == nil || key == "" {
		return true
	}
	if ttl <= 0 {
		ttl = pushDedupTTL
	}
	now := c.nowFunc()
	c.mu.Lock()
	defer c.mu.Unlock()
	if ts, ok := c.entries[key]; ok && now.Sub(ts) < ttl {
		return false
	}
	if _, exists := c.entries[key]; !exists {
		c.pruneLocked(now, ttl)
	}
	c.entries[key] = now
	return true
}

func (c *pushDedupCache) Mark(key string) {
	if c == nil || key == "" {
		return
	}
	now := c.nowFunc()
	c.mu.Lock()
	if _, exists := c.entries[key]; !exists {
		c.pruneLocked(now, pushDedupTTL)
	}
	c.entries[key] = now
	c.mu.Unlock()
}

func (c *pushDedupCache) Remove(key string) {
	if c == nil || key == "" {
		return
	}
	c.mu.Lock()
	delete(c.entries, key)
	c.mu.Unlock()
}

func (c *pushDedupCache) IsNotified(key string, ttl time.Duration) bool {
	if c == nil || key == "" {
		return false
	}
	if ttl <= 0 {
		ttl = pushDedupTTL
	}
	now := c.nowFunc()
	c.mu.Lock()
	defer c.mu.Unlock()
	ts, ok := c.entries[key]
	return ok && now.Sub(ts) < ttl
}

// --- Push Text Sanitization Helpers ---

func sanitizePushText(s string) string {
	return strings.TrimSpace(stripUnsafeControl(redactSecrets(redactHomePrefix(s)), false))
}

func sanitizePushMeta(meta *pushMeta, redacted bool) *pushMeta {
	if meta == nil {
		return nil
	}
	cp := &pushMeta{
		EventType: meta.EventType,
		RiskLevel: meta.RiskLevel,
	}
	if redacted {
		return cp
	}
	cp.ThreadTitle = sanitizePushText(meta.ThreadTitle)
	cp.ActionLabel = sanitizePushText(meta.ActionLabel)
	cp.CommandOrTarget = truncateUTF8(sanitizePushText(meta.CommandOrTarget), 280)
	if len(meta.RiskReasons) > 0 {
		cp.RiskReasons = make([]string, 0, len(meta.RiskReasons))
		for _, r := range meta.RiskReasons {
			if clean := sanitizePushText(r); clean != "" {
				cp.RiskReasons = append(cp.RiskReasons, clean)
			}
		}
	}
	return cp
}

func truncateRunes(s string, maxRunes int) string {
	if maxRunes <= 0 {
		return ""
	}
	r := []rune(strings.TrimSpace(s))
	if len(r) <= maxRunes {
		return string(r)
	}
	if maxRunes <= 1 {
		return "…"
	}
	return string(r[:maxRunes-1]) + "…"
}

// --- HTTP Handlers for /v1/push/register & /v1/push/settings ---

func (g *gateway) handlePushRegister(w http.ResponseWriter, r *http.Request, deviceID string) {
	pm := g.pushMgr()
	switch r.Method {
	case http.MethodPost:
		var req pushRegisterRequest
		if r.Body != nil {
			dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxPushBodyBytes))
			if err := dec.Decode(&req); err != nil && err.Error() != "EOF" {
				writePushJSONError(w, http.StatusBadRequest, "invalid json")
				return
			}
		}
		if _, err := pm.devices.Upsert(deviceID, req); err != nil {
			writePushJSONError(w, http.StatusInternalServerError, "failed to save push registration")
			return
		}
		jsonOut(w, map[string]any{
			"status":        "ok",
			"device_id":     deviceID,
			"delivery_mode": "local_and_external",
			"apns_ready":    false,
		})
	case http.MethodDelete:
		if err := pm.devices.Delete(deviceID); err != nil {
			writePushJSONError(w, http.StatusInternalServerError, "failed to remove push registration")
			return
		}
		jsonOut(w, map[string]any{
			"status":    "ok",
			"device_id": deviceID,
		})
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func (g *gateway) handlePushSettings(w http.ResponseWriter, r *http.Request, deviceID string) {
	if _, ok := g.authorizeActiveGrant(w, r, deviceID, true); !ok {
		return
	}
	pm := g.pushMgr()
	injectCaps := func(s pushSettings) pushSettings {
		snap := pm.presence.Snapshot()
		pres := snap.Supported
		fg := snap.ForegroundSupported
		s.DesktopPresenceSupported = &pres
		s.DesktopForegroundSupported = &fg
		return s
	}

	switch r.Method {
	case http.MethodGet:
		jsonOut(w, injectCaps(pm.settings.Get()))
	case http.MethodPut, http.MethodPost:
		var patch pushSettingsPatch
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, maxPushBodyBytes)).Decode(&patch); err != nil {
			writePushJSONError(w, http.StatusBadRequest, "invalid json")
			return
		}
		updated, err := pm.settings.Update(patch)
		if err != nil {
			writePushJSONError(w, http.StatusInternalServerError, "failed to save push settings")
			return
		}
		jsonOut(w, injectCaps(updated))
	default:
		w.WriteHeader(http.StatusMethodNotAllowed)
	}
}

func writePushJSONError(w http.ResponseWriter, status int, msg string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(map[string]string{"error": msg})
}
