package main

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

const (
	pushChannelTypeBark     = "bark"
	pushChannelTypeFeishu   = "feishu"
	pushChannelTypeDingTalk = "dingtalk"
	pushChannelTypeTelegram = "telegram"
	pushChannelTypeDiscord  = "discord"
	pushChannelTypeSlack    = "slack"
	pushChannelTypeWebhook  = "webhook"

	pushChannelSourceStore = "store"
	pushChannelSourceEnv   = "env"

	clickModeAuto = "auto"
	clickModeApp  = "app"
	clickModeWeb  = "web"
	clickModeNone = "none"

	maxStoredPushChannels = 32
)

var (
	errPushChannelNotFound  = errors.New("push channel not found")
	errReadOnlyEnvChannel   = errors.New("environment-configured push channel is read-only")
	errInvalidPushChannel   = errors.New("invalid push channel")
	pushLangCodeValidRegexp = regexp.MustCompile(`^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8})*$`)
)

var canonicalModexPushEventOrder = []string{
	"approval",
	"question",
	"completed",
	"error",
}

// pushChannel represents one configured external push destination (persisted in push_channels.json or derived from env).
type pushChannel struct {
	ID            string   `json:"id"`
	Type          string   `json:"type"` // "bark" | "feishu" | "dingtalk" | "telegram" | "discord" | "slack" | "webhook"
	Name          string   `json:"name"`
	Enabled       bool     `json:"enabled"`
	Source        string   `json:"source"` // "store" | "env"
	Lang          string   `json:"lang,omitempty"`
	Events        []string `json:"events,omitempty"`
	URL           string   `json:"url,omitempty"`
	Secret        string   `json:"secret,omitempty"`
	BotToken      string   `json:"bot_token,omitempty"`
	ChatID        string   `json:"chat_id,omitempty"`
	EncryptionKey string   `json:"encryption_key,omitempty"`
	Group         string   `json:"group,omitempty"`
	IconURL       string   `json:"icon_url,omitempty"`
	AutoRecall    *bool    `json:"auto_recall,omitempty"`
	ClickMode     string   `json:"click_mode,omitempty"` // "auto" | "app" | "web" | "none"
	WebBaseURL    string   `json:"web_base_url,omitempty"`
}

func (c pushChannel) effectiveAutoRecall() bool {
	if c.Type != pushChannelTypeBark {
		return false
	}
	if c.AutoRecall == nil {
		return true
	}
	return *c.AutoRecall
}

func (c pushChannel) effectiveClickMode() string {
	switch strings.ToLower(strings.TrimSpace(c.ClickMode)) {
	case clickModeApp:
		return clickModeApp
	case clickModeWeb:
		return clickModeWeb
	case clickModeNone:
		return clickModeNone
	default:
		return clickModeAuto
	}
}

// maskedPushChannel is the secret-free public view returned by all push channel REST endpoints.
// Plaintext url, secret, bot_token, and encryption_key are NEVER included.
type maskedPushChannel struct {
	ID               string   `json:"id"`
	Type             string   `json:"type"`
	Name             string   `json:"name"`
	Enabled          bool     `json:"enabled"`
	Source           string   `json:"source"`
	Lang             string   `json:"lang"`
	Events           []string `json:"events"`
	URLMasked        string   `json:"url_masked"`
	HasURL           bool     `json:"has_url"`
	HasSecret        bool     `json:"has_secret"`
	HasBotToken      bool     `json:"has_bot_token"`
	ChatID           string   `json:"chat_id"`
	HasEncryptionKey bool     `json:"has_encryption_key"`
	Group            string   `json:"group"`
	IconURL          string   `json:"icon_url"`
	AutoRecall       bool     `json:"auto_recall"`
	ClickMode        string   `json:"click_mode"`
	WebBaseURL       string   `json:"web_base_url"`
}

func (c pushChannel) Mask() maskedPushChannel {
	events := make([]string, len(c.Events))
	copy(events, c.Events)
	return maskedPushChannel{
		ID:               c.ID,
		Type:             c.Type,
		Name:             c.Name,
		Enabled:          c.Enabled,
		Source:           c.Source,
		Lang:             c.Lang,
		Events:           events,
		URLMasked:        maskChannelURL(c.Type, c.URL),
		HasURL:           strings.TrimSpace(c.URL) != "",
		HasSecret:        strings.TrimSpace(c.Secret) != "",
		HasBotToken:      strings.TrimSpace(c.BotToken) != "",
		ChatID:           strings.TrimSpace(c.ChatID),
		HasEncryptionKey: strings.TrimSpace(c.EncryptionKey) != "",
		Group:            c.Group,
		IconURL:          c.IconURL,
		AutoRecall:       c.effectiveAutoRecall(),
		ClickMode:        c.effectiveClickMode(),
		WebBaseURL:       c.WebBaseURL,
	}
}

// pushChannelInput is the request payload accepted by POST/PUT /v1/push/channels and draft test endpoints.
type pushChannelInput struct {
	ID                 string   `json:"id,omitempty"`
	Type               string   `json:"type"`
	Name               string   `json:"name"`
	Enabled            *bool    `json:"enabled,omitempty"`
	Lang               string   `json:"lang,omitempty"`
	Events             []string `json:"events,omitempty"`
	URL                string   `json:"url,omitempty"`
	Secret             string   `json:"secret,omitempty"`
	ClearSecret        bool     `json:"clear_secret,omitempty"`
	BotToken           string   `json:"bot_token,omitempty"`
	ClearBotToken      bool     `json:"clear_bot_token,omitempty"`
	ChatID             string   `json:"chat_id,omitempty"`
	EncryptionKey      string   `json:"encryption_key,omitempty"`
	ClearEncryptionKey bool     `json:"clear_encryption_key,omitempty"`
	Group              string   `json:"group,omitempty"`
	IconURL            string   `json:"icon_url,omitempty"`
	AutoRecall         *bool    `json:"auto_recall,omitempty"`
	ClickMode          string   `json:"click_mode,omitempty"`
	WebBaseURL         string   `json:"web_base_url,omitempty"`
}

type envChannelToggleState struct {
	DisabledIDs []string `json:"disabled_ids"`
}

type pushChannelStore struct {
	mu           sync.RWMutex
	dir          string
	filePath     string
	channels     []pushChannel
	envDisabled  map[string]bool
	urlValidator func(string) error
	cachedEnv    []pushChannel
	envProvider  func() []pushChannel
}

func newPushChannelStore(dir string) *pushChannelStore {
	s := &pushChannelStore{
		dir:          dir,
		channels:     make([]pushChannel, 0),
		envDisabled:  make(map[string]bool),
		urlValidator: func(u string) error { return validateWebhookURL(u, nil) },
		cachedEnv:    loadModexEnvPushChannels(),
	}
	if strings.TrimSpace(dir) != "" {
		s.filePath = filepath.Join(stateDir(dir), "push_channels.json")
		_ = s.load()
		_ = s.loadEnvState()
	}
	return s
}

func (s *pushChannelStore) envChannels() []pushChannel {
	s.mu.RLock()
	envFn := s.envProvider
	cached := s.cachedEnv
	s.mu.RUnlock()
	if envFn != nil {
		return envFn()
	}
	if len(cached) == 0 {
		return nil
	}
	out := make([]pushChannel, len(cached))
	for i, ch := range cached {
		out[i] = clonePushChannel(ch)
	}
	return out
}

func (s *pushChannelStore) SetURLValidator(fn func(string) error) {
	if s == nil {
		return
	}
	s.mu.Lock()
	if fn != nil {
		s.urlValidator = fn
	} else {
		s.urlValidator = func(u string) error { return validateWebhookURL(u, nil) }
	}
	s.mu.Unlock()
}

func (s *pushChannelStore) ListAll() []pushChannel {
	if s == nil {
		return nil
	}
	s.mu.RLock()
	envFn := s.envProvider
	cachedEnv := s.cachedEnv
	var disabledEnv map[string]bool
	if len(s.envDisabled) > 0 {
		disabledEnv = make(map[string]bool, len(s.envDisabled))
		for k, v := range s.envDisabled {
			if v {
				disabledEnv[k] = true
			}
		}
	}
	stored := make([]pushChannel, len(s.channels))
	for i, ch := range s.channels {
		stored[i] = clonePushChannel(ch)
	}
	s.mu.RUnlock()

	var envChannels []pushChannel
	if envFn != nil {
		envChannels = envFn()
	} else if len(cachedEnv) > 0 {
		envChannels = make([]pushChannel, len(cachedEnv))
		for i, ch := range cachedEnv {
			envChannels[i] = clonePushChannel(ch)
		}
	}
	for i := range envChannels {
		if disabledEnv[envChannels[i].ID] {
			envChannels[i].Enabled = false
		}
	}
	out := make([]pushChannel, 0, len(envChannels)+len(stored))
	out = append(out, envChannels...)
	out = append(out, stored...)
	return out
}

func (s *pushChannelStore) ListMasked() []maskedPushChannel {
	all := s.ListAll()
	out := make([]maskedPushChannel, 0, len(all))
	for _, ch := range all {
		out = append(out, ch.Mask())
	}
	return out
}

func (s *pushChannelStore) ListEnabled() []pushChannel {
	all := s.ListAll()
	out := make([]pushChannel, 0, len(all))
	for _, ch := range all {
		if ch.Enabled {
			out = append(out, ch)
		}
	}
	return out
}

func (s *pushChannelStore) HasEnabledChannels() bool {
	if s == nil {
		return false
	}
	s.mu.RLock()
	if s.envProvider == nil {
		for _, ch := range s.cachedEnv {
			if ch.Enabled && !s.envDisabled[ch.ID] {
				s.mu.RUnlock()
				return true
			}
		}
		for _, ch := range s.channels {
			if ch.Enabled {
				s.mu.RUnlock()
				return true
			}
		}
		s.mu.RUnlock()
		return false
	}
	s.mu.RUnlock()
	return len(s.ListEnabled()) > 0
}

func (s *pushChannelStore) Get(id string) (pushChannel, bool) {
	id = strings.TrimSpace(id)
	if s == nil || id == "" {
		return pushChannel{}, false
	}
	for _, ch := range s.ListAll() {
		if ch.ID == id {
			return ch, true
		}
	}
	return pushChannel{}, false
}

func (s *pushChannelStore) Create(input pushChannelInput) (maskedPushChannel, error) {
	if s == nil {
		return maskedPushChannel{}, fmt.Errorf("%w: store is nil", errInvalidPushChannel)
	}
	enabled := true
	if input.Enabled != nil {
		enabled = *input.Enabled
	}
	ch, err := s.normalizeAndValidate(pushChannel{
		ID:            "ch-" + randomChannelHex(8),
		Type:          input.Type,
		Name:          input.Name,
		Enabled:       enabled,
		Source:        pushChannelSourceStore,
		Lang:          input.Lang,
		Events:        input.Events,
		URL:           input.URL,
		Secret:        input.Secret,
		BotToken:      input.BotToken,
		ChatID:        input.ChatID,
		EncryptionKey: input.EncryptionKey,
		Group:         input.Group,
		IconURL:       input.IconURL,
		AutoRecall:    input.AutoRecall,
		ClickMode:     input.ClickMode,
		WebBaseURL:    input.WebBaseURL,
	}, false)
	if err != nil {
		return maskedPushChannel{}, err
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.channels) >= maxStoredPushChannels {
		return maskedPushChannel{}, fmt.Errorf("%w: maximum of %d push channels reached", errInvalidPushChannel, maxStoredPushChannels)
	}
	s.channels = append(s.channels, ch)
	if err := s.saveLocked(); err != nil {
		s.channels = s.channels[:len(s.channels)-1]
		return maskedPushChannel{}, err
	}
	return ch.Mask(), nil
}

func (s *pushChannelStore) Update(id string, input pushChannelInput) (maskedPushChannel, error) {
	id = strings.TrimSpace(id)
	if s == nil || id == "" {
		return maskedPushChannel{}, errPushChannelNotFound
	}
	for _, envCh := range s.envChannels() {
		if envCh.ID == id {
			if !isToggleOnlyInput(input) {
				return maskedPushChannel{}, errReadOnlyEnvChannel
			}
			return s.setEnvChannelEnabled(envCh, *input.Enabled)
		}
	}

	s.mu.Lock()
	idx := -1
	for i := range s.channels {
		if s.channels[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		s.mu.Unlock()
		return maskedPushChannel{}, errPushChannelNotFound
	}
	existing := clonePushChannel(s.channels[idx])
	validator := s.urlValidator
	s.mu.Unlock()

	merged := mergeChannelInput(existing, input)
	validated, err := validateChannelWith(merged, validator, false)
	if err != nil {
		return maskedPushChannel{}, err
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	idx = -1
	for i := range s.channels {
		if s.channels[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return maskedPushChannel{}, errPushChannelNotFound
	}
	prev := s.channels[idx]
	s.channels[idx] = validated
	if err := s.saveLocked(); err != nil {
		s.channels[idx] = prev
		return maskedPushChannel{}, err
	}
	return validated.Mask(), nil
}

func (s *pushChannelStore) Delete(id string) error {
	id = strings.TrimSpace(id)
	if s == nil || id == "" {
		return errPushChannelNotFound
	}
	for _, envCh := range s.envChannels() {
		if envCh.ID == id {
			return errReadOnlyEnvChannel
		}
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	idx := -1
	for i := range s.channels {
		if s.channels[i].ID == id {
			idx = i
			break
		}
	}
	if idx < 0 {
		return errPushChannelNotFound
	}
	prev := append([]pushChannel(nil), s.channels...)
	s.channels = append(s.channels[:idx], s.channels[idx+1:]...)
	if err := s.saveLocked(); err != nil {
		s.channels = prev
		return err
	}
	return nil
}

// ResolveDraft builds a validated pushChannel from a draft test payload.
// When input.ID references an existing stored channel, blank secret fields inherit ONLY when
// both channel type and destination URL are unchanged.
func (s *pushChannelStore) ResolveDraft(input pushChannelInput) (pushChannel, error) {
	var base pushChannel
	if id := strings.TrimSpace(input.ID); id != "" {
		existing, ok := s.Get(id)
		if !ok {
			return pushChannel{}, errPushChannelNotFound
		}
		if existing.Source == pushChannelSourceEnv {
			return pushChannel{}, errReadOnlyEnvChannel
		}
		base = mergeChannelInput(existing, input)
	} else {
		enabled := true
		if input.Enabled != nil {
			enabled = *input.Enabled
		}
		base = pushChannel{
			ID:            "draft-test",
			Type:          input.Type,
			Name:          input.Name,
			Enabled:       enabled,
			Source:        pushChannelSourceStore,
			Lang:          input.Lang,
			Events:        input.Events,
			URL:           input.URL,
			Secret:        input.Secret,
			BotToken:      input.BotToken,
			ChatID:        input.ChatID,
			EncryptionKey: input.EncryptionKey,
			Group:         input.Group,
			IconURL:       input.IconURL,
			AutoRecall:    input.AutoRecall,
			ClickMode:     input.ClickMode,
			WebBaseURL:    input.WebBaseURL,
		}
	}
	return s.normalizeAndValidate(base, true)
}

func isToggleOnlyInput(in pushChannelInput) bool {
	return in.Enabled != nil &&
		strings.TrimSpace(in.Type) == "" &&
		strings.TrimSpace(in.Name) == "" &&
		strings.TrimSpace(in.Lang) == "" &&
		in.Events == nil &&
		strings.TrimSpace(in.URL) == "" &&
		strings.TrimSpace(in.Secret) == "" &&
		!in.ClearSecret &&
		strings.TrimSpace(in.BotToken) == "" &&
		!in.ClearBotToken &&
		strings.TrimSpace(in.ChatID) == "" &&
		strings.TrimSpace(in.EncryptionKey) == "" &&
		!in.ClearEncryptionKey &&
		strings.TrimSpace(in.Group) == "" &&
		strings.TrimSpace(in.IconURL) == "" &&
		in.AutoRecall == nil &&
		strings.TrimSpace(in.ClickMode) == "" &&
		strings.TrimSpace(in.WebBaseURL) == ""
}

func mergeChannelInput(existing pushChannel, input pushChannelInput) pushChannel {
	out := clonePushChannel(existing)
	if isToggleOnlyInput(input) {
		out.Enabled = *input.Enabled
		return out
	}

	prevType := strings.ToLower(strings.TrimSpace(existing.Type))
	nextType := prevType
	if trimmedType := strings.ToLower(strings.TrimSpace(input.Type)); trimmedType != "" {
		nextType = trimmedType
		out.Type = trimmedType
	}
	typeChanged := nextType != prevType

	if strings.TrimSpace(input.Name) != "" {
		out.Name = input.Name
	}
	if input.Enabled != nil {
		out.Enabled = *input.Enabled
	}
	out.Lang = input.Lang
	if input.Events != nil {
		out.Events = append([]string(nil), input.Events...)
	}

	incomingURL := strings.TrimSpace(input.URL)
	urlChanged := incomingURL != "" && incomingURL != strings.TrimSpace(existing.URL)

	// Never carry over stored URLs or credentials across provider type changes, and never
	// carry over stored secrets/tokens/keys when the destination URL changes.
	if typeChanged {
		out.URL = incomingURL
		out.Secret = strings.TrimSpace(input.Secret)
		if input.ClearSecret {
			out.Secret = ""
		}
		out.BotToken = strings.TrimSpace(input.BotToken)
		if input.ClearBotToken {
			out.BotToken = ""
		}
		out.ChatID = strings.TrimSpace(input.ChatID)
		out.EncryptionKey = strings.TrimSpace(input.EncryptionKey)
		if input.ClearEncryptionKey {
			out.EncryptionKey = ""
		}
		out.Group = input.Group
		out.IconURL = input.IconURL
		if input.AutoRecall != nil {
			v := *input.AutoRecall
			out.AutoRecall = &v
		} else {
			out.AutoRecall = nil
		}
		if strings.TrimSpace(input.ClickMode) != "" {
			out.ClickMode = input.ClickMode
		} else {
			out.ClickMode = clickModeAuto
		}
		out.WebBaseURL = input.WebBaseURL
		return out
	}

	if incomingURL != "" {
		out.URL = incomingURL
	}
	if input.ClearSecret {
		out.Secret = ""
	} else if strings.TrimSpace(input.Secret) != "" {
		out.Secret = input.Secret
	} else if urlChanged {
		out.Secret = ""
	}
	if input.ClearBotToken {
		out.BotToken = ""
	} else if strings.TrimSpace(input.BotToken) != "" {
		out.BotToken = input.BotToken
	} else if urlChanged {
		out.BotToken = ""
	}
	if strings.TrimSpace(input.ChatID) != "" || nextType != pushChannelTypeTelegram {
		out.ChatID = input.ChatID
	}
	if input.ClearEncryptionKey {
		out.EncryptionKey = ""
	} else if strings.TrimSpace(input.EncryptionKey) != "" {
		out.EncryptionKey = input.EncryptionKey
	} else if urlChanged {
		out.EncryptionKey = ""
	}
	out.Group = input.Group
	out.IconURL = input.IconURL
	if input.AutoRecall != nil {
		v := *input.AutoRecall
		out.AutoRecall = &v
	}
	if strings.TrimSpace(input.ClickMode) != "" {
		out.ClickMode = input.ClickMode
	}
	out.WebBaseURL = input.WebBaseURL
	return out
}

func (s *pushChannelStore) normalizeAndValidate(ch pushChannel, allowDefaultName bool) (pushChannel, error) {
	s.mu.RLock()
	validator := s.urlValidator
	s.mu.RUnlock()
	return validateChannelWith(ch, validator, allowDefaultName)
}

func normalizePushChannelLang(raw string) (string, error) {
	trimmed := strings.TrimSpace(strings.ReplaceAll(raw, "_", "-"))
	if trimmed == "" {
		return "", nil
	}
	if len(trimmed) > 20 || !pushLangCodeValidRegexp.MatchString(trimmed) {
		return "", fmt.Errorf("%w: unsupported language %q", errInvalidPushChannel, raw)
	}
	lower := strings.ToLower(trimmed)
	switch {
	case lower == "zh" || lower == "zh-cn" || lower == "zh-hans" || lower == "zh-sg":
		return "zh", nil
	case lower == "zh-tw" || lower == "zh-hk" || lower == "zh-mo" || lower == "zh-hant":
		return "zh-Hant", nil
	case strings.HasPrefix(lower, "ja"):
		return "ja", nil
	case strings.HasPrefix(lower, "en"):
		return "en", nil
	default:
		return trimmed, nil
	}
}

func validateChannelWith(ch pushChannel, urlValidator func(string) error, allowDefaultName bool) (pushChannel, error) {
	ch.Type = strings.ToLower(strings.TrimSpace(ch.Type))
	switch ch.Type {
	case pushChannelTypeBark, pushChannelTypeFeishu, pushChannelTypeDingTalk, pushChannelTypeTelegram, pushChannelTypeDiscord, pushChannelTypeSlack, pushChannelTypeWebhook:
	default:
		return pushChannel{}, fmt.Errorf("%w: unsupported channel type %q", errInvalidPushChannel, ch.Type)
	}

	ch.Name = strings.TrimSpace(ch.Name)
	if ch.Name == "" {
		if allowDefaultName {
			ch.Name = defaultChannelNameForType(ch.Type)
		} else {
			return pushChannel{}, fmt.Errorf("%w: channel name is required", errInvalidPushChannel)
		}
	}
	if len([]rune(ch.Name)) > 64 {
		ch.Name = string([]rune(ch.Name)[:64])
	}

	if ch.Source == "" {
		ch.Source = pushChannelSourceStore
	}

	normLang, err := normalizePushChannelLang(ch.Lang)
	if err != nil {
		return pushChannel{}, err
	}
	ch.Lang = normLang

	normEvents, err := normalizePushEvents(ch.Events)
	if err != nil {
		return pushChannel{}, err
	}
	ch.Events = normEvents

	ch.URL = strings.TrimSpace(ch.URL)
	ch.Secret = strings.TrimSpace(ch.Secret)
	ch.BotToken = strings.TrimSpace(ch.BotToken)
	ch.ChatID = strings.TrimSpace(ch.ChatID)
	ch.EncryptionKey = strings.TrimSpace(ch.EncryptionKey)
	ch.Group = strings.TrimSpace(ch.Group)
	ch.IconURL = strings.TrimSpace(ch.IconURL)
	ch.WebBaseURL = strings.TrimRight(strings.TrimSpace(ch.WebBaseURL), "/")

	if ch.ClickMode != "" {
		switch strings.ToLower(strings.TrimSpace(ch.ClickMode)) {
		case clickModeAuto, clickModeApp, clickModeWeb, clickModeNone:
			ch.ClickMode = strings.ToLower(strings.TrimSpace(ch.ClickMode))
		default:
			return pushChannel{}, fmt.Errorf("%w: unsupported click_mode %q", errInvalidPushChannel, ch.ClickMode)
		}
	} else {
		ch.ClickMode = clickModeAuto
	}

	if ch.WebBaseURL != "" {
		if err := validateDisplayHTTPURL(ch.WebBaseURL, "web_base_url"); err != nil {
			return pushChannel{}, err
		}
	}
	if ch.IconURL != "" {
		if err := validateDisplayHTTPURL(ch.IconURL, "icon_url"); err != nil {
			return pushChannel{}, err
		}
	}

	if urlValidator == nil {
		urlValidator = func(u string) error { return validateWebhookURL(u, nil) }
	}

	switch ch.Type {
	case pushChannelTypeBark:
		if ch.Group == "" {
			ch.Group = "Modex"
		}
		if ch.AutoRecall == nil {
			t := true
			ch.AutoRecall = &t
		}
		if ch.EncryptionKey != "" && len(ch.EncryptionKey) != 32 {
			return pushChannel{}, fmt.Errorf("%w: bark encryption_key must be exactly 32 ASCII bytes (AES-256-GCM)", errInvalidPushChannel)
		}
		endpoints, parseErr := parseBarkEndpoints(ch.URL, ch.Secret)
		if parseErr != nil {
			return pushChannel{}, fmt.Errorf("%w: %v", errInvalidPushChannel, parseErr)
		}
		for _, ep := range endpoints {
			if err := urlValidator(ep.EndpointURL); err != nil {
				return pushChannel{}, fmt.Errorf("%w: %v", errInvalidPushChannel, err)
			}
		}

	case pushChannelTypeFeishu, pushChannelTypeDingTalk, pushChannelTypeDiscord, pushChannelTypeSlack, pushChannelTypeWebhook:
		if ch.URL == "" {
			return pushChannel{}, fmt.Errorf("%w: webhook url is required", errInvalidPushChannel)
		}
		if err := urlValidator(ch.URL); err != nil {
			return pushChannel{}, fmt.Errorf("%w: %v", errInvalidPushChannel, err)
		}

	case pushChannelTypeTelegram:
		if ch.BotToken == "" {
			return pushChannel{}, fmt.Errorf("%w: telegram bot_token is required", errInvalidPushChannel)
		}
		if strings.ContainsAny(ch.BotToken, " \t\r\n/?#") {
			return pushChannel{}, fmt.Errorf("%w: invalid telegram bot_token format", errInvalidPushChannel)
		}
		if ch.ChatID == "" {
			return pushChannel{}, fmt.Errorf("%w: telegram chat_id is required", errInvalidPushChannel)
		}
		if ch.URL != "" {
			if err := validateTelegramAPIBaseURL(ch.URL, urlValidator); err != nil {
				return pushChannel{}, fmt.Errorf("%w: %v", errInvalidPushChannel, err)
			}
		}
	}

	return ch, nil
}

func validateTelegramAPIBaseURL(raw string, urlValidator func(string) error) error {
	trimmed := strings.TrimSpace(raw)
	if strings.ContainsAny(trimmed, "?#") {
		return fmt.Errorf("telegram custom api base url must not contain query parameters or fragments")
	}
	if u, err := url.Parse(trimmed); err != nil || u.RawQuery != "" || u.Fragment != "" {
		return fmt.Errorf("telegram custom api base url must not contain query parameters or fragments")
	}
	if urlValidator != nil {
		return urlValidator(trimmed)
	}
	return nil
}

func validateDisplayHTTPURL(raw, field string) error {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || u.Host == "" {
		return fmt.Errorf("%w: invalid %s", errInvalidPushChannel, field)
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme != "http" && scheme != "https" {
		return fmt.Errorf("%w: %s must use http or https", errInvalidPushChannel, field)
	}
	if u.User != nil {
		return fmt.Errorf("%w: %s must not embed credentials", errInvalidPushChannel, field)
	}
	return nil
}

func normalizePushEvents(events []string) ([]string, error) {
	if len(events) == 0 {
		return nil, nil
	}
	seen := make(map[string]bool, len(events))
	for _, raw := range events {
		ev := strings.ToLower(strings.TrimSpace(raw))
		if ev == "" {
			continue
		}
		switch ev {
		case "approval", "action", "proceed":
			seen["approval"] = true
		case "question":
			seen["question"] = true
		case "completed", "complete":
			seen["completed"] = true
		case "error":
			seen["error"] = true
		default:
			return nil, fmt.Errorf("%w: unsupported event filter %q", errInvalidPushChannel, raw)
		}
	}
	if len(seen) == 0 {
		return nil, nil
	}
	out := make([]string, 0, len(seen))
	for _, ev := range canonicalModexPushEventOrder {
		if seen[ev] {
			out = append(out, ev)
		}
	}
	return out, nil
}

func defaultChannelNameForType(chType string) string {
	switch chType {
	case pushChannelTypeBark:
		return "Bark"
	case pushChannelTypeFeishu:
		return "Feishu"
	case pushChannelTypeDingTalk:
		return "DingTalk"
	case pushChannelTypeTelegram:
		return "Telegram"
	case pushChannelTypeDiscord:
		return "Discord"
	case pushChannelTypeSlack:
		return "Slack"
	default:
		return "Webhook"
	}
}

func loadModexEnvPushChannels() []pushChannel {
	var out []pushChannel
	if u := strings.TrimSpace(os.Getenv("MODEX_BARK_URL")); u != "" {
		t := true
		grp := strings.TrimSpace(os.Getenv("MODEX_BARK_GROUP"))
		if grp == "" {
			grp = "Modex"
		}
		out = append(out, pushChannel{
			ID:            "env-bark",
			Type:          pushChannelTypeBark,
			Name:          "Bark (Env)",
			Enabled:       true,
			Source:        pushChannelSourceEnv,
			URL:           u,
			Secret:        strings.TrimSpace(os.Getenv("MODEX_BARK_KEY")),
			EncryptionKey: strings.TrimSpace(os.Getenv("MODEX_BARK_ENCRYPTION_KEY")),
			Group:         grp,
			IconURL:       strings.TrimSpace(os.Getenv("MODEX_BARK_ICON")),
			AutoRecall:    &t,
			ClickMode:     clickModeAuto,
		})
	}
	if u := strings.TrimSpace(os.Getenv("MODEX_FEISHU_WEBHOOK_URL")); u != "" {
		out = append(out, pushChannel{
			ID:        "env-feishu",
			Type:      pushChannelTypeFeishu,
			Name:      "Feishu (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       u,
			Secret:    strings.TrimSpace(os.Getenv("MODEX_FEISHU_WEBHOOK_SECRET")),
			ClickMode: clickModeAuto,
		})
	}
	if u := strings.TrimSpace(os.Getenv("MODEX_DINGTALK_WEBHOOK_URL")); u != "" {
		out = append(out, pushChannel{
			ID:        "env-dingtalk",
			Type:      pushChannelTypeDingTalk,
			Name:      "DingTalk (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       u,
			Secret:    strings.TrimSpace(os.Getenv("MODEX_DINGTALK_WEBHOOK_SECRET")),
			ClickMode: clickModeAuto,
		})
	}
	if tok, chat := strings.TrimSpace(os.Getenv("MODEX_TELEGRAM_BOT_TOKEN")), strings.TrimSpace(os.Getenv("MODEX_TELEGRAM_CHAT_ID")); tok != "" && chat != "" {
		out = append(out, pushChannel{
			ID:        "env-telegram",
			Type:      pushChannelTypeTelegram,
			Name:      "Telegram (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       strings.TrimSpace(os.Getenv("MODEX_TELEGRAM_API_BASE")),
			BotToken:  tok,
			ChatID:    chat,
			ClickMode: clickModeAuto,
		})
	}
	if u := strings.TrimSpace(os.Getenv("MODEX_DISCORD_WEBHOOK_URL")); u != "" {
		out = append(out, pushChannel{
			ID:        "env-discord",
			Type:      pushChannelTypeDiscord,
			Name:      "Discord (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       u,
			ClickMode: clickModeAuto,
		})
	}
	if u := strings.TrimSpace(os.Getenv("MODEX_SLACK_WEBHOOK_URL")); u != "" {
		out = append(out, pushChannel{
			ID:        "env-slack",
			Type:      pushChannelTypeSlack,
			Name:      "Slack (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       u,
			ClickMode: clickModeAuto,
		})
	}
	if u := strings.TrimSpace(os.Getenv("MODEX_WEBHOOK_URL")); u != "" {
		out = append(out, pushChannel{
			ID:        "env-webhook",
			Type:      pushChannelTypeWebhook,
			Name:      "Webhook (Env)",
			Enabled:   true,
			Source:    pushChannelSourceEnv,
			URL:       u,
			Secret:    strings.TrimSpace(os.Getenv("MODEX_WEBHOOK_SECRET")),
			ClickMode: clickModeAuto,
		})
	}
	return out
}

func clonePushChannel(ch pushChannel) pushChannel {
	cp := ch
	if len(ch.Events) > 0 {
		cp.Events = append([]string(nil), ch.Events...)
	}
	if ch.AutoRecall != nil {
		v := *ch.AutoRecall
		cp.AutoRecall = &v
	}
	return cp
}

func maskChannelURL(chType, rawURL string) string {
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return ""
	}
	if chType == pushChannelTypeBark && !strings.Contains(rawURL, "://") {
		parts := splitCommaNonEmpty(rawURL)
		if len(parts) == 0 {
			return ""
		}
		first := "https://api.day.app/" + maskSecretSegment(parts[0])
		if len(parts) > 1 {
			return fmt.Sprintf("%s (+%d)", first, len(parts)-1)
		}
		return first
	}
	if chType == pushChannelTypeBark && strings.Contains(rawURL, ",") {
		parts := splitCommaNonEmpty(rawURL)
		if len(parts) > 1 && strings.Contains(parts[1], "://") {
			return fmt.Sprintf("%s (+%d)", maskChannelURL(chType, parts[0]), len(parts)-1)
		}
	}

	u, err := url.Parse(rawURL)
	if err != nil || u.Host == "" {
		return maskSecretSegment(rawURL)
	}
	scheme := strings.ToLower(u.Scheme)
	if scheme == "" {
		scheme = "https"
	}
	base := scheme + "://" + u.Host

	cleanPath := strings.TrimRight(u.Path, "/")
	if cleanPath != "" {
		segs := strings.Split(cleanPath, "/")
		switch chType {
		case pushChannelTypeTelegram:
			for i := range segs {
				if strings.HasPrefix(strings.ToLower(segs[i]), "bot") && len(segs[i]) > 3 {
					segs[i] = "bot***"
				}
			}
		case pushChannelTypeDiscord:
			maskedToken := false
			for i := 0; i < len(segs); i++ {
				if strings.EqualFold(segs[i], "webhooks") && i+2 < len(segs) && segs[i+2] != "" {
					segs[i+2] = maskSecretSegment(segs[i+2])
					maskedToken = true
					break
				}
			}
			if !maskedToken {
				lastIdx := len(segs) - 1
				if lastIdx >= 0 && segs[lastIdx] != "" {
					segs[lastIdx] = maskSecretSegment(segs[lastIdx])
				}
			}
		case pushChannelTypeSlack:
			maskedService := false
			for i := 0; i < len(segs); i++ {
				if strings.EqualFold(segs[i], "services") && i+1 < len(segs) {
					for j := i + 1; j < len(segs); j++ {
						if segs[j] != "" {
							segs[j] = maskSecretSegment(segs[j])
							maskedService = true
						}
					}
					break
				}
			}
			if !maskedService {
				lastIdx := len(segs) - 1
				if lastIdx >= 0 && segs[lastIdx] != "" {
					segs[lastIdx] = maskSecretSegment(segs[lastIdx])
				}
			}
		default:
			lastIdx := len(segs) - 1
			if lastIdx >= 0 && segs[lastIdx] != "" {
				if !(chType == pushChannelTypeDingTalk && segs[lastIdx] == "send") && segs[lastIdx] != "push" {
					if chType == pushChannelTypeBark && strings.Contains(segs[lastIdx], ",") {
						keys := splitCommaNonEmpty(segs[lastIdx])
						if len(keys) > 0 {
							segs[lastIdx] = maskSecretSegment(keys[0])
							if len(keys) > 1 {
								segs[lastIdx] += fmt.Sprintf(" (+%d)", len(keys)-1)
							}
						}
					} else {
						segs[lastIdx] = maskSecretSegment(segs[lastIdx])
					}
				}
			}
		}
		base += strings.Join(segs, "/")
	}

	if u.RawQuery != "" {
		q := u.Query()
		if len(q) > 0 {
			keys := make([]string, 0, len(q))
			for k := range q {
				keys = append(keys, k)
			}
			sort.Strings(keys)
			pairs := make([]string, 0, len(keys))
			for _, k := range keys {
				pairs = append(pairs, k+"=***")
			}
			base += "?" + strings.Join(pairs, "&")
		}
	}
	return base
}

func maskSecretSegment(s string) string {
	s = strings.TrimSpace(s)
	if s == "" {
		return ""
	}
	runes := []rune(s)
	if len(runes) <= 10 {
		return "***"
	}
	return string(runes[:4]) + "***" + string(runes[len(runes)-4:])
}

func splitCommaNonEmpty(s string) []string {
	raw := strings.Split(s, ",")
	out := make([]string, 0, len(raw))
	for _, p := range raw {
		if trimmed := strings.TrimSpace(p); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

func randomChannelHex(nBytes int) string {
	buf := make([]byte, nBytes)
	if _, err := rand.Read(buf); err != nil {
		return fmt.Sprintf("%x", time.Now().UnixNano())
	}
	return hex.EncodeToString(buf)
}

func (s *pushChannelStore) load() error {
	if s.filePath == "" {
		return nil
	}
	data, err := os.ReadFile(s.filePath)
	if err != nil {
		return err
	}
	if len(strings.TrimSpace(string(data))) == 0 {
		return nil
	}
	var list []pushChannel
	if err := json.Unmarshal(data, &list); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.channels = make([]pushChannel, 0, len(list))
	for _, ch := range list {
		if strings.TrimSpace(ch.ID) == "" || strings.TrimSpace(ch.Type) == "" {
			continue
		}
		ch.Source = pushChannelSourceStore
		s.channels = append(s.channels, ch)
	}
	return nil
}

func (s *pushChannelStore) saveLocked() error {
	if s.filePath == "" {
		return nil
	}
	data, err := json.MarshalIndent(s.channels, "", "  ")
	if err != nil {
		return err
	}
	if err := prepareState(s.dir); err != nil {
		return err
	}
	return save(s.filePath, data)
}

func (s *pushChannelStore) envStatePath() string {
	if s == nil || s.filePath == "" {
		return ""
	}
	if strings.HasSuffix(strings.ToLower(s.filePath), ".json") {
		return s.filePath[:len(s.filePath)-len(".json")] + "_env_state.json"
	}
	return s.filePath + ".env_state.json"
}

func (s *pushChannelStore) setEnvChannelEnabled(envCh pushChannel, enabled bool) (maskedPushChannel, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.envDisabled == nil {
		s.envDisabled = make(map[string]bool)
	}
	prevDisabled := s.envDisabled[envCh.ID]
	if enabled {
		delete(s.envDisabled, envCh.ID)
	} else {
		s.envDisabled[envCh.ID] = true
	}
	if err := s.saveEnvStateLocked(); err != nil {
		if prevDisabled {
			s.envDisabled[envCh.ID] = true
		} else {
			delete(s.envDisabled, envCh.ID)
		}
		return maskedPushChannel{}, err
	}
	envCh.Enabled = enabled
	return envCh.Mask(), nil
}

func (s *pushChannelStore) loadEnvState() error {
	envPath := s.envStatePath()
	if envPath == "" {
		return nil
	}
	data, err := os.ReadFile(envPath)
	if err != nil {
		return err
	}
	if len(strings.TrimSpace(string(data))) == 0 {
		return nil
	}
	var st envChannelToggleState
	if err := json.Unmarshal(data, &st); err != nil {
		return err
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	s.envDisabled = make(map[string]bool, len(st.DisabledIDs))
	for _, rawID := range st.DisabledIDs {
		if id := strings.TrimSpace(rawID); id != "" {
			s.envDisabled[id] = true
		}
	}
	return nil
}

func (s *pushChannelStore) saveEnvStateLocked() error {
	envPath := s.envStatePath()
	if envPath == "" {
		return nil
	}
	disabledIDs := make([]string, 0, len(s.envDisabled))
	for id, disabled := range s.envDisabled {
		if disabled && strings.TrimSpace(id) != "" {
			disabledIDs = append(disabledIDs, id)
		}
	}
	sort.Strings(disabledIDs)
	data, err := json.MarshalIndent(envChannelToggleState{DisabledIDs: disabledIDs}, "", "  ")
	if err != nil {
		return err
	}
	if err := prepareState(s.dir); err != nil {
		return err
	}
	return save(envPath, data)
}
